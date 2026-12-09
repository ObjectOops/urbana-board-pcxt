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
        OP_KEY,    // Queue scancode data for the keyboard
        OP_FLOPPY, // Floppy drive addr[0]: data[0] = disk present, data[1] = write protected,
                   // data[15:8] = cylinders, data[17:16] = heads, data[31:24] = sectors
        OP_DISK,   // Floppy image bytes: drive addr[24], offset addr[20:0], 8 bytes of data
        OP_HDISK,  // Hard disk image bytes: offset addr[23:0], 8 bytes of data
        OP_HDGEOM, // Hard disk present: data[15:0] = cylinders, [23:16] = heads, [31:24] = sectors
        OP_OPTROM  // Option ROM byte at C8000h + addr[13:0] = data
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
    logic [7:0]  kbd_data;

    // Floppy images (up to 1.44 MB each) and a hard disk image (up to 16 MB), served through
    // the mailboxes in place of the MicroBlaze; option ROM (12 KB at C8000h)
    localparam int IMAGE_SIZE = 1474560;
    localparam int HD_SIZE = 1 << 24;
    logic [7:0]  hd_image [HD_SIZE];
    logic [7:0]  optrom [12288];
    logic [7:0]  optrom_rdata;
    logic        hd_present;
    int          hd_cyls, hd_heads, hd_spt;
    logic        ide_busy, ide_resp_host_writes, ide_buf_en, ide_buf_we;
    logic [7:0]  ide_resp_status, ide_resp_error;
    logic [7:0]  ident [512];
    int          ide_lba, ide_left, ide_op;
    int          srv_kind;
    logic [7:0]  fd_image [2][IMAGE_SIZE];
    logic [1:0]  fd_present, fd_wp;
    logic [1:0][7:0] fd_cyls, fd_sectors;
    logic [1:0][1:0] fd_heads;
    logic        fdc_req, fdc_busy, fdc_req_write;
    logic [1:0]  fdc_req_drive;
    logic [11:0] fdc_req_sector;
    logic        ide_req, ide_req_kind;
    logic [55:0] ide_req_taskfile;
    logic        fdc_buf_en, fdc_buf_we;
    logic [8:0]  buf_addr;
    logic [7:0]  buf_wdata, fdc_buf_rdata, ide_buf_rdata;
    logic        srv_on, srv_write, srv_drive;
    int          srv_n, srv_base;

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
        .optrom_rdata(optrom_rdata),
        .cga_io(cga_io),
        .cga_rdata(cga_rdata),
        .cga_phase(cga_phase),
        .cga_wait_en(cga_wait_en),
        .kbd_valid(kbd_valid),
        .kbd_data(kbd_data),
        .kbd_pop(kbd_pop),
        .speaker(speaker),
        .fd_present(fd_present),
        .fd_wp(fd_wp),
        .fd_cyls(fd_cyls),
        .fd_heads(fd_heads),
        .fd_sectors(fd_sectors),
        .fdc_req(fdc_req),
        .fdc_busy(fdc_busy),
        .fdc_req_write(fdc_req_write),
        .fdc_req_drive(fdc_req_drive),
        .fdc_req_sector(fdc_req_sector),
        .ide_enable(hd_present),
        .ide_req(ide_req),
        .ide_busy(ide_busy),
        .ide_req_kind(ide_req_kind),
        .ide_req_taskfile(ide_req_taskfile),
        .ide_resp_status(ide_resp_status),
        .ide_resp_error(ide_resp_error),
        .ide_resp_host_writes(ide_resp_host_writes),
        .buf_clk(clk),
        .fdc_buf_en(fdc_buf_en),
        .fdc_buf_we(fdc_buf_we),
        .ide_buf_en(ide_buf_en),
        .ide_buf_we(ide_buf_we),
        .buf_addr(buf_addr),
        .buf_wdata(buf_wdata),
        .fdc_buf_rdata(fdc_buf_rdata),
        .ide_buf_rdata(ide_buf_rdata),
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

    // Disk Server: answers the mailbox requests as the MicroBlaze firmware does
    // (sw/src/pcxt/disk.c), one buffer byte per clock through the buffers' port A. A read
    // fills a buffer, a write copies a buffer into an image; the buffer's read data follows
    // its address by one clock, so a write lags two clocks. The hard disk is an ATA disk with
    // IDENTIFY, READ/WRITE SECTORS (LBA or CHS), and the no-data commands; requests take
    // effect at a clock enable (ce = 1 here).
    localparam int K_NONE = 0, K_FD_READ = 1, K_FD_WRITE = 2, K_HD_READ = 3, K_HD_WRITE = 4, K_IDENT = 5;
    localparam int IDE_NONE = 0, IDE_READ = 1, IDE_WRITE = 2;
    localparam logic [7:0] ST_READY = 8'h50, ST_DRQ = 8'h08, ST_ERR = 8'h01;

    always @(posedge clk) begin
        fdc_buf_en <= 1'b0;
        fdc_buf_we <= 1'b0;
        ide_buf_en <= 1'b0;
        ide_buf_we <= 1'b0;
        if (!srv_on) begin
            if (fdc_req) begin
                srv_on <= 1'b1;
                fdc_busy <= 1'b1;
                srv_n <= 0;
                srv_kind <= fdc_req_write ? K_FD_WRITE : K_FD_READ;
                srv_drive <= fdc_req_drive[0];
                srv_base <= int'(fdc_req_sector) * 512;
            end
            else if (ide_req) begin
                srv_on <= 1'b1;
                ide_busy <= 1'b1;
                srv_n <= 0;
                ide_command();
            end
        end
        else if (srv_kind != K_NONE && srv_n < 514) begin
            if (srv_n < 512) begin
                buf_addr <= 9'(srv_n);
                unique case (srv_kind)
                    K_FD_READ: begin
                        fdc_buf_en <= 1'b1;
                        fdc_buf_we <= 1'b1;
                        buf_wdata <= (srv_base + srv_n < IMAGE_SIZE) ? fd_image[srv_drive][srv_base + srv_n] : 8'hFF;
                    end
                    K_FD_WRITE: begin
                        fdc_buf_en <= 1'b1;
                    end
                    K_HD_READ: begin
                        ide_buf_en <= 1'b1;
                        ide_buf_we <= 1'b1;
                        buf_wdata <= hd_image[srv_base + srv_n];
                    end
                    K_IDENT: begin
                        ide_buf_en <= 1'b1;
                        ide_buf_we <= 1'b1;
                        buf_wdata <= ident[srv_n];
                    end
                    default: begin // K_HD_WRITE
                        ide_buf_en <= 1'b1;
                    end
                endcase
            end
            if (srv_n >= 2) begin
                if (srv_kind == K_FD_WRITE && srv_base + srv_n - 2 < IMAGE_SIZE) begin
                    fd_image[srv_drive][srv_base + srv_n - 2] <= fdc_buf_rdata;
                end
                if (srv_kind == K_HD_WRITE) begin
                    hd_image[srv_base + srv_n - 2] <= ide_buf_rdata;
                end
            end
            srv_n <= srv_n + 1;
        end
        else begin
            srv_on <= 1'b0;
            fdc_busy <= 1'b0;
            ide_busy <= 1'b0;
        end
    end

    // Hard disk request: decide the answer and the buffer transfer
    task automatic ide_command();
        logic [7:0] cmd, dh;
        int         count, lba, total;
        cmd = ide_req_taskfile[55:48];
        dh = ide_req_taskfile[47:40];
        total = hd_cyls * hd_heads * hd_spt;
        srv_kind <= K_NONE;
        ide_resp_error <= 8'h00;
        ide_resp_host_writes <= 1'b0;
        if (ide_req_kind) begin
            // A data buffer is done
            if (ide_op == IDE_WRITE) begin
                srv_kind <= K_HD_WRITE;
                srv_base <= ide_lba * 512;
                ide_lba = ide_lba + 1;
            end
            ide_left = ide_left - 1;
            if (ide_op == IDE_READ && ide_left > 0) begin
                ide_lba = ide_lba + 1;
                srv_kind <= K_HD_READ;
                srv_base <= ide_lba * 512;
                ide_resp_status <= ST_READY | ST_DRQ;
            end
            else if (ide_op == IDE_WRITE && ide_left > 0) begin
                ide_resp_status <= ST_READY | ST_DRQ;
                ide_resp_host_writes <= 1'b1;
            end
            else begin
                ide_op = IDE_NONE;
                ide_resp_status <= ST_READY;
            end
            return;
        end
        ide_op = IDE_NONE;
        if (dh[4]) begin
            ide_resp_status <= ST_READY | ST_ERR;
            ide_resp_error <= 8'h04;
            return;
        end
        unique casez (cmd)
            8'h20, 8'h21, 8'h30, 8'h31, 8'h40, 8'h41: begin
                count = (ide_req_taskfile[15:8] == 8'd0) ? 256 : int'(ide_req_taskfile[15:8]);
                if (dh[6]) begin
                    lba = (int'(dh[3:0]) << 24) | (int'(ide_req_taskfile[39:32]) << 16)
                        | (int'(ide_req_taskfile[31:24]) << 8) | int'(ide_req_taskfile[23:16]);
                end
                else begin
                    lba = ((int'(ide_req_taskfile[39:24]) * hd_heads + int'(dh[3:0])) * hd_spt)
                        + int'(ide_req_taskfile[23:16]) - 1;
                end
                if (lba + count > total) begin
                    ide_resp_status <= ST_READY | ST_ERR;
                    ide_resp_error <= 8'h10;
                end
                else if (cmd == 8'h20 || cmd == 8'h21) begin
                    ide_op = IDE_READ;
                    ide_lba = lba;
                    ide_left = count;
                    srv_kind <= K_HD_READ;
                    srv_base <= lba * 512;
                    ide_resp_status <= ST_READY | ST_DRQ;
                end
                else if (cmd == 8'h30 || cmd == 8'h31) begin
                    ide_op = IDE_WRITE;
                    ide_lba = lba;
                    ide_left = count;
                    ide_resp_status <= ST_READY | ST_DRQ;
                    ide_resp_host_writes <= 1'b1;
                end
                else begin
                    ide_resp_status <= ST_READY;
                end
            end
            8'hEC: begin
                identify(total);
                srv_kind <= K_IDENT;
                ide_resp_status <= ST_READY | ST_DRQ;
            end
            8'h91, 8'hEF, 8'h1?, 8'h7?: begin
                ide_resp_status <= ST_READY;
            end
            default: begin
                ide_resp_status <= ST_READY | ST_ERR;
                ide_resp_error <= 8'h04;
            end
        endcase
    endtask

    // IDENTIFY DEVICE data: words little endian, strings with the first character high
    task automatic identify(input int total);
        string model;
        for (int i = 0; i < 512; i++) begin
            ident[i] = 8'h00;
        end
        put_word(0, 16'h0040);
        put_word(1, 16'(hd_cyls));
        put_word(3, 16'(hd_heads));
        put_word(6, 16'(hd_spt));
        put_word(49, 16'h0200);
        put_word(53, 16'h0001);
        put_word(54, 16'(hd_cyls));
        put_word(55, 16'(hd_heads));
        put_word(56, 16'(hd_spt));
        put_word(57, 16'(total));
        put_word(58, 16'(total >> 16));
        put_word(60, 16'(total));
        put_word(61, 16'(total >> 16));
        model = "PCXT SIM DISK";
        for (int i = 0; i < 40; i++) begin
            ident[2 * (27 + i / 2) + ((i % 2) ? 0 : 1)] = (i < model.len()) ? model[i] : 8'h20;
        end
    endtask

    task automatic put_word(input int w, input logic [15:0] v);
        ident[2 * w] = v[7:0];
        ident[2 * w + 1] = v[15:8];
    endtask

    // Option ROM: block memory on the board, address read at the end of each cycle
    always @(posedge clk) begin
        optrom_rdata <= (mem_addr[13:0] < 14'd12288) ? optrom[mem_addr[13:0]] : 8'hFF;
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

    // I/O Log, emptied by the driver between RUN commands. With LOG_ALL it also records each
    // floppy mailbox request as a pseudo port access: port F000h + sector (image offset /
    // 512), data = {write, drive}.
    always @(posedge clk) begin
        if (!rst && io_trace.valid && (log_mode == LOG_ALL || (log_mode == LOG_UNMAPPED && !io_trace.mapped))) begin
            log_push({cycles[37:0], io_trace.write, io_trace.mapped, io_trace.port, io_trace.data});
        end
        if (!rst && log_mode == LOG_ALL && !srv_on && fdc_req) begin
            log_push({cycles[37:0], 1'b1, 1'b1, 4'hF, fdc_req_sector, 5'd0, fdc_req_write, fdc_req_drive});
        end
    end

    task automatic log_push(input logic [63:0] e);
        if (log_len < LOG_DEPTH) begin
            log_buf[(log_head + log_len) % LOG_DEPTH] = e;
            log_len++;
        end
        else begin
            log_lost++;
        end
    endtask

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
        fd_present = '0;
        fd_wp = '0;
        fd_cyls = {8'd40, 8'd40};
        fd_heads = {2'd2, 2'd2};
        fd_sectors = {8'd9, 8'd9};
        fdc_busy = 1'b0;
        ide_busy = 1'b0;
        hd_present = 1'b0;
        hd_cyls = 0;
        hd_heads = 0;
        hd_spt = 0;
        ide_op = 0;
        ide_lba = 0;
        ide_left = 0;
        srv_kind = 0;
        ide_resp_status = 8'h50;
        ide_resp_error = 8'h00;
        ide_resp_host_writes = 1'b0;
        ide_buf_en = 1'b0;
        ide_buf_we = 1'b0;
        for (int i = 0; i < 12288; i++) begin
            optrom[i] = 8'hFF;
        end
        srv_on = 1'b0;
        srv_n = 0;
        fdc_buf_en = 1'b0;
        fdc_buf_we = 1'b0;
        buf_addr = '0;
        buf_wdata = '0;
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
            OP_FLOPPY: begin
                fd_present[cmd_addr[0]] = cmd_data[0];
                fd_wp[cmd_addr[0]] = cmd_data[1];
                fd_cyls[cmd_addr[0]] = cmd_data[15:8];
                fd_heads[cmd_addr[0]] = cmd_data[17:16];
                fd_sectors[cmd_addr[0]] = cmd_data[31:24];
            end
            OP_HDISK: begin
                for (int i = 0; i < 8; i++) begin
                    hd_image[int'(cmd_addr[23:0]) + i] = cmd_data[8 * i +: 8];
                end
            end
            OP_HDGEOM: begin
                hd_present = 1'b1;
                hd_cyls = int'(cmd_data[15:0]);
                hd_heads = int'(cmd_data[23:16]);
                hd_spt = int'(cmd_data[31:24]);
            end
            OP_OPTROM: begin
                optrom[cmd_addr[13:0]] = cmd_data[7:0];
            end
            OP_DISK: begin
                for (int i = 0; i < 8; i++) begin
                    if (int'(cmd_addr[20:0]) + i < IMAGE_SIZE) begin
                        fd_image[cmd_addr[24]][int'(cmd_addr[20:0]) + i] = cmd_data[8 * i +: 8];
                    end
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
