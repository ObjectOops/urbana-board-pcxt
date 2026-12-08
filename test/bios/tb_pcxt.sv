`timescale 1ns/1ps
// Interactive BIOS testbench for the PC/XT system, driven through XSI by run_bios.cpp.
// The testbench owns the clock, the RAM, and the BIOS ROM; the CGA card and the capture
// side of the scan converter are the synthesis RTL. The driver
// loads the ROM, resets the system, and then alternates RUN commands with reads of the
// screen and the I/O log. Every command sets done when it has finished; only RESET and
// RUN take simulation time.
module tb_pcxt import cpu8088_pkg::*, periph_pkg::*; (
    input  logic        cmd_stb,   // Every change executes one command
    input  logic [3:0]  cmd_op,
    input  logic [31:0] cmd_addr,
    input  logic [63:0] cmd_data,
    input  logic        vcd_en,    // Dump pcxt.vcd during RUN
    output logic        done,
    output logic [63:0] rd_data    // Result of OP_READ
);
    // Command Port, keep in step with run_bios.cpp
    typedef enum logic [3:0] {
        OP_NOP,
        OP_ROM,    // ROM byte, rom[addr] = data
        OP_MEM,    // RAM byte, ram[addr] = data
        OP_CONFIG, // data[6:0] = RAM size in 16 KB blocks, data[9:8] = I/O log mode,
                   // data[23:16] = switches SW1, data[24] = CGA wait states off
        OP_RESET,  // Clear RAM, then reset the system for a few cycles
        OP_RUN,    // Run data CPU cycles
        OP_READ,   // rd_data = item addr, see read_item
        OP_KEY     // Queue scancode data for the keyboard
    } op_t;

    // I/O log modes
    localparam logic [1:0] LOG_OFF = 2'd0;      // Nothing
    localparam logic [1:0] LOG_UNMAPPED = 2'd1; // Accesses to ports no device decodes
    localparam logic [1:0] LOG_ALL = 2'd2;      // Every I/O transfer

    // Read items
    localparam logic [31:0] RD_VRAM = 32'h0000;    // Up to 07FFh: video RAM bytes 8i to 8i+7
    localparam logic [31:0] RD_CYCLES = 32'h1000;  // CPU cycles since reset
    localparam logic [31:0] RD_CGA = 32'h1001;     // Mode, color, and CRTC R10 to R15
    localparam logic [31:0] RD_VWRITES = 32'h1002; // Video RAM write count
    localparam logic [31:0] RD_LOGLEN = 32'h1003;  // I/O log entries, and lost entries
    localparam logic [31:0] RD_LOGPOP = 32'h1004;  // Oldest I/O log entry, removed
    localparam logic [31:0] RD_CPU = 32'h1005;     // Bus address and T-state
    localparam logic [31:0] RD_FB = 32'h10000;     // Up to 1257Fh: frame buffer words 2i (low
                                                   // half) and 2i + 1, see cga_scan

    localparam int LOG_DEPTH = 4096;
    localparam int KEY_DEPTH = 64;

    // Memory, and copies of the CGA's video RAM and frame buffer (block memory IPs, whose
    // contents the driver cannot read), kept from their write ports
    logic [7:0]  ram [1 << 20];
    logic [7:0]  rom [8192];
    logic [7:0]  vram_copy [16384];
    logic [31:0] fb_copy0 [9600];
    logic [31:0] fb_copy1 [9600];

    // Settings and Counters
    logic [6:0]  ram_size;
    logic [7:0]  switches;
    logic [1:0]  log_mode;
    logic        cga_wait_en;
    logic [31:0] vram_writes;
    logic [63:0] cycles;
    logic        vcd_open;

    // I/O log entries: cycle[37:0], write, mapped, port[15:0], data[7:0]
    logic [63:0] log_buf [LOG_DEPTH];
    int          log_head, log_len, log_lost;

    // Scancodes for the keyboard
    logic [7:0]  key_buf [KEY_DEPTH];
    int          key_head, key_len;

    // DUT
    logic        clk, rst;
    logic [19:0] mem_addr;
    logic [7:0]  mem_wdata, ram_rdata, vram_rdata, rom_rdata, cga_rdata;
    logic [3:0]  cga_phase;
    logic        pix_valid, pix_wide;
    logic [6:0]  pix_col;
    logic [9:0]  pix_line;
    logic [15:0][3:0] pix;
    logic        ram_rd, ram_wr, vram_rd, vram_wr, ram_req, ram_late;
    io_req_t     cga_io;
    cpu_bus_t    cpu_bus;
    io_trace_t   io_trace;
    logic        kbd_valid, kbd_pop, speaker;
    logic [1:0]  disk_drive;
    logic [20:0] disk_offset;
    logic        disk_rd, disk_wr;
    logic [7:0]  disk_wdata;
    logic [7:0]  kbd_data;

    pcxt_system u_sys (
        .clk(clk),
        .ce(1'b1),
        .rst(rst),
        .ram_size(ram_size),
        .switches(switches),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .ram_rd(ram_rd),
        .ram_wr(ram_wr),
        .ram_rdata(ram_rdata),
        .ram_req(ram_req),
        .ram_ready(1'b1),
        .ram_late(ram_late),
        .vram_rd(vram_rd),
        .vram_wr(vram_wr),
        .vram_rdata(vram_rdata),
        .rom_rdata(rom_rdata),
        .cga_io(cga_io),
        .cga_rdata(cga_rdata),
        .cga_phase(cga_phase),
        .cga_wait_en(cga_wait_en),
        .kbd_valid(kbd_valid),
        .kbd_data(kbd_data),
        .kbd_pop(kbd_pop),
        .speaker(speaker),
        .disk_present(4'b0000),
        .disk_wp(4'b0000),
        .disk_cyls(8'd40),
        .disk_heads(2'd2),
        .disk_sectors(8'd9),
        .disk_drive(disk_drive),
        .disk_offset(disk_offset),
        .disk_rd(disk_rd),
        .disk_rdata(8'hFF),
        .disk_wr(disk_wr),
        .disk_wdata(disk_wdata),
        .cpu_bus(cpu_bus),
        .io_trace(io_trace)
    );

    cga u_cga (
        .clk(clk),
        .ce(1'b1),
        .rst(rst),
        .vram_addr(mem_addr[13:0]),
        .vram_wr(vram_wr),
        .vram_wdata(mem_wdata),
        .vram_rdata(vram_rdata),
        .io(cga_io),
        .io_rdata(cga_rdata),
        .dot_phase(cga_phase),
        .pix_valid(pix_valid),
        .pix_col(pix_col),
        .pix_line(pix_line),
        .pix_wide(pix_wide),
        .pix(pix)
    );

    // Capture side only; the video side is held in reset
    cga_scan u_scan (
        .clk(clk),
        .ce(1'b1),
        .pix_valid(pix_valid),
        .pix_col(pix_col),
        .pix_line(pix_line),
        .pix_wide(pix_wide),
        .pix(pix),
        .win_col(7'd14),
        .win_line(10'd2),
        .vclk(clk),
        .vrst(1'b1),
        .rgb(),
        .hsync_n(),
        .vsync_n(),
        .de()
    );

    // Video RAM write count, tells the driver to redraw; the copies follow every write
    always @(posedge clk) begin
        if (!rst && vram_wr) begin
            vram_writes++;
        end
        if (vram_wr) begin
            vram_copy[mem_addr[13:0]] <= mem_wdata;
        end
        if (u_scan.we0) begin
            fb_copy0[u_scan.waddr0] <= u_scan.wdata0;
        end
        if (u_scan.we1) begin
            fb_copy1[u_scan.waddr1] <= u_scan.wdata1;
        end
    end

    // RAM and ROM as block RAM on the board: the address is read at the end of each cycle,
    // the data follows in the next; writes at the end of the cycle. Plain always blocks,
    // because the commands also write these variables.
    always @(posedge clk) begin
        ram_rdata <= ram[mem_addr];
        rom_rdata <= rom[mem_addr[12:0]];
        if (ram_wr) begin
            ram[mem_addr] <= mem_wdata;
        end
    end

    // Keyboard Queue, filled by OP_KEY
    always_comb begin
        kbd_valid = key_len > 0;
        kbd_data = key_buf[key_head];
    end

    always @(posedge clk) begin
        if (!rst && kbd_pop && key_len > 0) begin
            key_head = (key_head + 1) % KEY_DEPTH;
            key_len--;
        end
    end

    // I/O Log, emptied by the driver between RUN commands
    always @(posedge clk) begin
        if (!rst && io_trace.valid && (log_mode == LOG_ALL || (log_mode == LOG_UNMAPPED && !io_trace.mapped))) begin
            if (log_len < LOG_DEPTH) begin
                log_buf[(log_head + log_len) % LOG_DEPTH] = {cycles[37:0], io_trace.write, io_trace.mapped,
                                                            io_trace.port, io_trace.data};
                log_len++;
            end
            else begin
                log_lost++;
            end
        end
    end

    initial begin
        clk = 1'b0;
        rst = 1'b1;
        done = 1'b0;
        rd_data = '0;
        ram_size = 7'd40;
        switches = 8'h6D;
        log_mode = LOG_OFF;
        cga_wait_en = 1'b1;
        vram_writes = '0;
        cycles = '0;
        vcd_open = 1'b0;
        log_head = 0;
        log_len = 0;
        log_lost = 0;
        key_head = 0;
        key_len = 0;
        for (int i = 0; i < 8192; i++) begin
            rom[i] = 8'hFF;
        end
        clear_ram();
        // The block memory IPs start cleared, and so do their copies. The card keeps them
        // through reset.
        for (int i = 0; i < 16384; i++) begin
            vram_copy[i] = '0;
        end
        for (int i = 0; i < 9600; i++) begin
            fb_copy0[i] = '0;
            fb_copy1[i] = '0;
        end
    end

    // Command Execution
    always @(cmd_stb) begin
        done = 1'b0;
        unique case (op_t'(cmd_op))
            OP_ROM: begin
                rom[cmd_addr[12:0]] = cmd_data[7:0];
            end
            OP_MEM: begin
                ram[cmd_addr[19:0]] = cmd_data[7:0];
            end
            OP_CONFIG: begin
                ram_size = (cmd_data[6:0] > 7'd46) ? 7'd46 : cmd_data[6:0];
                log_mode = cmd_data[9:8];
                switches = cmd_data[23:16];
                cga_wait_en = !cmd_data[24];
            end
            OP_RESET: begin
                clear_ram();
                rst = 1'b1;
                for (int i = 0; i < 4; i++) begin
                    clock();
                end
                rst = 1'b0;
                cycles = '0;
                log_head = 0;
                log_len = 0;
                log_lost = 0;
                key_head = 0;
                key_len = 0;
            end
            OP_RUN: begin
                if (vcd_en) begin
                    if (!vcd_open) begin
                        $dumpfile("pcxt.vcd");
                        $dumpvars(0, u_sys);
                        vcd_open = 1'b1;
                    end
                    $dumpon;
                end
                for (longint i = 0; i < longint'(cmd_data); i++) begin
                    clock();
                    cycles++;
                end
                if (vcd_en) begin
                    $dumpflush;
                    $dumpoff;
                end
            end
            OP_READ: begin
                rd_data = read_item(cmd_addr);
            end
            OP_KEY: begin
                if (key_len < KEY_DEPTH) begin
                    key_buf[(key_head + key_len) % KEY_DEPTH] = cmd_data[7:0];
                    key_len++;
                end
            end
            default: begin
            end
        endcase
        done = 1'b1;
    end

    task automatic clock();
        #4;
        clk = 1'b1;
        #1;
        clk = 1'b0;
    endtask

    task automatic clear_ram();
        for (int i = 0; i < (1 << 20); i++) begin
            ram[i] = '0;
        end
    endtask

    function automatic logic [63:0] read_item(logic [31:0] item);
        logic [63:0] v;
        v = '0;
        if (item < 32'h0800) begin
            for (int i = 0; i < 8; i++) begin
                v[8 * i +: 8] = vram_copy[{item[10:0], 3'(i)}];
            end
        end
        else if (item >= RD_FB && item < RD_FB + 32'd9600) begin
            v = {fb_copy1[item - RD_FB], fb_copy0[item - RD_FB]};
        end
        else begin
            unique case (item)
                RD_CYCLES: begin
                    v = cycles;
                end
                RD_CGA: begin
                    v = {u_cga.regs.crtc.r[15], u_cga.regs.crtc.r[14], u_cga.regs.crtc.r[13], u_cga.regs.crtc.r[12],
                         u_cga.regs.crtc.r[11], u_cga.regs.crtc.r[10], u_cga.regs.color, u_cga.regs.mode};
                end
                RD_VWRITES: begin
                    v = 64'(vram_writes);
                end
                RD_LOGLEN: begin
                    v = {32'(log_lost), 32'(log_len)};
                end
                RD_LOGPOP: begin
                    if (log_len > 0) begin
                        v = log_buf[log_head];
                        log_head = (log_head + 1) % LOG_DEPTH;
                        log_len--;
                    end
                end
                RD_CPU: begin
                    v = {41'(0), cpu_bus.tstate, cpu_bus.addr};
                end
                default: begin
                end
            endcase
        end
        return v;
    endfunction

endmodule
