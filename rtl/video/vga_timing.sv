// 640x480 at 60 Hz video timing (800 x 525 clocks per frame, both syncs active low).
// All outputs are registers and describe the same pixel: x and y are its position,
// de is true when it lies in the visible area.
module vga_timing (
    input  logic       clk, // Pixel clock, 25.175 MHz nominal
    input  logic       rst,
    output logic [9:0] x,
    output logic [9:0] y,
    output logic       de,
    output logic       hsync_n,
    output logic       vsync_n
);
    localparam logic [9:0] H_VISIBLE = 10'd640;
    localparam logic [9:0] H_SYNC_START = 10'd656;
    localparam logic [9:0] H_SYNC_END = 10'd752;
    localparam logic [9:0] H_TOTAL = 10'd800;
    localparam logic [9:0] V_VISIBLE = 10'd480;
    localparam logic [9:0] V_SYNC_START = 10'd490;
    localparam logic [9:0] V_SYNC_END = 10'd492;
    localparam logic [9:0] V_TOTAL = 10'd525;

    // Registers
    typedef struct packed {
        logic [9:0] x;
        logic [9:0] y;
        logic       de;
        logic       hsync_n;
        logic       vsync_n;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.hsync_n = 1'b1;
        r.vsync_n = 1'b1;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        regs_n = regs;

        if (regs.x == H_TOTAL - 10'd1) begin
            regs_n.x = '0;
            regs_n.y = (regs.y == V_TOTAL - 10'd1) ? '0 : regs.y + 10'd1;
        end
        else begin
            regs_n.x = regs.x + 10'd1;
        end
        regs_n.de = regs_n.x < H_VISIBLE && regs_n.y < V_VISIBLE;
        regs_n.hsync_n = !(regs_n.x >= H_SYNC_START && regs_n.x < H_SYNC_END);
        regs_n.vsync_n = !(regs_n.y >= V_SYNC_START && regs_n.y < V_SYNC_END);

        x = regs.x;
        y = regs.y;
        de = regs.de;
        hsync_n = regs.hsync_n;
        vsync_n = regs.vsync_n;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else begin
            regs <= regs_n;
        end
    end

endmodule
