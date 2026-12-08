// Conventional RAM in the board's DDR3, through the MIG (native interface, 2:1, 16-bit
// memory, bursts of 8: 128 bits in two 64-bit beats per command).
//
// The PC side runs on the PC clock. Commands go to the controller's clock through an
// in-order queue: a write when the bus writes (end of its cycle), a read as soon as the
// bus marks mem_addr as a RAM read it needs (ram_req, from T1 or DMA S1). The read data
// comes back with a toggle and stays in a one-byte cache; ram_ready is true while the
// cache holds mem_addr. A read that is late holds READY low (pcxt_bus counts it).
//
// Byte b of the PC address space is in burst b[19:4]; b[3] selects the beat and b[2:0]
// the byte lane. Only bank 0 and the first 512 rows are used.
module pcxt_mem_ddr3 (
    // PC side
    input  logic        clk,
    input  logic        ce,
    input  logic        rst,       // PC reset
    input  logic        por,       // Power-on reset of the PC clock domain (clocks not locked)
    input  logic [19:0] mem_addr,
    input  logic [7:0]  mem_wdata,
    input  logic        ram_wr,
    input  logic        ram_req,
    output logic [7:0]  ram_rdata,
    output logic        ram_ready,

    // Controller
    input  logic        clk_ref_200, // IDELAY reference clock
    input  logic        mig_rst,     // Active high
    output logic        calib_done,  // Controller clock domain
    input  logic        sys_clk_p,
    input  logic        sys_clk_n,

    // DDR3
    inout  wire  [15:0] ddr3_dq,
    inout  wire  [1:0]  ddr3_dqs_n,
    inout  wire  [1:0]  ddr3_dqs_p,
    output logic [12:0] ddr3_addr,
    output logic [2:0]  ddr3_ba,
    output logic        ddr3_ras_n,
    output logic        ddr3_cas_n,
    output logic        ddr3_we_n,
    output logic        ddr3_reset_n,
    output logic [0:0]  ddr3_ck_p,
    output logic [0:0]  ddr3_ck_n,
    output logic [0:0]  ddr3_cke,
    output logic [1:0]  ddr3_dm,
    output logic [0:0]  ddr3_odt
);
    // Queue entry: {write, address, data}
    localparam int CMD_W = 29;

    // PC Side

    typedef struct packed {
        logic        valid;     // data holds the byte at data_addr
        logic [19:0] data_addr;
        logic [7:0]  data;
        logic        pending;   // A read is queued or in the controller
        logic [19:0] req_addr;
        logic        drop;      // A write to req_addr came after the read: do not cache it
        logic [2:0]  resp_sync; // Synchronizer of the response toggle
    } pregs_t;

    localparam pregs_t PREGS_RESET = '0;

    pregs_t pregs, pregs_n;

    logic               q_wr_en, q_full, q_rd_en, q_empty;
    logic [CMD_W-1:0]   q_din, q_dout;

    // Controller Side

    typedef enum logic [2:0] {U_IDLE, U_WDF0, U_WDF1, U_CMD, U_READ} ustate_t;

    typedef struct packed {
        ustate_t     state;
        logic        we;
        logic [19:0] addr;
        logic [7:0]  wdata;
        logic        beat;        // Read beat counter
        logic [7:0]  resp_data;
        logic        resp_toggle;
    } uregs_t;

    function automatic uregs_t uregs_reset();
        uregs_t r;
        r = '0;
        r.state = U_IDLE;
        return r;
    endfunction

    localparam uregs_t UREGS_RESET = uregs_reset();

    uregs_t uregs, uregs_n;

    logic        ui_clk, ui_rst;
    logic [26:0] app_addr;
    logic [2:0]  app_cmd;
    logic        app_en, app_rdy, app_wdf_wren, app_wdf_end, app_wdf_rdy;
    logic [63:0] app_wdf_data, app_rd_data;
    logic [7:0]  app_wdf_mask;
    logic        app_rd_data_valid, app_rd_data_end;

    // PC side: queue writes and needed reads, take the read data when the toggle changes
    always_comb begin
        logic wr_push, rd_push, arrived;
        pregs_n = pregs;

        pregs_n.resp_sync = {pregs.resp_sync[1:0], uregs.resp_toggle};
        arrived = pregs.resp_sync[2] != pregs.resp_sync[1];
        if (arrived && pregs.pending) begin
            pregs_n.pending = 1'b0;
            pregs_n.valid = !pregs.drop;
            pregs_n.data_addr = pregs.req_addr;
            pregs_n.data = uregs.resp_data;
        end

        wr_push = ce && ram_wr;
        rd_push = !wr_push && ram_req && !pregs.pending && !(pregs.valid && pregs.data_addr == mem_addr);
        if (wr_push) begin
            if (pregs.data_addr == mem_addr) begin
                pregs_n.valid = 1'b0;
            end
            if (pregs.req_addr == mem_addr) begin
                pregs_n.drop = 1'b1;
            end
        end
        if (rd_push) begin
            pregs_n.pending = 1'b1;
            pregs_n.req_addr = mem_addr;
            pregs_n.drop = 1'b0;
        end
        if (rst) begin
            pregs_n.valid = 1'b0;
        end

        q_wr_en = (wr_push || rd_push) && !q_full;
        q_din = {wr_push, mem_addr, mem_wdata};

        ram_rdata = pregs.data;
        ram_ready = pregs.valid && pregs.data_addr == mem_addr;
    end

    // Controller side: one command at a time; a write sends its two data beats first
    always_comb begin
        uregs_n = uregs;

        q_rd_en = 1'b0;
        app_en = 1'b0;
        app_cmd = uregs.we ? 3'b000 : 3'b001;
        app_addr = 27'({uregs.addr[19:4], 3'b000});
        app_wdf_wren = 1'b0;
        app_wdf_end = 1'b0;
        app_wdf_data = {8{uregs.wdata}};
        app_wdf_mask = beat_mask(1'b0);

        unique case (uregs.state)
            U_IDLE: begin
                if (!q_empty && calib_done) begin
                    q_rd_en = 1'b1;
                    uregs_n.we = q_dout[28];
                    uregs_n.addr = q_dout[27:8];
                    uregs_n.wdata = q_dout[7:0];
                    uregs_n.state = q_dout[28] ? U_WDF0 : U_CMD;
                end
            end
            U_WDF0: begin
                app_wdf_wren = 1'b1;
                if (app_wdf_rdy) begin
                    uregs_n.state = U_WDF1;
                end
            end
            U_WDF1: begin
                app_wdf_wren = 1'b1;
                app_wdf_end = 1'b1;
                app_wdf_mask = beat_mask(1'b1);
                if (app_wdf_rdy) begin
                    uregs_n.state = U_CMD;
                end
            end
            U_CMD: begin
                app_en = 1'b1;
                if (app_rdy) begin
                    uregs_n.beat = 1'b0;
                    uregs_n.state = uregs.we ? U_IDLE : U_READ;
                end
            end
            default: begin // U_READ
                if (app_rd_data_valid) begin
                    if (uregs.beat == uregs.addr[3]) begin
                        uregs_n.resp_data = byte_of(app_rd_data, uregs.addr[2:0]);
                    end
                    uregs_n.beat = 1'b1;
                    if (app_rd_data_end) begin
                        uregs_n.resp_toggle = !uregs.resp_toggle;
                        uregs_n.state = U_IDLE;
                    end
                end
            end
        endcase
    end

    // Write mask of beat b (1 = byte not written)
    function automatic logic [7:0] beat_mask(logic b);
        return (b == uregs.addr[3]) ? ~(8'b0000_0001 << uregs.addr[2:0]) : 8'hFF;
    endfunction

    function automatic logic [7:0] byte_of(logic [63:0] d, logic [2:0] i);
        unique case (i)
            3'd0: begin
                return d[7:0];
            end
            3'd1: begin
                return d[15:8];
            end
            3'd2: begin
                return d[23:16];
            end
            3'd3: begin
                return d[31:24];
            end
            3'd4: begin
                return d[39:32];
            end
            3'd5: begin
                return d[47:40];
            end
            3'd6: begin
                return d[55:48];
            end
            default: begin
                return d[63:56];
            end
        endcase
    endfunction

    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"),
        .FIFO_WRITE_DEPTH(16),
        .WRITE_DATA_WIDTH(CMD_W),
        .READ_DATA_WIDTH(CMD_W),
        .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0),
        .CDC_SYNC_STAGES(2),
        .USE_ADV_FEATURES("0000")
    ) u_queue (
        .rst(por),
        .wr_clk(clk),
        .wr_en(q_wr_en),
        .din(q_din),
        .full(q_full),
        .rd_clk(ui_clk),
        .rd_en(q_rd_en),
        .dout(q_dout),
        .empty(q_empty),
        .sleep(1'b0),
        .injectsbiterr(1'b0),
        .injectdbiterr(1'b0)
    );

    mig_7series_0 u_mig (
        .ddr3_addr(ddr3_addr),
        .ddr3_ba(ddr3_ba),
        .ddr3_cas_n(ddr3_cas_n),
        .ddr3_ck_n(ddr3_ck_n),
        .ddr3_ck_p(ddr3_ck_p),
        .ddr3_cke(ddr3_cke),
        .ddr3_ras_n(ddr3_ras_n),
        .ddr3_reset_n(ddr3_reset_n),
        .ddr3_we_n(ddr3_we_n),
        .ddr3_dq(ddr3_dq),
        .ddr3_dqs_n(ddr3_dqs_n),
        .ddr3_dqs_p(ddr3_dqs_p),
        .ddr3_dm(ddr3_dm),
        .ddr3_odt(ddr3_odt),
        .init_calib_complete(calib_done),
        .device_temp(),
        .app_addr(app_addr),
        .app_cmd(app_cmd),
        .app_en(app_en),
        .app_wdf_data(app_wdf_data),
        .app_wdf_end(app_wdf_end),
        .app_wdf_mask(app_wdf_mask),
        .app_wdf_wren(app_wdf_wren),
        .app_rd_data(app_rd_data),
        .app_rd_data_end(app_rd_data_end),
        .app_rd_data_valid(app_rd_data_valid),
        .app_rdy(app_rdy),
        .app_wdf_rdy(app_wdf_rdy),
        .app_sr_req(1'b0),
        .app_ref_req(1'b0),
        .app_zq_req(1'b0),
        .app_sr_active(),
        .app_ref_ack(),
        .app_zq_ack(),
        .ui_clk(ui_clk),
        .ui_clk_sync_rst(ui_rst),
        .sys_clk_p(sys_clk_p),
        .sys_clk_n(sys_clk_n),
        .clk_ref_i(clk_ref_200),
        .sys_rst(mig_rst)
    );

    // The PC side is reset only at power-on, so that a read still in the controller at a
    // PC reset is taken and ignored; the PC reset clears the cache (above)
    always_ff @(posedge clk) begin
        if (por) begin
            pregs <= PREGS_RESET;
        end
        else begin
            pregs <= pregs_n;
        end
    end

    always_ff @(posedge ui_clk) begin
        if (ui_rst) begin
            uregs <= UREGS_RESET;
        end
        else begin
            uregs <= uregs_n;
        end
    end

endmodule
