// XT-IDE hard disk controller (revision 2 register layout, 8-bit data path, no interrupt
// or DMA), served by the MicroBlaze, which carries out the ATA commands. This module holds
// the task file, the status and error registers, and a 512-byte data buffer (sector_buf
// IP: port A for the MicroBlaze, port B here).
//
// A command write sets BSY and asks the MicroBlaze (kind 0). The MicroBlaze answers with
// status and error, and for a data phase sets DRQ with the direction: the host then reads
// or writes the 512 bytes of the buffer through the data register; after the last byte
// the controller sets BSY again and asks the MicroBlaze (kind 1) to take or refill the
// buffer. Reads of the ports return FFh while the controller is disabled (no hard disk).
// There is one drive, the master: with the slave selected (drive and head bit 4) the status
// reads 00h, as ATA requires of a master without a slave, and commands are ignored.
//
// Ports (base 300h; revision 2 swaps address bits 0 and 3 of the ATA register number):
// 0, 1 data; 8 error / features; 2 sector count; Ah sector number; 4 cylinder low;
// Ch cylinder high; 6 drive and head; Eh status / command.
module xtide import periph_pkg::*; (
    input  logic        clk,
    input  logic        ce,
    input  logic        rst,
    input  logic        enable,

    input  logic        cs,
    input  io_req_t     io,
    output logic [7:0]  rdata,

    // Mailbox to the MicroBlaze
    output logic        req,
    input  logic        busy,
    output logic        req_kind,     // 0 = command written, 1 = data buffer done
    output logic [55:0] req_taskfile, // {command, drive_head, cyl_hi, cyl_lo, sector, count, features}
    input  logic [7:0]  resp_status,
    input  logic [7:0]  resp_error,
    input  logic        resp_host_writes, // The data phase goes from the host to the disk

    // MicroBlaze port of the buffer (MicroBlaze clock)
    input  logic        buf_clk,
    input  logic        buf_en,
    input  logic        buf_we,
    input  logic [8:0]  buf_addr,
    input  logic [7:0]  buf_wdata,
    output logic [7:0]  buf_rdata
);
    localparam logic [7:0] ST_BSY = 8'h80;
    localparam logic [7:0] ST_DRDY = 8'h40;
    localparam logic [7:0] ST_DSC = 8'h10;
    localparam logic [7:0] ST_DRQ = 8'h08;

    typedef enum logic [3:0] {
        P_DATA0 = 4'h0,
        P_DATA1 = 4'h1,
        P_COUNT = 4'h2,
        P_CYL_LO = 4'h4,
        P_DRIVE_HEAD = 4'h6,
        P_ERROR = 4'h8,
        P_SECTOR = 4'hA,
        P_CYL_HI = 4'hC,
        P_STATUS = 4'hE
    } port_t;

    // Registers
    typedef struct packed {
        logic [7:0] features, count, sector, cyl_lo, cyl_hi, drive_head, command;
        logic [7:0] status;
        logic [7:0] error;
        logic [8:0] ptr;          // Next byte of the buffer
        logic       host_writes;  // Direction of the data phase
        logic       waiting;      // The controller waits for the MicroBlaze
        logic       sent;         // Its request has gone out
        logic       req_kind;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.status = ST_DRDY | ST_DSC;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    logic [7:0] buf_q;
    logic       data_rd, data_wr_lo, data_wr_hi;

    always_comb begin
        regs_n = regs;
        req = 1'b0;

        // CPU Phase
        rdata = enable ? read_port(io.addr) : 8'hFF;
        data_rd = cs && enable && io.rd && io.addr inside {P_DATA0, P_DATA1}
               && (regs.status & ST_DRQ) != 8'd0 && !regs.host_writes;
        // The host writes each pair high byte first, to port 1 (the latch on the real
        // card), then low byte to port 0, which commits the pair
        data_wr_lo = cs && enable && io.wr && io.addr == P_DATA0
               && (regs.status & ST_DRQ) != 8'd0 && regs.host_writes;
        data_wr_hi = cs && enable && io.wr && io.addr == P_DATA1
               && (regs.status & ST_DRQ) != 8'd0 && regs.host_writes;
        if (cs && enable && io.wr) begin
            unique case (io.addr)
                P_ERROR: begin
                    regs_n.features = io.wdata;
                end
                P_COUNT: begin
                    regs_n.count = io.wdata;
                end
                P_SECTOR: begin
                    regs_n.sector = io.wdata;
                end
                P_CYL_LO: begin
                    regs_n.cyl_lo = io.wdata;
                end
                P_CYL_HI: begin
                    regs_n.cyl_hi = io.wdata;
                end
                P_DRIVE_HEAD: begin
                    regs_n.drive_head = io.wdata;
                end
                P_STATUS: begin
                    if (!regs.waiting && !regs.drive_head[4]) begin
                        regs_n.command = io.wdata;
                        regs_n.status = ST_BSY;
                        regs_n.req_kind = 1'b0;
                        regs_n.waiting = 1'b1;
                    end
                end
                default: begin
                end
            endcase
        end

        // Data phase: after the last byte of the buffer the MicroBlaze takes over.
        // Reads go out in buffer order; writes land a pair at a time (the high byte
        // waits at the odd address until port 0 commits the pair), so ptr stays even.
        if (data_rd) begin
            regs_n.ptr = regs.ptr + 9'd1;
            if (regs.ptr == 9'd511) begin
                regs_n.status = ST_BSY;
                regs_n.req_kind = 1'b1;
                regs_n.waiting = 1'b1;
            end
        end
        if (data_wr_lo) begin
            regs_n.ptr = regs.ptr + 9'd2;
            if (regs.ptr == 9'd510) begin
                regs_n.status = ST_BSY;
                regs_n.req_kind = 1'b1;
                regs_n.waiting = 1'b1;
            end
        end

        // Mailbox: send the request when the mailbox is free; the answer arrives when it is
        // free again
        if (regs.waiting && !busy) begin
            if (!regs.sent) begin
                req = 1'b1;
                regs_n.sent = 1'b1;
            end
            else begin
                regs_n.status = resp_status;
                regs_n.error = resp_error;
                regs_n.host_writes = resp_host_writes;
                regs_n.ptr = '0;
                regs_n.waiting = 1'b0;
                regs_n.sent = 1'b0;
            end
        end
        req_kind = regs.req_kind;
        req_taskfile = {regs.command, regs.drive_head, regs.cyl_hi, regs.cyl_lo, regs.sector,
                        regs.count, regs.features};
    end

    function automatic logic [7:0] read_port(logic [3:0] a);
        unique case (a)
            P_DATA0, P_DATA1: begin
                return buf_q;
            end
            P_ERROR: begin
                return regs.error;
            end
            P_COUNT: begin
                return regs.count;
            end
            P_SECTOR: begin
                return regs.sector;
            end
            P_CYL_LO: begin
                return regs.cyl_lo;
            end
            P_CYL_HI: begin
                return regs.cyl_hi;
            end
            P_DRIVE_HEAD: begin
                return regs.drive_head;
            end
            P_STATUS: begin
                return regs.drive_head[4] ? 8'h00 : regs.status;
            end
            default: begin
                return 8'hFF;
            end
        endcase
    endfunction

    // Port A: MicroBlaze. Port B: the data register, address read at the end of each cycle.
    sector_buf u_buf (
        .clka(buf_clk),
        .ena(buf_en),
        .wea(buf_we),
        .addra(buf_addr),
        .dina(buf_wdata),
        .douta(buf_rdata),
        .clkb(clk),
        .enb(ce),
        .web(data_wr_lo || data_wr_hi),
        .addrb(data_wr_hi ? {regs.ptr[8:1], 1'b1} : regs.ptr),
        .dinb(io.wdata),
        .doutb(buf_q)
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

endmodule
