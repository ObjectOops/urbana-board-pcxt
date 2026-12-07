// Driver for one 4-digit seven-segment display of the Urbana Board (common anode,
// segments and digit selects active low). Shows four hex digits: digit i, on an_n[i],
// shows value[4i+3:4i] and decimal point dp[i]. One digit is lit at a time, each for
// 2^SCAN_BITS clocks.
module hex_driver #(
    parameter int SCAN_BITS = 15
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [15:0] value,
    input  logic [3:0]  dp,
    output logic [7:0]  seg_n, // Bit 0 = segment A, bit 7 = decimal point
    output logic [3:0]  an_n
);
    // Registers
    typedef struct packed {
        logic [SCAN_BITS+1:0] cnt;
        logic [7:0]           seg_n;
        logic [3:0]           an_n;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.seg_n = '1;
        r.an_n = '1;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        logic [1:0] digit;
        logic       point;
        regs_n = regs;

        regs_n.cnt = regs.cnt + 1'b1;
        digit = regs.cnt[SCAN_BITS+1:SCAN_BITS];
        point = dp_of(digit);
        regs_n.seg_n = ~{point, segments(nibble_of(digit))};
        regs_n.an_n = ~(4'b0001 << digit);

        seg_n = regs.seg_n;
        an_n = regs.an_n;
    end

    function automatic logic [3:0] nibble_of(logic [1:0] d);
        unique case (d)
            2'd0: begin
                return value[3:0];
            end
            2'd1: begin
                return value[7:4];
            end
            2'd2: begin
                return value[11:8];
            end
            default: begin
                return value[15:12];
            end
        endcase
    endfunction

    function automatic logic dp_of(logic [1:0] d);
        unique case (d)
            2'd0: begin
                return dp[0];
            end
            2'd1: begin
                return dp[1];
            end
            2'd2: begin
                return dp[2];
            end
            default: begin
                return dp[3];
            end
        endcase
    endfunction

    // Segments G to A of a hex digit, 1 = lit
    function automatic logic [6:0] segments(logic [3:0] n);
        unique case (n)
            4'h0: begin
                return 7'b0111111;
            end
            4'h1: begin
                return 7'b0000110;
            end
            4'h2: begin
                return 7'b1011011;
            end
            4'h3: begin
                return 7'b1001111;
            end
            4'h4: begin
                return 7'b1100110;
            end
            4'h5: begin
                return 7'b1101101;
            end
            4'h6: begin
                return 7'b1111101;
            end
            4'h7: begin
                return 7'b0000111;
            end
            4'h8: begin
                return 7'b1111111;
            end
            4'h9: begin
                return 7'b1101111;
            end
            4'hA: begin
                return 7'b1110111;
            end
            4'hB: begin
                return 7'b1111100;
            end
            4'hC: begin
                return 7'b0111001;
            end
            4'hD: begin
                return 7'b1011110;
            end
            4'hE: begin
                return 7'b1111001;
            end
            default: begin
                return 7'b1110001;
            end
        endcase
    endfunction

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else begin
            regs <= regs_n;
        end
    end

endmodule
