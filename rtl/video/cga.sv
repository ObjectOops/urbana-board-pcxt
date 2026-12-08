// IBM Color Graphics Adapter: 16 KB video RAM, a 6845 CRTC, the mode, color select, and
// status registers, and the character and graphics generator.
//
// Timing: the dot clock is 14.318 MHz, three dots per CPU cycle. Each CPU cycle first
// applies the CPU's I/O access, then advances three dots; at most one character boundary
// falls in a cycle, since a character is 8 dots (80-column text) or 16 dots (all other
// modes). At a boundary the card draws the character, steps the CRTC, and moves the beam
// of a simple monitor model, which turns the sync outputs into raster positions.
//
// Memories read their address at the end of a CPU cycle and deliver the data in the next
// one: the CPU port is read in T3 for an address stable since T1, and the character
// fetch for the next boundary reads the CRTC address of the state after this cycle.
//
// Ports 3D0h to 3DFh: 0, 2, 4 = CRTC index; 1, 3, 5 = CRTC data; 8 = mode; 9 = color
// select; Ah = status; Bh clears and Ch sets the light pen trigger (read or write).
module cga import periph_pkg::*; (
    input  logic             clk,
    input  logic             ce,         // One CPU cycle per pulse
    input  logic             rst,

    // CPU access to video RAM, at B8000h to BFFFFh (16 KB, mirrored)
    input  logic [13:0]      vram_addr,
    input  logic             vram_wr,
    input  logic [7:0]       vram_wdata,
    output logic [7:0]       vram_rdata, // Byte at the vram_addr of the last cycle

    input  io_req_t          io,
    output logic [7:0]       io_rdata,

    output logic [3:0]       dot_phase,  // Dot clock count mod 16 at the start of this cycle

    // One character on the raster: pix_col is the beam position in units of 8 dots,
    // pix_line the beam line. pix[0] is the leftmost dot, as an RGBI color.
    output logic             pix_valid,
    output logic [6:0]       pix_col,
    output logic [9:0]       pix_line,
    output logic             pix_wide,   // 16 dots, else 8
    output logic [15:0][3:0] pix
);
    // CRTC register numbers
    typedef enum logic [4:0] {
        R_HTOTAL = 5'd0,
        R_HDISP = 5'd1,
        R_HSYNC_POS = 5'd2,
        R_SYNC_WIDTH = 5'd3,
        R_VTOTAL = 5'd4,
        R_VTOTAL_ADJ = 5'd5,
        R_VDISP = 5'd6,
        R_VSYNC_POS = 5'd7,
        R_INTERLACE = 5'd8,
        R_MAX_SCAN = 5'd9,
        R_CURSOR_START = 5'd10,
        R_CURSOR_END = 5'd11,
        R_START_H = 5'd12,
        R_START_L = 5'd13,
        R_CURSOR_H = 5'd14,
        R_CURSOR_L = 5'd15,
        R_LPEN_H = 5'd16,
        R_LPEN_L = 5'd17,
        R_NONE = 5'd18
    } crtc_reg_t;

    // Mode register bits
    localparam int M_HIRES_TEXT = 0;
    localparam int M_GRAPHICS = 1;
    localparam int M_BW = 2;
    localparam int M_ENABLE = 3;
    localparam int M_HIRES_GFX = 4;
    localparam int M_BLINK = 5;

    // Monitor model: the beam returns this many characters after the CRTC's hsync starts
    // (at most), and a vertical retrace is refused before this beam line
    localparam logic [4:0] MON_HSYNC_HCHAR = 5'd10;
    localparam logic [4:0] MON_HSYNC_LCHAR = 5'd5;
    localparam logic [9:0] MON_VSYNC_MIN = 10'd64;
    localparam logic [6:0] BEAM_COLS = 7'd114; // 912 dots per line

    // 6845 CRTC state. Counter names follow the chip: C0 horizontal character, C9 line in
    // the character row, C4 character row, C3L hsync width, C3H vsync lines, C5 vertical
    // total adjust.
    typedef struct packed {
        logic [17:0][7:0] r;            // R0 to R17
        logic [4:0]       sel;          // Selected register, R_NONE for an invalid index
        logic             cur_en;       // Cursor enabled (R10 bits 6 to 5 not 01)
        logic             cur_blink;    // Cursor blinks
        logic             cur_slow;     // Blink period 16 frames instead of 8
        logic             cur_active;   // Between the cursor start and end lines
        logic             blink;        // Cursor blink phase
        logic [3:0]       frames;       // Frames started, mod 16
        logic [15:0]      start_latch;  // Start address of the current frame
        logic [7:0]       c0;
        logic [4:0]       c9;
        logic [7:0]       c4;
        logic [4:0]       c3h;
        logic [3:0]       c3l;
        logic [5:0]       c5;
        logic             in_adjust;    // In the vertical total adjust lines
        logic             last_line;
        logic             prev_last_line;
        logic [15:0]      vma;          // Video memory address
        logic [15:0]      vma_row;      // Address of the next character row
        logic             hsync;
        logic             vsync;
        logic             hde;          // Horizontal display enable
        logic             vde;          // Vertical display enable
        logic             last_vsync_line;
    } crtc_t;

    // Registers
    typedef struct packed {
        crtc_t      crtc;
        logic [7:0] mode;
        logic [7:0] color;
        logic       clock_pending;  // Character clock change waits for a 16-dot boundary
        logic       lchar;          // 16-dot character clock
        logic [3:0] ticks;          // Dot count mod 16
        logic       lpen;           // Light pen trigger
        logic [3:0] blink_frames;   // Monitor frames, mod 16
        logic       cursor_on;      // Cursor blink phase of the card, true = visible
        logic       text_off;       // Text blink phase, true = blinking characters hidden
        logic [6:0] beam_col;
        logic [9:0] beam_line;
        logic [4:0] hsync_wait;     // Characters until the monitor's horizontal retrace
        logic       vsync_pending;  // A CRTC vsync ended, retrace at the next hsync
        logic       odd_sel;        // CPU read of the last cycle is an odd byte
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.crtc.sel = R_HTOTAL;
        r.crtc.cur_blink = 1'b1;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    // Video RAM in two banks of 8 KB, even and odd bytes; the CRTC's character fetch reads
    // a word (character and attribute, or two graphics bytes) from both banks at once
    logic [7:0]  vram_even [8192];
    logic [7:0]  vram_odd [8192];
    logic [7:0]  cpu_even_q, cpu_odd_q, fetch_even_q, fetch_odd_q;
    logic [12:0] fetch_index;

    // Character ROM (thick 8x8 font)
    logic [7:0] font [2048];

    always_comb begin
        logic [4:0]  to_char;
        logic [3:0]  tick_at;
        logic        char_tick, was_hsync, was_vsync, in_raster;
        logic [3:0]  width;
        regs_n = regs;

        dot_phase = regs.ticks;

        // CPU Phase: register reads see the state at the start of the cycle; writes take
        // effect before the dots of this cycle
        io_rdata = read_port(io.addr);
        if (io.rd || io.wr) begin
            if (io.addr == 4'hB) begin
                regs_n.lpen = 1'b0;
            end
            else if (io.addr == 4'hC) begin
                if (!regs.lpen) begin
                    regs_n.crtc.r[R_LPEN_H] = {2'b00, regs.crtc.vma[13:8]};
                    regs_n.crtc.r[R_LPEN_L] = regs.crtc.vma[7:0];
                end
                regs_n.lpen = 1'b1;
            end
        end
        if (io.wr) begin
            unique case (io.addr)
                4'h0, 4'h2, 4'h4: begin
                    regs_n.crtc.sel = (io.wdata > 8'd17) ? R_NONE : io.wdata[4:0];
                end
                4'h1, 4'h3, 4'h5: begin
                    regs_n.crtc = crtc_write(regs_n.crtc, io.wdata);
                end
                4'h8: begin
                    if (io.wdata[M_HIRES_TEXT] != regs.mode[M_HIRES_TEXT]) begin
                        regs_n.clock_pending = 1'b1;
                    end
                    regs_n.mode = io.wdata;
                    regs_n = update_clock(regs_n, regs.ticks);
                end
                4'h9: begin
                    regs_n.color = io.wdata;
                end
                default: begin
                end
            endcase
        end

        // Dot Phase: three dots, with at most one character boundary
        to_char = (regs_n.lchar ? 5'd16 : 5'd8) - {1'b0, regs.ticks & (regs_n.lchar ? 4'hF : 4'h7)};
        char_tick = to_char <= 5'd3;
        tick_at = regs.ticks + to_char[3:0];
        regs_n.ticks = regs.ticks + 4'd3;

        pix_valid = 1'b0;
        pix_col = regs_n.beam_col;
        pix_line = regs_n.beam_line;
        pix_wide = regs_n.lchar;
        pix = draw(regs_n);

        if (char_tick) begin
            // Draw this character with the state before the CRTC steps. The XT monitor
            // model stops drawing at the end of a 262-line raster.
            in_raster = regs_n.beam_line < 10'd261
                     || (regs_n.beam_line == 10'd261 && regs_n.beam_col < (regs_n.lchar ? 7'd112 : 7'd113));
            if (in_raster) begin
                pix_valid = 1'b1;
                regs_n.beam_col = regs_n.beam_col + (regs_n.lchar ? 7'd2 : 7'd1);
                if (regs_n.beam_col >= BEAM_COLS) begin
                    regs_n.beam_col = '0;
                    regs_n.beam_line = next_line(regs_n.beam_line);
                end
            end

            was_hsync = regs_n.crtc.hsync;
            was_vsync = regs_n.crtc.vsync;
            regs_n.crtc = crtc_tick(regs_n.crtc);

            // Monitor: retrace after the CRTC's sync pulses
            if (was_vsync && !regs_n.crtc.vsync) begin
                regs_n.vsync_pending = 1'b1;
            end
            if (regs_n.hsync_wait != 5'd0) begin
                regs_n.hsync_wait = regs_n.hsync_wait - 5'd1;
                if (regs_n.hsync_wait == 5'd0) begin
                    if (regs_n.vsync_pending) begin
                        regs_n.vsync_pending = 1'b0;
                        if (regs_n.beam_line > MON_VSYNC_MIN) begin
                            regs_n.beam_col = '0;
                            regs_n.beam_line = '0;
                            regs_n = frame_blink(regs_n);
                        end
                    end
                    if (regs_n.beam_col != 7'd0) begin
                        regs_n.beam_line = next_line(regs_n.beam_line);
                    end
                    regs_n.beam_col = '0;
                end
            end
            if (!was_hsync && regs_n.crtc.hsync) begin
                width = regs_n.crtc.r[R_SYNC_WIDTH][3:0];
                regs_n.hsync_wait = min5((width == 4'd0) ? 5'd16 : {1'b0, width},
                                         regs_n.lchar ? MON_HSYNC_LCHAR : MON_HSYNC_HCHAR);
            end
            regs_n = update_clock(regs_n, tick_at);
        end

        // Character fetch for the next boundary: text reads the character and attribute at
        // twice the CRTC address; graphics reads two bytes, odd lines from the second 8 KB
        if (regs_n.mode[M_GRAPHICS]) begin
            fetch_index = {regs_n.crtc.c9[0], regs_n.crtc.vma[11:0]};
        end
        else begin
            fetch_index = regs_n.crtc.vma[12:0];
        end

        regs_n.odd_sel = vram_addr[0];
        vram_rdata = regs.odd_sel ? cpu_odd_q : cpu_even_q;
    end

    // One character of dots for state r. The fetched word is the character and attribute
    // (text) or two graphics bytes.
    function automatic logic [15:0][3:0] draw(regs_t r);
        logic [15:0][3:0] p;
        logic [7:0]       glyph, b0, b1;
        logic [3:0]       fg, bg, alt, overscan;
        logic             hires_gfx, text_hidden;
        logic [1:0]       v;
        b0 = fetch_even_q;
        b1 = fetch_odd_q;
        glyph = font[{b0, r.crtc.c9[2:0]}];
        fg = b1[3:0];
        bg = r.mode[M_BLINK] ? {1'b0, b1[6:4]} : b1[7:4];
        text_hidden = r.mode[M_BLINK] && b1[7] && r.text_off;
        hires_gfx = r.mode[M_HIRES_GFX];
        alt = r.color[3:0];
        overscan = hires_gfx ? 4'd0 : alt;
        p = {16{overscan}};
        if (crtc_den(r.crtc)) begin
            if (!r.mode[M_GRAPHICS]) begin
                if (crtc_cursor(r.crtc) && r.cursor_on) begin
                    p = {16{fg}};
                end
                else if (!r.mode[M_ENABLE]) begin
                    p = '0;
                end
                else if (text_hidden) begin
                    p = {16{bg}};
                end
                else begin
                    for (int i = 0; i < 16; i++) begin
                        if (r.lchar) begin
                            p[i] = glyph[7 - i / 2] ? fg : bg;
                        end
                        else begin
                            p[i] = glyph[7 - i % 8] ? fg : bg;
                        end
                    end
                end
            end
            else if (!r.lchar) begin
                // Graphics with the 8-dot clock: 640 graphics draws nothing, 320 graphics
                // the overscan color
                p = hires_gfx ? '0 : {16{overscan}};
            end
            else if (hires_gfx) begin
                for (int i = 0; i < 8; i++) begin
                    p[i] = (r.mode[M_ENABLE] && b0[7 - i]) ? alt : 4'd0;
                    p[i + 8] = (r.mode[M_ENABLE] && b1[7 - i]) ? alt : 4'd0;
                end
            end
            else if (!r.mode[M_ENABLE]) begin
                p = {16{alt}};
            end
            else begin
                for (int i = 0; i < 8; i++) begin
                    v = b0[7 - 2 * (i / 2) -: 2];
                    p[i] = (v == 2'd0) ? alt : palette(r, v);
                    v = b1[7 - 2 * (i / 2) -: 2];
                    p[i + 8] = (v == 2'd0) ? alt : palette(r, v);
                end
            end
        end
        return p;
    endfunction

    // Color of graphics value v (1 to 3) in 320x200: palette bit 5 of the color select
    // picks green/red/brown or cyan/magenta/white, bit 4 the intensity. With the B/W mode
    // bit the palette is cyan/red/white.
    function automatic logic [3:0] palette(regs_t r, logic [1:0] v);
        logic [3:0] c;
        if (r.mode[M_BW]) begin
            c = (v == 2'd1) ? 4'd3 : (v == 2'd2) ? 4'd4 : 4'd7;
        end
        else if (r.color[5]) begin
            c = (v == 2'd1) ? 4'd3 : (v == 2'd2) ? 4'd5 : 4'd7;
        end
        else begin
            c = (v == 2'd1) ? 4'd2 : (v == 2'd2) ? 4'd4 : 4'd6;
        end
        c[3] = r.color[4];
        return c;
    endfunction

    function automatic logic [7:0] read_port(logic [3:0] a);
        unique case (a)
            4'h1, 4'h3, 4'h5: begin
                return crtc_read(regs.crtc);
            end
            4'hA: begin
                return {4'hF, regs.crtc.vsync, 1'b0, regs.lpen, !crtc_den(regs.crtc)};
            end
            default: begin
                return 8'hFF;
            end
        endcase
    endfunction

    // Clock change at a 16-dot boundary: 8 dots per character in 80-column text, else 16
    function automatic regs_t update_clock(regs_t r, logic [3:0] ticks);
        if (r.clock_pending && ticks == 4'd0) begin
            r.lchar = !r.mode[M_HIRES_TEXT];
            r.clock_pending = 1'b0;
        end
        return r;
    endfunction

    // Monitor frame accepted: the card's cursor blinks every 8 frames, text every 16
    function automatic regs_t frame_blink(regs_t r);
        r.blink_frames = r.blink_frames + 4'd1;
        if (r.blink_frames[2:0] == 3'd0) begin
            r.cursor_on = !r.cursor_on;
        end
        if (r.blink_frames == 4'd0) begin
            r.text_off = !r.text_off;
        end
        return r;
    endfunction

    function automatic logic [9:0] next_line(logic [9:0] l);
        return (l == 10'h3FF) ? l : l + 10'd1;
    endfunction

    function automatic logic [4:0] min5(logic [4:0] a, logic [4:0] b);
        return (a < b) ? a : b;
    endfunction

    // CRTC Functions

    function automatic logic crtc_den(crtc_t c);
        return c.hde && c.vde;
    endfunction

    // Cursor output: enabled, at the cursor address, between the start and end lines, and
    // in the visible phase of the CRTC's blink
    function automatic logic crtc_cursor(crtc_t c);
        return c.cur_en && c.vma == {c.r[R_CURSOR_H], c.r[R_CURSOR_L]} && c.cur_active
            && (!c.cur_blink || c.blink);
    endfunction

    // Data register read: only the cursor and light pen registers are readable
    function automatic logic [7:0] crtc_read(crtc_t c);
        if (c.sel inside {R_CURSOR_H, R_CURSOR_L, R_LPEN_H, R_LPEN_L}) begin
            return c.r[c.sel];
        end
        else begin
            return 8'hFF;
        end
    endfunction

    // Data register write, with the width of each register
    function automatic crtc_t crtc_write(crtc_t c, logic [7:0] d);
        unique case (c.sel)
            R_HTOTAL, R_HDISP, R_HSYNC_POS, R_SYNC_WIDTH, R_START_L, R_CURSOR_L: begin
                c.r[c.sel] = d;
            end
            R_VTOTAL, R_VDISP, R_VSYNC_POS: begin
                c.r[c.sel] = {1'b0, d[6:0]};
            end
            R_VTOTAL_ADJ, R_MAX_SCAN, R_CURSOR_END: begin
                c.r[c.sel] = {3'b000, d[4:0]};
            end
            R_INTERLACE: begin
                c.r[c.sel] = {6'd0, d[1:0]};
            end
            R_START_H, R_CURSOR_H: begin
                c.r[c.sel] = {2'b00, d[5:0]};
            end
            R_CURSOR_START: begin
                // Bits 6 to 5: 00 solid, 01 off, 10 blink every 8 frames, 11 every 16
                c.r[c.sel] = {1'b0, d[6:0]};
                c.cur_en = d[6:5] != 2'b01;
                c.cur_blink = d[6];
                c.cur_slow = d[6:5] == 2'b11;
            end
            default: begin
            end
        endcase
        return c;
    endfunction

    // One character time of the CRTC
    function automatic crtc_t crtc_tick(crtc_t c);
        logic end_of_line, end_of_row, at_vtotal;
        logic [4:0] cur_start;

        // Comparisons sample the counters before they advance
        end_of_line = c.c0 == c.r[R_HTOTAL];
        end_of_row = {3'd0, c.c9} == c.r[R_MAX_SCAN];
        at_vtotal = c.c4 == c.r[R_VTOTAL];
        cur_start = c.r[R_CURSOR_START][4:0];

        if (c.c0 == 8'd0) begin
            if (c.c9 == cur_start && !c.in_adjust) begin
                c.cur_active = 1'b1;
            end
            if (c.c4 == 8'd0 && c.c9 == 5'd0) begin
                c.vma = c.start_latch;
            end
            // The last-line status is set at C0 = 0 only
            if (at_vtotal) begin
                c.last_line = end_of_row && !c.prev_last_line && !c.hsync;
                c.c5 = '0;
            end
            else begin
                c.last_line = 1'b0;
            end
        end

        c.c0 = c.c0 + 8'd1;
        if (c.c0 == 8'd0) begin
            c.hde = 1'b1;
            if (c.c4 == 8'd0) begin
                c.vma = c.start_latch;
            end
        end
        c.vma = c.vma + 16'd1;

        // Hsync: C3L counts down from the width (0 gives 16 characters). C3H counts the
        // vsync lines at the end of each hsync; vsync lasts 16 lines.
        if (c.hsync) begin
            c.c3l = c.c3l - 4'd1;
            if (c.c3l == 4'd0) begin
                c.prev_last_line = at_vtotal && end_of_row;
                if (c.vsync) begin
                    c.c3h = c.c3h + 5'd1;
                    if (c.c3h == 5'd16) begin
                        c.last_vsync_line = 1'b1;
                        c.c3h = '0;
                        c.vsync = 1'b0;
                    end
                end
                c.hsync = 1'b0;
            end
        end

        // C0 = R1: right border; on the last line of a row, store the next row's address
        if (c.c0 == c.r[R_HDISP]) begin
            if (end_of_row) begin
                c.vma_row = c.vma;
            end
            c.hde = 1'b0;
        end

        // C0 = R2: hsync starts
        if (c.c0 == c.r[R_HSYNC_POS]) begin
            c.c3l = c.r[R_SYNC_WIDTH][3:0];
            c.hsync = 1'b1;
        end

        // C0 = R0: end of line
        if (end_of_line) begin
            if ({3'd0, c.c9} == c.r[R_CURSOR_END] && !c.in_adjust) begin
                c.cur_active = 1'b0;
            end
            if (c.last_vsync_line) begin
                c.last_vsync_line = 1'b0;
                c.vsync = 1'b0;
            end
            c.c0 = '0;
            c.hde = 1'b1;
            c.vma = c.vma_row;

            if (end_of_row) begin
                c.c9 = '0;
                c.c4 = c.c4 + 8'd1;
                if (c.c4 == c.r[R_VSYNC_POS]) begin
                    c.vsync = 1'b1;
                    if (c.cur_blink && (c.cur_slow ? c.frames == 4'd0 : c.frames[2:0] == 3'd0)) begin
                        c.blink = !c.blink;
                    end
                end
                if (c.last_line && !c.in_adjust) begin
                    if (c.r[R_VTOTAL_ADJ] != 8'd0) begin
                        c.in_adjust = 1'b1;
                        c.last_line = 1'b0;
                    end
                    else begin
                        c = crtc_start_frame(c);
                    end
                end
            end
            else begin
                c.c9 = c.c9 + 5'd1;
                if (c.c9 == cur_start && !c.in_adjust) begin
                    c.cur_active = 1'b1;
                end
            end

            // C4 = R6: bottom border
            if (c.c4 == c.r[R_VDISP]) begin
                c.vde = 1'b0;
            end

            // Vertical total adjust: C5 counts before the comparison
            if (c.in_adjust) begin
                c.c5 = c.c5 + 6'd1;
                if ({2'b00, c.c5} > c.r[R_VTOTAL_ADJ]) begin
                    c = crtc_start_frame(c);
                end
            end
        end
        return c;
    endfunction

    // Start of a CRTC frame: counters to 0, the start address registers take effect. C3H
    // keeps its value.
    function automatic crtc_t crtc_start_frame(crtc_t c);
        c.frames = c.frames + 4'd1;
        c.in_adjust = 1'b0;
        c.last_line = 1'b0;
        c.c5 = '0;
        c.c4 = '0;
        c.c9 = '0;
        c.start_latch = {c.r[R_START_H], c.r[R_START_L]};
        c.vma = c.start_latch;
        c.vma_row = c.start_latch;
        c.hde = 1'b1;
        c.vde = 1'b1;
        c.vsync = 1'b0;
        return c;
    endfunction

    // Memories

    initial begin
        $readmemh("cga_font.mem", font);
    end

    // Even bank: CPU port and fetch port
    always_ff @(posedge clk) begin
        if (ce) begin
            if (vram_wr && !vram_addr[0]) begin
                vram_even[vram_addr[13:1]] <= vram_wdata;
            end
            cpu_even_q <= vram_even[vram_addr[13:1]];
        end
    end

    always_ff @(posedge clk) begin
        if (ce) begin
            fetch_even_q <= vram_even[fetch_index];
        end
    end

    // Odd bank
    always_ff @(posedge clk) begin
        if (ce) begin
            if (vram_wr && vram_addr[0]) begin
                vram_odd[vram_addr[13:1]] <= vram_wdata;
            end
            cpu_odd_q <= vram_odd[vram_addr[13:1]];
        end
    end

    always_ff @(posedge clk) begin
        if (ce) begin
            fetch_odd_q <= vram_odd[fetch_index];
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

endmodule
