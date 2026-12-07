// PC speaker output to the Urbana Board's audio jack. While the speaker level is high,
// the output is a pulse train with duty cycle volume/16 at clk/16; the board's
// band-pass filter turns it into a square wave of that amplitude. Volume 0 is mute.
module speaker_pwm (
    input  logic       clk,
    input  logic       rst,
    input  logic       speaker,
    input  logic [3:0] volume,
    output logic       out
);
    // Registers
    typedef struct packed {
        logic [3:0] cnt;
        logic       out;
    } regs_t;

    localparam regs_t REGS_RESET = '0;

    regs_t regs, regs_n;

    always_comb begin
        regs_n = regs;
        regs_n.cnt = regs.cnt + 4'd1;
        regs_n.out = speaker && regs.cnt < volume;
        out = regs.out;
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
