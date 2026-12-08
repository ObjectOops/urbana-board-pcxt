// Clock enable and resets of the PC clock domain (28.636 MHz). The CPU runs at one sixth
// of it (4.77 MHz): ce is true in one clock of six. The PC reset follows the power-on
// reset, the reset button, the MicroBlaze's reset request, and DDR3 calibration, each
// synchronized here, and lasts at least RST_CLOCKS clock enables. It ends on a clock enable,
// so the PC logic always has six clocks per step (the timing constraints rely on it).
module pcxt_clkrst #(
    parameter int RST_CLOCKS = 255
) (
    input  logic clk,
    input  logic locked,     // PC clock locked (asynchronous)
    input  logic btn,        // Reset button (asynchronous, active high)
    input  logic mb_rst,     // MicroBlaze reset request (asynchronous)
    input  logic mem_ready,  // Memory usable, e.g. DDR3 calibrated (asynchronous)
    output logic por,        // Power-on reset: the clocks are not locked yet
    output logic rst,        // PC reset
    output logic ce
);
    // Registers
    typedef struct packed {
        logic [1:0] locked_s;   // Synchronizers, [1] is safe to use
        logic [1:0] btn_s;
        logic [1:0] mb_s;
        logic [1:0] mem_s;
        logic [7:0] rst_cnt;    // Clock enables left in reset
        logic [2:0] ce_cnt;
        logic       ce;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.rst_cnt = 8'(RST_CLOCKS);
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    // No reset input: the registers start from their configuration values
    regs_t regs = REGS_RESET;
    regs_t regs_n;

    always_comb begin
        regs_n = regs;

        regs_n.locked_s = {regs.locked_s[0], locked};
        regs_n.btn_s = {regs.btn_s[0], btn};
        regs_n.mb_s = {regs.mb_s[0], mb_rst};
        regs_n.mem_s = {regs.mem_s[0], mem_ready};

        if (!regs.locked_s[1] || regs.btn_s[1] || regs.mb_s[1] || !regs.mem_s[1]) begin
            regs_n.rst_cnt = 8'(RST_CLOCKS);
        end
        else if (regs.rst_cnt != 8'd0 && regs.ce) begin
            regs_n.rst_cnt = regs.rst_cnt - 8'd1;
        end

        regs_n.ce_cnt = (regs.ce_cnt == 3'd5) ? 3'd0 : regs.ce_cnt + 3'd1;
        regs_n.ce = regs.ce_cnt == 3'd5;

        por = !regs.locked_s[1];
        rst = regs.rst_cnt != 8'd0;
        ce = regs.ce;
    end

    always_ff @(posedge clk) begin
        regs <= regs_n;
    end

endmodule
