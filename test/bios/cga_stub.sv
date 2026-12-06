// Simulation only: a CGA stand-in for the BIOS testbench. It holds the 16 KB video
// RAM (mirrored over B8000h to BFFFFh), the 6845 CRTC registers, the mode and color
// registers, and a status register whose display-enable and vertical-retrace bits follow
// fixed 80-column text timing. It draws nothing: the driver reads the video RAM and the
// registers and prints the text screen.
module cga_stub import periph_pkg::*; (
    input  logic        clk,
    input  logic        ce,
    input  logic        rst,
    input  logic [13:0] vram_addr,
    input  logic        vram_wr,
    input  logic [7:0]  vram_wdata,
    output logic [7:0]  vram_rdata,
    input  io_req_t     io,
    output logic [7:0]  io_rdata
);
    // Timing in CPU cycles: 912 dots per line at three dots per CPU cycle, 640 of them
    // displayed. 262 lines per frame, 200 displayed, vertical retrace on lines 224 to 239.
    localparam int H_TOTAL = 304;
    localparam int H_DISP = 213;
    localparam int V_TOTAL = 262;
    localparam int V_DISP = 200;
    localparam int VR_START = 224;
    localparam int VR_END = 240;

    // Registers
    typedef struct packed {
        logic [4:0]       crtc_idx;
        logic [17:0][7:0] crtc;
        logic [7:0]       mode;
        logic [7:0]       color;
        logic [8:0]       hpos;
        logic [8:0]       line;
        logic [31:0]      vram_writes; // Count of video RAM writes, tells the driver to redraw
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t      regs, regs_n;
    logic [7:0] vram [16384];

    always_comb begin
        logic disp, vretrace;
        regs_n = regs;

        disp = regs.hpos < 9'(H_DISP) && regs.line < 9'(V_DISP);
        vretrace = regs.line >= 9'(VR_START) && regs.line < 9'(VR_END);
        if (regs.hpos == 9'(H_TOTAL - 1)) begin
            regs_n.hpos = '0;
            regs_n.line = (regs.line == 9'(V_TOTAL - 1)) ? '0 : regs.line + 9'd1;
        end
        else begin
            regs_n.hpos = regs.hpos + 9'd1;
        end

        // Ports 3D0h to 3D7h alias the CRTC index (even) and data (odd) registers. Of the
        // 6845 registers only R14 to R17 (cursor and light pen) can be read, the others
        // read 0. Light pen status: no trigger, switch open.
        io_rdata = 8'hFF;
        if (!io.addr[3] && io.addr[0]) begin
            io_rdata = (regs.crtc_idx inside {[5'd14:5'd17]}) ? regs.crtc[regs.crtc_idx] : 8'h00;
        end
        else if (io.addr == 4'hA) begin
            io_rdata = {4'hF, vretrace, 2'b00, !disp};
        end
        if (io.wr) begin
            unique casez (io.addr)
                4'b0??0: begin
                    regs_n.crtc_idx = io.wdata[4:0];
                end
                4'b0??1: begin
                    if (regs.crtc_idx < 5'd18) begin
                        regs_n.crtc[regs.crtc_idx] = io.wdata;
                    end
                end
                4'h8: begin
                    regs_n.mode = io.wdata;
                end
                4'h9: begin
                    regs_n.color = io.wdata;
                end
                default: begin
                end
            endcase
        end

        if (vram_wr) begin
            regs_n.vram_writes = regs.vram_writes + 32'd1;
        end
        vram_rdata = vram[vram_addr];
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

    // Video RAM keeps its contents through reset. Cleared at time 0 so that the driver
    // never reads X. A plain always block, because the initial block also writes it.
    initial begin
        for (int i = 0; i < 16384; i++) begin
            vram[i] = '0;
        end
    end

    always @(posedge clk) begin
        if (ce && vram_wr) begin
            vram[vram_addr] <= vram_wdata;
        end
    end

endmodule
