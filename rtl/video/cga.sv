module cga #(
    parameter string FONT_FILE = "font8x8.hex"
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        mem_cs,
    input  logic        mem_wr,
    input  logic [13:0] mem_addr,
    input  logic [7:0]  mem_wdata,
    output logic [7:0]  mem_rdata,

    input  logic        io_cs,
    input  logic        io_wr,
    input  logic [3:0]  io_addr,
    input  logic [7:0]  io_wdata,
    output logic [7:0]  io_rdata,

    input  logic [9:0]  drawX,
    input  logic [9:0]  drawY,
    input  logic        hs_in,
    input  logic        vs_in,
    input  logic        vde_in,

    output logic [3:0]  red,
    output logic [3:0]  green,
    output logic [3:0]  blue,
    output logic        hs_out,
    output logic        vs_out,
    output logic        vde_out,
    output logic        vsync_irq_dbg
);

    (* ram_style = "block" *) logic [7:0] vram_even [0:8191];
    (* ram_style = "block" *) logic [7:0] vram_odd [0:8191];
    logic [7:0]  cpu_read_even, cpu_read_odd;
    logic        cpu_select;
    logic [12:0] vaddr;
    logic [7:0]  vdata_even, vdata_odd;

    initial begin
        for (int i = 0; i < 8192; i++) begin vram_even[i] = 8'h00; vram_odd[i] = 8'h00; end
    end

    always_ff @(posedge clk) begin
        if (mem_cs && mem_wr && !mem_addr[0]) vram_even[mem_addr[13:1]] <= mem_wdata;
        cpu_read_even <= vram_even[mem_addr[13:1]];
    end
    always_ff @(posedge clk) begin
        if (mem_cs && mem_wr && mem_addr[0]) vram_odd[mem_addr[13:1]] <= mem_wdata;
        cpu_read_odd <= vram_odd[mem_addr[13:1]];
    end
    always_ff @(posedge clk) cpu_select <= mem_addr[0];
    assign mem_rdata = cpu_select ? cpu_read_odd : cpu_read_even;

    always_ff @(posedge clk) vdata_even <= vram_even[vaddr];
    always_ff @(posedge clk) vdata_odd <= vram_odd[vaddr];

    (* rom_style = "block" *) logic [7:0] font [0:2047];
    initial $readmemh(FONT_FILE, font);
    logic [10:0] faddr;
    logic [7:0]  fdata;
    always_ff @(posedge clk) fdata <= font[faddr];

    logic [4:0] crtc_idx;
    logic [7:0] crtc [0:17];
    logic [5:0] mode;
    logic [5:0] csel;

    wire  [7:0] r_hdisp  = crtc[1];
    wire  [6:0] r_vdisp  = crtc[6][6:0];
    wire  [4:0] r_maxsl  = crtc[9][4:0];
    wire  [6:0] r_curst  = crtc[10][6:0];
    wire  [4:0] r_curend = crtc[11][4:0];
    wire [13:0] r_start  = {crtc[12][5:0], crtc[13]};
    wire [13:0] r_cursor = {crtc[14][5:0], crtc[15]};

    wire in_disp   = (drawX < 10'd640) && (drawY >= 10'd40) && (drawY < 10'd440);
    wire vretrace  = (drawY >= 10'd450) && (drawY < 10'd490);
    assign vsync_irq_dbg = vretrace;

    always_comb begin
        io_rdata = 8'hFF;
        case (io_addr)
            4'h5, 4'h1, 4'h3, 4'h7: io_rdata = (crtc_idx >= 5'd12 && crtc_idx <= 5'd17) ? crtc[crtc_idx] : 8'h00;
            4'hA: io_rdata = {4'b1111, vretrace, 2'b00, !in_disp};
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            crtc_idx <= 5'd0;
            mode <= 6'b001001;
            csel <= 6'h00;

            crtc[0] <= 8'h71; crtc[1] <= 8'd80; crtc[2] <= 8'h5A; crtc[3] <= 8'h0A;
            crtc[4] <= 8'h1F; crtc[5] <= 8'h06; crtc[6] <= 8'd25; crtc[7] <= 8'h1C;
            crtc[8] <= 8'h02; crtc[9] <= 8'h07; crtc[10] <= 8'h06; crtc[11] <= 8'h07;
            crtc[12] <= 8'h00; crtc[13] <= 8'h00; crtc[14] <= 8'h00; crtc[15] <= 8'h00;
            crtc[16] <= 8'h00; crtc[17] <= 8'h00;
        end else if (io_cs && io_wr) begin
            case (io_addr)
                4'h4, 4'h0, 4'h2, 4'h6: crtc_idx <= io_wdata[4:0];
                4'h5, 4'h1, 4'h3, 4'h7: if (crtc_idx <= 5'd15) crtc[crtc_idx] <= io_wdata;
                4'h8: mode <= io_wdata[5:0];
                4'h9: csel <= io_wdata[5:0];
                default: ;
            endcase
        end
    end

    logic [13:0] row_addr;
    logic [4:0]  sl;
    logic [6:0]  row;
    logic [5:0]  frame;
    wire  [9:0]  next_y = (drawY == 10'd524) ? 10'd0 : drawY + 10'd1;

    always_ff @(posedge clk) begin
        if (rst) begin
            row_addr <= 14'h0; sl <= 5'd0; row <= 7'd0; frame <= 6'd0;
        end else if (drawX == 10'd799) begin
            if (next_y == 10'd40) begin
                row_addr <= r_start;
                sl <= 5'd0;
                row <= 7'd0;
            end else if (next_y > 10'd40 && next_y < 10'd440 && !next_y[0]) begin
                if (sl == r_maxsl) begin
                    sl <= 5'd0;
                    row <= row + 7'd1;
                    row_addr <= row_addr + {6'h0, r_hdisp};
                end else
                    sl <= sl + 5'd1;
            end
            if (next_y == 10'd0) frame <= frame + 6'd1;
        end
    end

    wire text80 = mode[0] && !mode[1];
    wire gfx    = mode[1];
    wire hires  = mode[4];
    wire [7:0]  col  = text80 ? {1'b0, drawX[9:3]} : {2'b0, drawX[9:4]};
    wire [13:0] ma   = row_addr + {6'h0, col};
    wire active0 = in_disp && (col < r_hdisp) && (row < r_vdisp) && mode[3];

    always_comb begin
        if (gfx) vaddr = {sl[0], ma[11:0]};
        else     vaddr = ma[12:0];
    end

    logic        s1_act, s2_act, s1_vde, s2_vde, s3_vde;
    logic        s1_hs, s2_hs, s3_hs, s1_vs, s2_vs, s3_vs;
    logic [3:0]  s1_x, s2_x;
    logic        s1_cur, s2_cur;
    logic [7:0]  s2_attr;
    logic [7:0]  s2_g;
    logic        s1_inborder, s2_inborder;

    wire cursor_on = (r_curst[6:5] != 2'b01) && (r_curst[6:5] == 2'b00 ? frame[3] : frame[2]);
    wire cur0 = (ma == r_cursor) && (sl >= r_curst[4:0]) && (sl <= r_curend) && cursor_on;

    always_ff @(posedge clk) begin
        s1_act <= active0;
        s1_vde <= vde_in; s1_hs <= hs_in; s1_vs <= vs_in;
        s1_x   <= 
 