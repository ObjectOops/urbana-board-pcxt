// Scan converter from the CGA raster (15.7 kHz, 262 lines) to 640x480 at 60 Hz.
//
// Capture: the CGA delivers one character (8 or 16 dots) at a time with its beam
// position. A window of 640 dots by 240 lines, starting at beam column win_col (units of
// 8 dots) and beam line win_line, goes into a frame buffer of 4-bit RGBI dots. The
// buffer holds words of 8 dots in two banks by column parity, so a 16-dot character
// writes one word in each bank.
//
// Output: each captured line is shown twice. The two sides run on separate clocks and
// are not synchronized, so a frame may show parts of two CGA frames.
module cga_scan import video_pkg::*; (
    // CGA side
    input  logic             clk,
    input  logic             ce,
    input  logic             pix_valid,
    input  logic [6:0]       pix_col,
    input  logic [9:0]       pix_line,
    input  logic             pix_wide,
    input  logic [15:0][3:0] pix,
    input  logic [6:0]       win_col,
    input  logic [9:0]       win_line,

    // Video side
    input  logic             vclk,
    input  logic             vrst,
    output logic [23:0]      rgb,
    output logic             hsync_n,
    output logic             vsync_n,
    output logic             de
);
    localparam int WORDS = 9600; // 240 lines of 40 words per bank

    // Frame buffer banks: bank b holds the 8-dot words of columns 2k + b
    logic [31:0] fb0 [WORDS];
    logic [31:0] fb1 [WORDS];

    // Capture writes
    logic        we0, we1;
    logic [13:0] waddr0, waddr1;
    logic [31:0] wdata0, wdata1;

    // Output timing and reads
    logic [9:0]  vx, vy;
    logic        vde, vhs_n, vvs_n;
    logic [13:0] raddr;
    logic [31:0] q0, q1;

    // Video-side pipeline: stage 1 waits for the frame buffer read, stage 2 holds the
    // output pixel
    typedef struct packed {
        logic [2:0]  dot1;
        logic        bank1;
        logic        de1, hs1_n, vs1_n;
        logic [23:0] rgb2;
        logic        de2, hs2_n, vs2_n;
    } vregs_t;

    function automatic vregs_t vregs_reset();
        vregs_t r;
        r = '0;
        r.hs1_n = 1'b1;
        r.vs1_n = 1'b1;
        r.hs2_n = 1'b1;
        r.vs2_n = 1'b1;
        return r;
    endfunction

    localparam vregs_t VREGS_RESET = vregs_reset();

    vregs_t vregs, vregs_n;

    vga_timing u_timing (
        .clk(vclk),
        .rst(vrst),
        .x(vx),
        .y(vy),
        .de(vde),
        .hsync_n(vhs_n),
        .vsync_n(vvs_n)
    );

    // Capture: word 0 (dots 0 to 7) at window column c, word 1 (dots 8 to 15, 16-dot
    // characters only) at c + 1. Column c may be -1 for a character straddling the left edge.
    always_comb begin
        logic signed [7:0] c0, c1;
        logic [9:0]        line;
        logic              line_ok, ok0, ok1;
        logic [13:0]       base;

        c0 = signed'({1'b0, pix_col}) - signed'({1'b0, win_col});
        c1 = c0 + 8'sd1;
        line = pix_line - win_line;
        line_ok = pix_line >= win_line && line < 10'd240;
        ok0 = pix_valid && line_ok && c0 >= 8'sd0 && c0 < 8'sd80;
        ok1 = pix_valid && line_ok && pix_wide && c1 >= 8'sd0 && c1 < 8'sd80;
        base = line_base(line);

        we0 = 1'b0;
        we1 = 1'b0;
        waddr0 = '0;
        waddr1 = '0;
        wdata0 = pix[7:0];
        wdata1 = pix[7:0];
        if (ok0) begin
            if (c0[0]) begin
                we1 = 1'b1;
                waddr1 = base + 14'(c0[6:1]);
            end
            else begin
                we0 = 1'b1;
                waddr0 = base + 14'(c0[6:1]);
            end
        end
        if (ok1) begin
            if (c1[0]) begin
                we1 = 1'b1;
                waddr1 = base + 14'(c1[6:1]);
                wdata1 = pix[15:8];
            end
            else begin
                we0 = 1'b1;
                waddr0 = base + 14'(c1[6:1]);
                wdata0 = pix[15:8];
            end
        end
    end

    // Output: line y / 2, column x / 8 of the window, read two clocks ahead of the pixel
    always_comb begin
        vregs_n = vregs;

        raddr = line_base(vy[9:1]) + 14'(vx[9:4]);
        vregs_n.dot1 = vx[2:0];
        vregs_n.bank1 = vx[3];
        vregs_n.de1 = vde;
        vregs_n.hs1_n = vhs_n;
        vregs_n.vs1_n = vvs_n;

        vregs_n.rgb2 = vregs.de1 ? rgbi_to_rgb(dot_of(vregs.bank1 ? q1 : q0, vregs.dot1)) : 24'h000000;
        vregs_n.de2 = vregs.de1;
        vregs_n.hs2_n = vregs.hs1_n;
        vregs_n.vs2_n = vregs.vs1_n;

        rgb = vregs.rgb2;
        de = vregs.de2;
        hsync_n = vregs.hs2_n;
        vsync_n = vregs.vs2_n;
    end

    // First word of window line l in a bank: 40 words per line
    function automatic logic [13:0] line_base(logic [9:0] l);
        return 14'({l, 5'd0}) + 14'({l, 3'd0});
    endfunction

    function automatic logic [3:0] dot_of(logic [31:0] w, logic [2:0] i);
        unique case (i)
            3'd0: begin
                return w[3:0];
            end
            3'd1: begin
                return w[7:4];
            end
            3'd2: begin
                return w[11:8];
            end
            3'd3: begin
                return w[15:12];
            end
            3'd4: begin
                return w[19:16];
            end
            3'd5: begin
                return w[23:20];
            end
            3'd6: begin
                return w[27:24];
            end
            default: begin
                return w[31:28];
            end
        endcase
    endfunction

    // Frame buffer: written on the CGA clock, read on the video clock

    always_ff @(posedge clk) begin
        if (ce && we0) begin
            fb0[waddr0] <= wdata0;
        end
    end

    always_ff @(posedge clk) begin
        if (ce && we1) begin
            fb1[waddr1] <= wdata1;
        end
    end

    always_ff @(posedge vclk) begin
        q0 <= fb0[raddr];
        q1 <= fb1[raddr];
    end

    always_ff @(posedge vclk) begin
        if (vrst) begin
            vregs <= VREGS_RESET;
        end
        else begin
            vregs <= vregs_n;
        end
    end

endmodule
