// MicroBlaze access to the PC/XT and the board, an AXI4-Lite slave on the MicroBlaze clock.
// Every register is 32 bits; byte strobes are ignored. Reads answer one clock after the
// address (the sector buffers are block RAM).
//
// Offset  Access  Register
// 0000h   R       ID, 50435854h ("PCXT")
// 0004h   R       Version
// 0008h   R       Inputs: bits 15 to 0 = slide switches, bits 19 to 16 = buttons
// 000Ch   RW      Seven-segment value (not shown by the current top level)
// 0010h   RW      LEDs, bits 15 to 6 are shown
// 0014h   RW      Control: bit 0 = hold the PC in reset, bit 1 = CGA wait states off,
//                 bit 2 = hard disk present, bits 7 to 4 = speaker volume (reset 8)
// 0018h   W       Keyboard: bits 7 to 0 = next XT scancode
//         R       bit 0 = keyboard queue full
// 001Ch   RW      Video window: bits 6 to 0 = first beam column (units of 8 dots, reset 14),
//                 bits 25 to 16 = first beam line (reset 2)
// 0020h   RW      Floppy drive A: bit 0 = disk present, bit 1 = write protected,
//                 bits 15 to 8 = cylinders, 17 to 16 = heads, 31 to 24 = sectors per track
// 0024h   RW      Floppy drive B, as A
// 0028h   R       Floppy request: bit 31 = pending, bit 16 = write (else read),
//                 bits 13 to 12 = drive, bits 11 to 0 = sector (image offset / 512)
// 002Ch   W       Floppy request done
// 0030h   R       Hard disk request: bit 31 = pending, bit 8 = kind (0 = command,
//                 1 = data buffer done), bits 7 to 0 = command
// 0034h   R       Task file: {cylinder high, cylinder low, sector number, sector count}
// 0038h   R       Task file: bits 7 to 0 = features, bits 15 to 8 = drive and head
// 003Ch   W       Hard disk request done: bits 7 to 0 = status, 15 to 8 = error,
//                 bit 16 = the data phase goes from the host to the disk
// 1000h   RW      Floppy sector buffer, byte i in bits 7 to 0 of word i (to 17FCh)
// 1800h   RW      Hard disk sector buffer, the same way (to 1FFCh)
module pcxt_mmio (
    input  logic        aclk,
    input  logic        aresetn,

    // AXI4-Lite slave
    input  logic [15:0] awaddr,
    input  logic        awvalid,
    output logic        awready,
    input  logic [31:0] wdata,
    input  logic        wvalid,
    output logic        wready,
    output logic [1:0]  bresp,
    output logic        bvalid,
    input  logic        bready,
    input  logic [15:0] araddr,
    input  logic        arvalid,
    output logic        arready,
    output logic [31:0] rdata,
    output logic [1:0]  rresp,
    output logic        rvalid,
    input  logic        rready,

    // Board, switches and buttons are asynchronous
    input  logic [15:0] sw,
    input  logic [3:0]  btn,
    output logic [31:0] hex,
    output logic [15:0] led,

    // PC clock domain
    input  logic        clk_pc,
    input  logic        ce,
    output logic        kbd_valid,
    output logic [7:0]  kbd_data,
    input  logic        kbd_pop,
    output logic        pc_hold,
    output logic        cga_wait_en,
    output logic        ide_enable,
    output logic [3:0]  volume,
    output logic [6:0]  win_col,
    output logic [9:0]  win_line,
    output logic [1:0]  fd_present,
    output logic [1:0]  fd_wp,
    output logic [1:0][7:0] fd_cyls,
    output logic [1:0][1:0] fd_heads,
    output logic [1:0][7:0] fd_sectors,

    // Floppy mailbox (request fields from the PC side, held while busy)
    input  logic        fdc_req,
    output logic        fdc_busy,
    input  logic        fdc_req_write,
    input  logic [1:0]  fdc_req_drive,
    input  logic [11:0] fdc_req_sector,

    // Hard disk mailbox
    input  logic        ide_req,
    output logic        ide_busy,
    input  logic        ide_req_kind,
    input  logic [55:0] ide_req_taskfile,
    output logic [7:0]  ide_resp_status,
    output logic [7:0]  ide_resp_error,
    output logic        ide_resp_host_writes,

    // MicroBlaze ports of the sector buffers (this clock)
    output logic        fdc_buf_en, fdc_buf_we,
    output logic        ide_buf_en, ide_buf_we,
    output logic [8:0]  buf_addr,
    output logic [7:0]  buf_wdata,
    input  logic [7:0]  fdc_buf_rdata,
    input  logic [7:0]  ide_buf_rdata
);
    localparam logic [31:0] ID = 32'h50435854;
    localparam logic [31:0] VERSION = 32'd4; // 3: task file register 0034h fixed
                                             // 4: XT-IDE write order (high byte to port 1 first)

    typedef enum logic [13:0] {
        R_ID = 14'h000,
        R_VERSION = 14'h001,
        R_INPUTS = 14'h002,
        R_HEX = 14'h003,
        R_LED = 14'h004,
        R_CONTROL = 14'h005,
        R_KBD = 14'h006,
        R_VIDEO = 14'h007,
        R_FLOPPY_A = 14'h008,
        R_FLOPPY_B = 14'h009,
        R_FDC_REQ = 14'h00A,
        R_FDC_ACK = 14'h00B,
        R_IDE_REQ = 14'h00C,
        R_IDE_TF0 = 14'h00D,
        R_IDE_TF1 = 14'h00E,
        R_IDE_ACK = 14'h00F
    } reg_t;

    // Read data sources one clock after the address
    typedef enum logic [1:0] {RS_REG, RS_FDC_BUF, RS_IDE_BUF} rsel_t;

    // Registers
    typedef struct packed {
        logic [1:0][19:0] inputs;  // Synchronizer, [1] is safe to use
        logic [31:0]      hex;
        logic [15:0]      led;
        logic [7:0]       control;
        logic [31:0]      video;
        logic [1:0][31:0] floppy;
        logic [7:0]       ide_status;
        logic [7:0]       ide_error;
        logic             ide_host_writes;
        logic             bvalid;
        logic             rvalid;
        logic             rwait;   // Read accepted, data in the next clock
        rsel_t            rsel;
        logic [31:0]      rreg;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.hex = 32'h51608088;
        r.control = 8'h80;
        r.video = {6'd0, 10'd2, 9'd0, 7'd14};
        r.rsel = RS_REG;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    // Keyboard queue and mailboxes
    logic       kbd_full, kbd_empty, kbd_wr, kbd_rd_busy;
    logic       fdc_pending, fdc_ack, ide_pending, ide_ack;

    // Configuration carried to the PC clock domain
    localparam int CFG_W = 8 + 32 + 64;
    logic [CFG_W-1:0] cfg_sys, cfg_pc;

    always_comb begin
        logic wr, rd, wr_buf, rd_buf;
        logic [31:0] cfg_video;
        regs_n = regs;

        regs_n.inputs[0] = {btn, sw};
        regs_n.inputs[1] = regs.inputs[0];

        // A write takes place when address and data are both valid and no response is
        // waiting; a read when no read is in progress and no buffer write needs the
        // buffers' address in this clock
        wr = awvalid && wvalid && !regs.bvalid;
        wr_buf = wr && awaddr[15:12] == 4'h1;
        rd = arvalid && !regs.rvalid && !regs.rwait && !wr_buf;
        awready = wr;
        wready = wr;
        arready = rd;

        kbd_wr = 1'b0;
        fdc_ack = 1'b0;
        ide_ack = 1'b0;
        rd_buf = rd && araddr[15:12] == 4'h1;

        if (wr) begin
            regs_n.bvalid = 1'b1;
            if (!wr_buf) begin
                unique case (awaddr[15:2])
                    R_HEX: begin
                        regs_n.hex = wdata;
                    end
                    R_LED: begin
                        regs_n.led = wdata[15:0];
                    end
                    R_CONTROL: begin
                        regs_n.control = wdata[7:0];
                    end
                    R_KBD: begin
                        kbd_wr = !kbd_full;
                    end
                    R_VIDEO: begin
                        regs_n.video = wdata;
                    end
                    R_FLOPPY_A: begin
                        regs_n.floppy[0] = wdata;
                    end
                    R_FLOPPY_B: begin
                        regs_n.floppy[1] = wdata;
                    end
                    R_FDC_ACK: begin
                        fdc_ack = 1'b1;
                    end
                    R_IDE_ACK: begin
                        regs_n.ide_status = wdata[7:0];
                        regs_n.ide_error = wdata[15:8];
                        regs_n.ide_host_writes = wdata[16];
                        ide_ack = 1'b1;
                    end
                    default: begin
                    end
                endcase
            end
        end
        else if (regs.bvalid && bready) begin
            regs_n.bvalid = 1'b0;
        end

        // Reads: the buffers answer one clock later, the registers are sampled now
        if (rd) begin
            regs_n.rwait = 1'b1;
            regs_n.rsel = !rd_buf ? RS_REG : araddr[11] ? RS_IDE_BUF : RS_FDC_BUF;
            regs_n.rreg = read_reg(araddr[15:2]);
        end
        if (regs.rwait) begin
            regs_n.rwait = 1'b0;
            regs_n.rvalid = 1'b1;
        end
        else if (regs.rvalid && rready) begin
            regs_n.rvalid = 1'b0;
        end
        unique case (regs.rsel)
            RS_FDC_BUF: begin
                rdata = {24'd0, fdc_buf_rdata};
            end
            RS_IDE_BUF: begin
                rdata = {24'd0, ide_buf_rdata};
            end
            default: begin
                rdata = regs.rreg;
            end
        endcase

        // Sector buffers: one byte per word, bit 11 of the address selects the buffer
        buf_addr = wr_buf ? awaddr[10:2] : araddr[10:2];
        buf_wdata = wdata[7:0];
        fdc_buf_en = (wr_buf && !awaddr[11]) || (rd_buf && !araddr[11]);
        fdc_buf_we = wr_buf && !awaddr[11];
        ide_buf_en = (wr_buf && awaddr[11]) || (rd_buf && araddr[11]);
        ide_buf_we = wr_buf && awaddr[11];

        bresp = 2'b00;
        bvalid = regs.bvalid;
        rresp = 2'b00;
        rvalid = regs.rvalid;
        hex = regs.hex;
        led = regs.led;
        ide_resp_status = regs.ide_status;
        ide_resp_error = regs.ide_error;
        ide_resp_host_writes = regs.ide_host_writes;

        cfg_sys = {regs.control, regs.video, regs.floppy[1], regs.floppy[0]};
        {pc_hold, cga_wait_en, ide_enable, volume} = {cfg_pc[CFG_W-8], !cfg_pc[CFG_W-7],
                                                      cfg_pc[CFG_W-6], cfg_pc[CFG_W-1 -: 4]};
        cfg_video = cfg_pc[64 +: 32];
        win_col = cfg_video[6:0];
        win_line = cfg_video[25:16];
        for (int d = 0; d < 2; d++) begin
            fd_present[d] = cfg_pc[32 * d];
            fd_wp[d] = cfg_pc[32 * d + 1];
            fd_cyls[d] = cfg_pc[32 * d + 8 +: 8];
            fd_heads[d] = cfg_pc[32 * d + 16 +: 2];
            fd_sectors[d] = cfg_pc[32 * d + 24 +: 8];
        end
    end

    function automatic logic [31:0] read_reg(logic [13:0] a);
        unique case (a)
            R_ID: begin
                return ID;
            end
            R_VERSION: begin
                return VERSION;
            end
            R_INPUTS: begin
                return {12'd0, regs.inputs[1]};
            end
            R_HEX: begin
                return regs.hex;
            end
            R_LED: begin
                return {16'd0, regs.led};
            end
            R_CONTROL: begin
                return {24'd0, regs.control};
            end
            R_KBD: begin
                return {31'd0, kbd_full};
            end
            R_VIDEO: begin
                return regs.video;
            end
            R_FLOPPY_A: begin
                return regs.floppy[0];
            end
            R_FLOPPY_B: begin
                return regs.floppy[1];
            end
            R_FDC_REQ: begin
                return {fdc_pending, 14'd0, fdc_req_write, 2'd0, fdc_req_drive, fdc_req_sector};
            end
            R_IDE_REQ: begin
                return {ide_pending, 22'd0, ide_req_kind, ide_req_taskfile[55:48]};
            end
            R_IDE_TF0: begin
                return ide_req_taskfile[39:8]; // {cyl_hi, cyl_lo, sector, count}
            end
            R_IDE_TF1: begin
                return {16'd0, ide_req_taskfile[47:40], ide_req_taskfile[7:0]};
            end
            default: begin
                return 32'd0;
            end
        endcase
    endfunction

    // Keyboard queue: written by the MicroBlaze, read by the keyboard interface at a clock
    // enable
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"),
        .FIFO_WRITE_DEPTH(16),
        .WRITE_DATA_WIDTH(8),
        .READ_DATA_WIDTH(8),
        .READ_MODE("fwft"),
        .FIFO_READ_LATENCY(0),
        .CDC_SYNC_STAGES(2),
        .USE_ADV_FEATURES("0000")
    ) u_kbd (
        .rst(!aresetn),
        .wr_clk(aclk),
        .wr_en(kbd_wr),
        .din(wdata[7:0]),
        .full(kbd_full),
        .rd_clk(clk_pc),
        .rd_en(kbd_pop && ce),
        .dout(kbd_data),
        .empty(kbd_empty),
        .rd_rst_busy(kbd_rd_busy),
        .sleep(1'b0),
        .injectsbiterr(1'b0),
        .injectdbiterr(1'b0)
    );

    // Pure wiring of the queue state
    assign kbd_valid = !kbd_empty && !kbd_rd_busy;

    // Configuration registers change rarely; a mixed value for a clock is harmless
    xpm_cdc_array_single #(
        .DEST_SYNC_FF(3),
        .SRC_INPUT_REG(1),
        .WIDTH(CFG_W)
    ) u_cfg (
        .src_clk(aclk),
        .src_in(cfg_sys),
        .dest_clk(clk_pc),
        .dest_out(cfg_pc)
    );

    mailbox_cdc u_fdc_mb (
        .clk_pc(clk_pc),
        .ce(ce),
        .req(fdc_req),
        .busy(fdc_busy),
        .clk_sys(aclk),
        .pending(fdc_pending),
        .ack(fdc_ack)
    );

    mailbox_cdc u_ide_mb (
        .clk_pc(clk_pc),
        .ce(ce),
        .req(ide_req),
        .busy(ide_busy),
        .clk_sys(aclk),
        .pending(ide_pending),
        .ack(ide_ack)
    );

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            regs <= REGS_RESET;
        end
        else begin
            regs <= regs_n;
        end
    end

endmodule
