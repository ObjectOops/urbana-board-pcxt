// Floppy disk controller of the PC/XT adapter: the digital output register (DOR,
// 3F2h) and a uPD765 (main status 3F4h, data 3F5h) with DMA channel 2 and IRQ6.
//
// The controller is behavioral: commands finish as soon as they can, without step,
// head-load, or rotation timing. A DOR reset completes after 22 slow ticks, a seek at
// the next slow tick. Data commands on a drive without a disk end at once with an
// error (abnormal termination, no data) and IRQ6. Sense Interrupt always reports the
// "ready changed" code (ST0 bits 7 and 6 set), as the BIOS expects after a reset.
// Commands: Specify, Sense Interrupt, Sense Drive Status, Recalibrate, Seek, Read Data,
// Write Data, Format Track, Read ID. Disk bytes come from the disk port, addressed by
// drive and byte offset in a raw image. The disk port may hold back data transfers: the
// DMA request is withheld while disk_ready is false (the byte at disk_offset is not
// available yet). disk_op tells the port which data transfer is in progress.
module fdc765 import periph_pkg::*; (
    input  logic        clk,
    input  logic        ce,         // One CPU cycle per pulse
    input  logic        rst,
    input  logic        slow_tick,
    input  logic        cs,
    input  io_req_t     io,
    output logic [7:0]  rdata,
    output logic        irq_mid,    // IRQ6 after the CPU phase of this cycle
    output logic        irq,        // IRQ6 at the end of this cycle
    output logic        drq_mid,    // DREQ2 after the CPU phase of this cycle

    // DMA channel 2 transfers, in the clocked phase
    input  logic        dma_wr,     // Memory to controller: dma_wdata
    input  logic [7:0]  dma_wdata,
    input  logic        dma_rd,     // Controller to memory: dma_rdata
    output logic [7:0]  dma_rdata,
    input  logic        dma_eop,    // Terminal count

    // Drives and images
    input  logic [3:0]  disk_present,
    input  logic [3:0]  disk_wp,          // Write protected
    input  logic [7:0]  disk_cyls,        // Geometry of the images
    input  logic [1:0]  disk_heads,
    input  logic [7:0]  disk_sectors,
    output logic [1:0]  disk_drive,
    output logic [20:0] disk_offset,      // Byte offset in the image
    output logic [1:0]  disk_op,          // Data transfer in progress: 0 none, 1 read, 2 write
    input  logic        disk_ready,       // The byte at disk_offset can be transferred
    output logic        disk_rd,
    input  logic [7:0]  disk_rdata,
    output logic        disk_wr,
    output logic [7:0]  disk_wdata
);
    localparam logic [4:0] RESET_TICKS = 5'd22;

    typedef enum logic [3:0] {
        CMD_NONE, CMD_READ, CMD_WRITE, CMD_FORMAT, CMD_CHECK, CMD_SPECIFY, CMD_CALIBRATE,
        CMD_SENSE, CMD_SEEK, CMD_READ_ID
    } cmd_t;

    // Operations that outlast the command phase
    typedef enum logic [2:0] {OP_NONE, OP_RESET, OP_READ, OP_WRITE, OP_FORMAT, OP_SEEK} op_t;

    // Registers
    typedef struct packed {
        logic [7:0]       dor;
        logic             busy;      // Command in progress (main status bit 4)
        logic             mrq;       // Request for master (main status bit 7)
        logic             dio;       // Result phase, data to the CPU (main status bit 6)
        logic [1:0]       sel;       // Selected drive
        cmd_t             cmd;
        logic [3:0]       cmd_need;  // Command length in bytes, 0 = no command
        logic [3:0]       cmd_len;
        logic [8:0][7:0]  cmd_in;
        logic [15:0][7:0] res;       // Result bytes, a ring
        logic [3:0]       res_head;
        logic [4:0]       res_len;
        op_t              op;
        logic [4:0]       op_ticks;
        logic [7:0]       op_c, op_h, op_s, op_n, op_eot;
        logic [20:0]      bytes_left;
        logic [20:0]      byte_index;
        logic             drq;
        logic [7:0]       st0, st1, st2, pcn;
        logic             irq;
        // Drives, one array per field: a field of a variable-indexed array of structs
        // crashes the Vivado 2022.2 simulator compiler (xelab --O1 and above)
        logic [3:0][7:0]  drv_cyl;
        logic [3:0]       drv_head;
        logic [3:0][7:0]  drv_sector;
        logic [3:0]       drv_ready;
        logic [3:0]       drv_motor;
    } regs_t;

    // After power-on the controller does not accept commands until the BIOS resets it
    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.cmd = CMD_NONE;
        r.op = OP_NONE;
        r.st0 = 8'hC0;
        for (int i = 0; i < 4; i++) begin
            r.drv_sector[i] = 8'd1;
        end
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        regs_n = regs;
        disk_rd = 1'b0;
        disk_wr = 1'b0;
        disk_wdata = dma_wdata;
        disk_drive = regs.sel;
        disk_offset = data_offset(regs);
        dma_rdata = 8'hFF;

        // CPU Phase
        unique case (io.addr[2:0])
            3'd4: begin
                rdata = {regs.mrq, regs.dio, 1'b0, regs.busy || regs.op != OP_NONE, 4'h0};
            end
            3'd5: begin
                rdata = (regs.mrq && regs.dio && regs.res_len != '0) ? regs.res[regs.res_head] : 8'hFF;
            end
            default: begin // The DOR is write only
                rdata = 8'hFF;
            end
        endcase
        if (cs && io.rd && io.addr[2:0] == 3'd5 && regs.mrq && regs.dio && regs.res_len != '0) begin
            regs_n.res_head = regs.res_head + 4'd1;
            regs_n.res_len = regs.res_len - 5'd1;
            if (regs_n.res_len == '0) begin
                regs_n.dio = 1'b0;
                regs_n.busy = 1'b0;
                regs_n.cmd = CMD_NONE;
            end
        end
        if (cs && io.wr && io.addr[2:0] == 3'd2) begin
            write_dor(io.wdata);
        end
        if (cs && io.wr && io.addr[2:0] == 3'd5) begin
            write_data(io.wdata);
        end
        irq_mid = regs_n.irq;
        drq_mid = regs_n.drq && disk_ready;
        disk_op = (regs.op == OP_READ) ? 2'd1 : (regs.op == OP_WRITE) ? 2'd2 : 2'd0;

        // Clocked Phase: the DMA byte of state S2, terminal count, then the slow tick
        // Past the end of the image a read returns FFh
        if (dma_rd && regs_n.op == OP_READ && chs_valid(regs_n.op_c, regs_n.op_h, regs_n.op_s, regs_n.op_n)) begin
            if (data_valid(regs_n)) begin
                disk_rd = 1'b1;
            end
            advance_byte();
        end
        // The byte itself is chosen from the stored state: in the DMA transfer cycle the bus
        // carries no I/O access, so it equals the working copy, and the memory write path does
        // not run through this cycle's command logic
        if (regs.op == OP_READ && chs_valid(regs.op_c, regs.op_h, regs.op_s, regs.op_n) && data_valid(regs)) begin
            dma_rdata = disk_rdata;
        end
        if (dma_wr && regs_n.op == OP_WRITE && regs_n.bytes_left != '0) begin
            disk_wr = data_valid(regs_n);
            advance_byte();
        end
        if (dma_eop && regs_n.op inside {OP_READ, OP_WRITE, OP_FORMAT}) begin
            finish_data();
        end
        if (slow_tick) begin
            tick();
        end
        irq = regs_n.irq;
    end

    function automatic void write_dor(logic [7:0] v);
        regs_n.dor = v;
        if (!v[2]) begin // Reset while bit 2 is low; the other bits are ignored
            regs_n.op = OP_RESET;
            regs_n.op_ticks = '0;
            regs_n.irq = 1'b0;
        end
        else begin
            regs_n.sel = v[1:0];
            for (int i = 0; i < 4; i++) begin
                regs_n.drv_motor[i] = v[4 + i];
                if (v[4 + i] && disk_present[i]) begin
                    regs_n.drv_ready[i] = 1'b1;
                end
            end
        end
    endfunction

    // Command bytes: the first one gives the command and its length
    function automatic void write_data(logic [7:0] v);
        regs_n.cmd_in[regs_n.cmd_len] = v;
        regs_n.cmd_len = regs_n.cmd_len + 4'd1;
        if (regs_n.cmd_len == 4'd1) begin
            unique case (v[4:0])
                5'h03: begin
                    regs_n.cmd = CMD_SPECIFY;
                    regs_n.cmd_need = 4'd3;
                end
                5'h08: begin
                    regs_n.cmd = CMD_SENSE;
                    regs_n.cmd_need = 4'd1;
                end
                5'h04: begin
                    regs_n.cmd = CMD_CHECK;
                    regs_n.cmd_need = 4'd2;
                end
                5'h07: begin
                    regs_n.cmd = CMD_CALIBRATE;
                    regs_n.cmd_need = 4'd2;
                end
                5'h0F: begin
                    regs_n.cmd = CMD_SEEK;
                    regs_n.cmd_need = 4'd3;
                end
                5'h06: begin
                    regs_n.cmd = CMD_READ;
                    regs_n.cmd_need = 4'd9;
                end
                5'h05: begin
                    regs_n.cmd = CMD_WRITE;
                    regs_n.cmd_need = 4'd9;
                end
                5'h0D: begin
                    regs_n.cmd = CMD_FORMAT;
                    regs_n.cmd_need = 4'd6;
                end
                5'h0A: begin
                    regs_n.cmd = CMD_READ_ID;
                    regs_n.cmd_need = 4'd2;
                end
                default: begin // Invalid
                    regs_n.cmd = CMD_NONE;
                    regs_n.cmd_need = 4'd1;
                end
            endcase
        end
        if (regs_n.cmd_need != '0 && regs_n.cmd_len == regs_n.cmd_need) begin
            dispatch();
        end
    endfunction

    function automatic void dispatch();
        logic [7:0] dh, c, h, s, n, eot;
        logic [1:0] d;
        dh = regs_n.cmd_in[1];
        c = regs_n.cmd_in[2];
        h = regs_n.cmd_in[3];
        s = regs_n.cmd_in[4];
        n = regs_n.cmd_in[5];
        eot = regs_n.cmd_in[6];
        d = dh[1:0];
        regs_n.busy = 1'b1;
        regs_n.mrq = 1'b0;
        regs_n.dio = 1'b0;
        regs_n.irq = 1'b0;
        unique case (regs_n.cmd)
            CMD_SPECIFY: begin
                regs_n.busy = 1'b0;
                regs_n.mrq = 1'b1;
            end
            CMD_SENSE: begin
                sense_result(2'b11, regs_n.sel, regs_n.drv_cyl[regs_n.sel]);
                push2(regs_n.st0, regs_n.pcn);
            end
            CMD_CHECK: begin // ST3
                regs_n.sel = d;
                push1({1'b0, drive_bit(disk_present & disk_wp, d), drive_bit(regs_n.drv_ready, d),
                       regs_n.drv_cyl[d] == '0, 1'b0, dh[2], d});
            end
            CMD_CALIBRATE: begin
                regs_n.sel = d;
                regs_n.drv_cyl[d] = '0;
                sense_result(2'b00, d, 8'd0);
                regs_n.irq = 1'b1;
                regs_n.busy = 1'b0;
                regs_n.mrq = 1'b1;
            end
            CMD_SEEK: begin
                regs_n.sel = d;
                regs_n.drv_head[d] = dh[2];
                regs_n.op = OP_SEEK;
                regs_n.op_ticks = '0;
                regs_n.op_c = c;
                regs_n.op_h = {7'd0, dh[2]};
                regs_n.op_s = 8'd1;
                regs_n.op_n = 8'd2;
            end
            CMD_READ, CMD_WRITE: begin
                regs_n.sel = d;
                if (!disk_present[d] || !regs_n.drv_ready[d] || !regs_n.drv_motor[d]) begin
                    end_error(c, h, s, n, regs_n.cmd == CMD_WRITE, 1'b0);
                end
                else if (regs_n.cmd == CMD_WRITE && disk_wp[d]) begin
                    end_error(c, h, s, n, 1'b1, 1'b1);
                end
                else if (!chs_valid(c, h, s, n)) begin
                    end_error(c, h, s, n, regs_n.cmd == CMD_WRITE, 1'b0);
                end
                else begin
                    start_dma(regs_n.cmd == CMD_WRITE ? OP_WRITE : OP_READ, c, h, s, n, eot);
                end
            end
            CMD_FORMAT: begin // cmd_in[2] = N, [3] = sectors per track
                regs_n.sel = d;
                if (!disk_present[d] || !regs_n.drv_ready[d] || !regs_n.drv_motor[d] || disk_wp[d]) begin
                    end_error(regs_n.drv_cyl[d], {7'd0, dh[2]}, 8'd1, c, 1'b1, 1'b0);
                end
                else begin
                    start_dma(OP_FORMAT, regs_n.drv_cyl[d], {7'd0, dh[2]}, 8'd1, c, disk_sectors);
                end
            end
            CMD_READ_ID: begin // Result only, without IRQ6
                regs_n.sel = d;
                if (!disk_present[d] || !regs_n.drv_ready[d] || !regs_n.drv_motor[d]) begin
                    regs_n.st0 = {2'b01, 4'h0, d};
                    push7(regs_n.st0, 8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h02);
                end
                else begin
                    regs_n.st0 = {2'b00, 3'b000, dh[2], d};
                    push7(regs_n.st0, 8'h00, 8'h00, regs_n.drv_cyl[d], {7'd0, dh[2]},
                          regs_n.drv_sector[d], 8'h02);
                end
            end
            default: begin // Invalid command: ST0 = 80h
                sense_result(2'b10, regs_n.sel, regs_n.drv_cyl[regs_n.sel]);
                push2(regs_n.st0, regs_n.pcn);
            end
        endcase
        regs_n.cmd_len = '0;
        regs_n.cmd_need = '0;
    endfunction

    // Slow tick: reset and seek completion
    function automatic void tick();
        if (regs_n.op != OP_NONE && regs_n.op_ticks != 5'h1F) begin
            regs_n.op_ticks = regs_n.op_ticks + 5'd1;
        end
        if (regs_n.op == OP_RESET && regs_n.op_ticks >= RESET_TICKS) begin
            logic [3:0][7:0] cyl, sector;
            logic [3:0]      head, ready, motor;
            cyl = regs_n.drv_cyl;
            head = regs_n.drv_head;
            sector = regs_n.drv_sector;
            ready = regs_n.drv_ready;
            motor = regs_n.drv_motor;
            regs_n = REGS_RESET;
            regs_n.drv_cyl = cyl;
            regs_n.drv_head = head;
            regs_n.drv_sector = sector;
            regs_n.drv_ready = ready;
            regs_n.drv_motor = motor;
            sense_result(2'b11, 2'd0, 8'd0);
            regs_n.irq = 1'b1;
            regs_n.mrq = 1'b1;
        end
        else if (regs_n.op == OP_SEEK) begin
            regs_n.drv_cyl[regs_n.sel] = regs_n.op_c;
            sense_result(2'b00, regs_n.sel, regs_n.op_c);
            regs_n.irq = 1'b1;
            regs_n.op = OP_NONE;
            regs_n.busy = 1'b0;
            regs_n.mrq = 1'b1;
        end
    endfunction

    // Interrupt code ic (00 normal, 01 abnormal, 10 invalid, 11 ready changed)
    function automatic void sense_result(logic [1:0] ic, logic [1:0] d, logic [7:0] pcn);
        regs_n.st0 = {ic, 3'b000, drive_bit(regs_n.drv_head, d), d};
        regs_n.pcn = pcn;
    endfunction

    function automatic void end_error(logic [7:0] c, logic [7:0] h, logic [7:0] s, logic [7:0] n,
                                      logic write, logic wp);
        regs_n.st0 = {2'b01, 3'b000, h[0], regs_n.sel};
        regs_n.st1 = wp ? 8'h03 : (write ? 8'h20 : 8'h01);
        regs_n.st2 = write ? 8'h00 : 8'h02;
        push7(regs_n.st0, regs_n.st1, regs_n.st2, c, h, s, n);
        regs_n.irq = 1'b1;
        regs_n.mrq = 1'b1;
    endfunction

    function automatic void start_dma(op_t kind, logic [7:0] c, logic [7:0] h, logic [7:0] s,
                                      logic [7:0] n, logic [7:0] eot);
        regs_n.op = kind;
        regs_n.op_ticks = '0;
        regs_n.op_c = c;
        regs_n.op_h = h;
        regs_n.op_s = s;
        regs_n.op_n = n;
        regs_n.op_eot = eot;
        regs_n.byte_index = '0;
        regs_n.bytes_left = 21'(sector_bytes(n)) * 21'((eot >= s) ? eot - s + 8'd1 : 8'd1);
        regs_n.busy = 1'b1;
        regs_n.drq = 1'b1;
    endfunction

    function automatic void advance_byte();
        regs_n.byte_index = regs_n.byte_index + 21'd1;
        if (regs_n.bytes_left != '0) begin
            regs_n.bytes_left = regs_n.bytes_left - 21'd1;
        end
    endfunction

    // Terminal count ends a data command: result with the last sector, and IRQ6
    function automatic void finish_data();
        logic [7:0] last_r;
        last_r = (regs_n.op_eot >= regs_n.op_s) ? regs_n.op_eot : regs_n.op_s;
        regs_n.drq = 1'b0;
        regs_n.st0 = {2'b00, 3'b000, regs_n.op_h[0], regs_n.sel};
        regs_n.st1 = 8'h00;
        regs_n.st2 = 8'h00;
        push7(regs_n.st0, 8'h00, 8'h00, regs_n.op_c, regs_n.op_h, last_r, regs_n.op_n);
        regs_n.op = OP_NONE;
        regs_n.drv_sector[regs_n.sel] = (last_r < disk_sectors) ? last_r : disk_sectors;
        regs_n.irq = 1'b1;
    endfunction

    // Bit d of a per-drive vector. A variable-index bit select inside a concatenation
    // crashes the Vivado 2022.2 simulator compiler (xelab --O1 and above).
    function automatic logic drive_bit(logic [3:0] v, logic [1:0] d);
        unique case (d)
            2'd0: begin
                return v[0];
            end
            2'd1: begin
                return v[1];
            end
            2'd2: begin
                return v[2];
            end
            default: begin
                return v[3];
            end
        endcase
    endfunction

    // Result Bytes
    function automatic void push(logic [7:0] b);
        if (regs_n.res_len != 5'd16) begin
            regs_n.res[regs_n.res_head + regs_n.res_len[3:0]] = b;
            regs_n.res_len = regs_n.res_len + 5'd1;
        end
        regs_n.dio = 1'b1;
        regs_n.mrq = 1'b1;
        regs_n.busy = 1'b1;
    endfunction

    function automatic void push1(logic [7:0] a);
        push(a);
    endfunction

    function automatic void push2(logic [7:0] a, logic [7:0] b);
        push(a);
        push(b);
    endfunction

    function automatic void push7(logic [7:0] a, logic [7:0] b, logic [7:0] c, logic [7:0] d,
                                  logic [7:0] e, logic [7:0] f, logic [7:0] g);
        push(a);
        push(b);
        push(c);
        push(d);
        push(e);
        push(f);
        push(g);
    endfunction

    // Image Addressing: N > 6 is treated as 512-byte sectors
    function automatic logic [13:0] sector_bytes(logic [7:0] n);
        return (n > 8'd6) ? 14'd512 : 14'(14'd128 << n);
    endfunction

    function automatic logic chs_valid(logic [7:0] c, logic [7:0] h, logic [7:0] s, logic [7:0] n);
        logic [21:0] last;
        if (c >= disk_cyls || h >= {6'd0, disk_heads} || s < 8'd1 || s > disk_sectors) begin
            return 1'b0;
        end
        last = 22'(lba(c, h, s)) * 22'(sector_bytes(n)) + 22'(sector_bytes(n));
        return last <= 22'(disk_cyls) * 22'(disk_heads) * 22'(disk_sectors) * 22'd512;
    endfunction

    function automatic logic [15:0] lba(logic [7:0] c, logic [7:0] h, logic [7:0] s);
        return (16'(c) * 16'(disk_heads) + 16'(h)) * 16'(disk_sectors) + 16'(s) - 16'd1;
    endfunction

    function automatic logic data_valid(regs_t r);
        return chs_valid(r.op_c, r.op_h, r.op_s, r.op_n)
            && 22'(data_offset(r)) < 22'(disk_cyls) * 22'(disk_heads) * 22'(disk_sectors) * 22'd512;
    endfunction

    function automatic logic [20:0] data_offset(regs_t r);
        return 21'(lba(r.op_c, r.op_h, r.op_s)) * 21'(sector_bytes(r.op_n)) + r.byte_index;
    endfunction

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

endmodule
