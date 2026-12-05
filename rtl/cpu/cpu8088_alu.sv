// Combinational ALU, chapter 6. Runs when a uop reads SIGMA.
module cpu8088_alu import cpu8088_pkg::*; (
    input  logic [15:0] a, b,        // A (tmpa/tmpb/tmpc by alu_sel), B (always tmpb)
    input  alu_op_t     op,
    input  logic        word, carry_gate, g_incdec,
    input  flag_latch_t lin,         // current cf_l pf_l af_l zf_l sf_l of_l z16
    output logic [15:0] r,
    output flag_latch_t lout         // updated latches (unwritten ones = lin)
);
    logic [3:0] t; // top bit index
    logic [15:0] m; // width mask
    logic [4:0] c; // carry-out bit index
    logic [16:0] A, B; // zero-extended operands, so bit 16 of a sum is the word carry

    assign t = word ? 4'd15 : 4'd7;
    assign m = word ? 16'hFFFF : 16'h00FF;
    assign c = word ? 5'd16 : 5'd8;
    assign A = {1'b0, a};
    assign B = {1'b0, b};

    always_comb begin
        logic [16:0] s; // sum / difference (17 bits: bit 16 = word carry or borrow)
        logic [16:0] x; // flag term (SystemVerilog cannot index an expression directly)
        logic [15:0] y; // shift/rotate OF term: r ^ a
        logic [15:0] v; // BCD result
        logic [7:0] al; // DAA: low byte of A
        logic lo; // DAA: low nibble > 9

        // Defaults
        lout = lin;
        r = '0;
        
        unique case (op)
            // Add / subtract group
            ALU_ADD, ALU_ADC: begin
                s = A + B + 17'(op == ALU_ADC ? lin.cf_l : 1'b0);
                r = s[15:0];
                x = s ^ A ^ B;
                GCF(x[c]);
                lout.af_l = x[4];
                x = (s ^ A) & (s ^ B);
                lout.of_l = x[t];
                PZS(s[15:0]);
            end
            ALU_SUBT, ALU_SBB, ALU_CMP: begin
                s = A - B - 17'(op == ALU_SBB ? lin.cf_l : 1'b0);
                r = s[15:0];
                x = s ^ A ^ B;
                GCF(x[c]);
                lout.af_l = x[4];
                x = (A ^ B) & (s ^ A);
                lout.of_l = x[t];
                PZS(s[15:0]);
            end
            ALU_NEG: begin
                s = 17'd0 - A;
                r = s[15:0];
                x = s ^ A;
                GCF(x[c]);
                lout.af_l = x[4];
                x = A & s;
                lout.of_l = x[t];
                PZS(s[15:0]);
            end

            // Logic
            ALU_OR, ALU_AND, ALU_XOR: begin
                unique case (op)
                    ALU_OR: r = a | b;
                    ALU_AND: r = a & b;
                    ALU_XOR: r = a ^ b;
                    default:;
                endcase
                lout.cf_l = 1'b0;
                lout.of_l = 1'b0;
                lout.af_l = 1'b0;
                PZS(r);
            end

            // Rotates
            ALU_ROL: begin
                r = {a[14:0], a[t]};
                lout.cf_l = a[t];
                y = r ^ a;
                lout.of_l = y[t];
            end
            ALU_ROR: begin
                r = ((a & m) >> 1) | (16'(a[0]) << t);
                lout.cf_l = a[0];
                y = r ^ a;
                lout.of_l = y[t];
            end
            ALU_LRCY: begin // RCL
                r = {a[14:0], lin.cf_l};
                lout.cf_l = a[t];
                y = r ^ a;
                lout.of_l = y[t];
            end
            ALU_RRCY: begin // RCR
                r = ((a & m) >> 1) | (16'(lin.cf_l) << t);
                lout.cf_l = a[0];
                y = r ^ a;
                lout.of_l = y[t];
            end

            // Shifts
            ALU_SHL: begin
                r = {a[14:0], 1'b0};
                lout.cf_l = a[t];
                y = r ^ a;
                lout.of_l = y[t];
                lout.af_l = a[3];
                PZS(r);
            end
            ALU_SHR: begin
                r = (a & m) >> 1;
                lout.cf_l = a[0];
                y = r ^ a;
                lout.of_l = y[t];
                lout.af_l = 1'b0;
                PZS(r);
            end
            ALU_SAR: begin
                r = ((a & m) >> 1) | (16'(a[t]) << t);
                lout.cf_l = a[0];
                y = r ^ a;
                lout.of_l = y[t];
                lout.af_l = 1'b0;
                PZS(r);
            end

            // Misc
            ALU_SETMO: begin
                r = 16'hFFFF;
                lout.cf_l = 1'b0;
                lout.of_l = 1'b0;
                lout.af_l = 1'b0;
                PZS(16'hFFFF);
            end
            ALU_PASS: begin
                r = a;
                lout.af_l = 1'b0;
                PZS(a);
            end
            ALU_INC: begin // `cf_l` not written
                s = A + 17'd1;
                r = s[15:0];
                x = (s ^ A) & (s ^ 17'd1);
                lout.of_l = x[t];
                x = s ^ A ^ 17'd1;
                lout.af_l = x[4];
                PZS(s[15:0]);
            end
            ALU_DEC: begin // `cf_l` not written
                s = A - 17'd1;
                r = s[15:0];
                x = (A ^ 17'd1) & (s ^ A);
                lout.of_l = x[t];
                x = s ^ A ^ 17'd1;
                lout.af_l = x[4];
                PZS(s[15:0]);
            end
            ALU_COM1: begin // NOT
                r = ~a;
                lout.cf_l = 1'b0;
                lout.of_l = 1'b0;
            end
            ALU_INC2: r = a + 16'd2;
            ALU_DEC2: r = a - 16'd2;

            // BCD Adjust
            ALU_DAA: begin
                al = a[7:0];
                lo = (al[3:0] > 4'd9);
                lout.cf_l = lin.cf_l | (al[7:4] > 4'd9) | ((al[7:4] == 4'd9) & lo & ~lin.af_l);
                lout.af_l = lin.af_l | lo;
                v = {8'h00, 8'(al + (lout.af_l ? 8'h06 : 8'h00) + (lout.cf_l ? 8'h60 : 8'h00))};
                lout.of_l = ~al[7] & v[7];
                PZS(v);
                r = v;
            end
            ALU_DAS: begin
                lout.cf_l = lin.cf_l | (a > (lin.af_l ? 16'h009F : 16'h0099));
                lout.af_l = lin.af_l | (a[3:0] > 4'd9);
                v = a - (lout.af_l ? 16'h0006 : 16'h0000) - (lout.cf_l ? 16'h0060 : 16'h0000);
                lout.of_l = a[7] & ~v[7];
                PZS(v);
                r = v;
            end
            ALU_AAA, ALU_AAS: begin
                lout.cf_l = lin.af_l | (a[3:0] > 4'd9);
                lout.af_l = lout.cf_l;
                if (op == ALU_AAA) begin
                    v = a + (lout.cf_l ? 16'h0006 : 16'h0000);
                    lout.of_l = ~a[7] & v[7];
                end else begin
                    v = a - (lout.cf_l ? 16'h0006 : 16'h0000);
                    lout.of_l = a[7] & ~v[7];
                end
                PZS(v);
                r = v & 16'h000F; // Low nibble only. Microcode adjusts AH.
            end
            
            default:;
        endcase
    end

    // Parity, zero (at width), zero (all 16 bits), sign.
    function automatic void PZS(logic [15:0] v);
        lout.pf_l = ~^v[7:0]; // 1 if v[7:0] has an even number of 1s
        lout.zf_l = ((v & m) == '0);
        lout.z16 = (v == '0);
        lout.sf_l = v[t];
    endfunction

    // Gated carry in add / subtract group only.
    function automatic void GCF(logic x);
        if (carry_gate && !g_incdec) begin
            lout.cf_l = x;
        end
    endfunction
endmodule
