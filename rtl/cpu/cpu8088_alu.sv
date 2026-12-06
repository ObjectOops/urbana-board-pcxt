// Combinational ALU.

module cpu8088_alu import cpu8088_pkg::*; (
    input  logic [15:0] a, b,     // Selected by alu_sel: a = tmpa, tmpb, or tmpc, and b = tmpb
    input  alu_op_t     op,
    input  logic        word, carry_gate, g_incdec,
    input  flag_store_t fin,      // Current flag store
    output logic [15:0] r,
    output flag_store_t fout      // Updated flag store, unwritten flags = fin
);
    // Width Helpers
    logic [3:0]  t;    // Top bit index
    logic [15:0] m;    // Width mask
    logic [4:0]  c;    // Carry-out bit index
    logic [16:0] A, B; // Zero-extended operands, bit 16 of a sum is the word carry

    assign t = word ? 4'd15 : 4'd7;
    assign m = word ? 16'hFFFF : 16'h00FF;
    assign c = word ? 5'd16 : 5'd8;
    assign A = {1'b0, a};
    assign B = {1'b0, b};

    always_comb begin
        logic [16:0] s;  // Sum or difference
        logic [16:0] x;  // Flag term, a temporary because an expression cannot be indexed
        logic [15:0] y;  // Shift and rotate OF term
        logic [15:0] v;  // BCD result
        logic [7:0]  al; // DAA low byte
        logic        lo; // DAA low nibble above 9

        fout = fin;
        r = '0;
        s = '0;
        x = '0;
        y = '0;
        v = '0;
        al = '0;
        lo = 1'b0;

        unique case (op)
            // Add and Subtract
            ALU_ADD, ALU_ADC: begin
                s = A + B + 17'(op == ALU_ADC ? fin.cf : 1'b0);
                r = s[15:0];
                x = s ^ A ^ B;
                set_gated_cf(x[c]);
                fout.af = x[4];
                x = (s ^ A) & (s ^ B);
                fout.of_ = x[t];
                set_pzs(s[15:0]);
            end
            ALU_SUBT, ALU_SBB, ALU_CMP: begin
                s = A - B - 17'(op == ALU_SBB ? fin.cf : 1'b0);
                r = s[15:0];
                x = s ^ A ^ B;
                set_gated_cf(x[c]);
                fout.af = x[4];
                x = (A ^ B) & (s ^ A);
                fout.of_ = x[t];
                set_pzs(s[15:0]);
            end
            ALU_NEG: begin
                s = 17'd0 - A;
                r = s[15:0];
                x = s ^ A;
                set_gated_cf(x[c]);
                fout.af = x[4];
                x = A & s;
                fout.of_ = x[t];
                set_pzs(s[15:0]);
            end
            ALU_INC: begin // CF is not written
                s = A + 17'd1;
                r = s[15:0];
                x = (s ^ A) & (s ^ 17'd1);
                fout.of_ = x[t];
                x = s ^ A ^ 17'd1;
                fout.af = x[4];
                set_pzs(s[15:0]);
            end
            ALU_DEC: begin // CF is not written
                s = A - 17'd1;
                r = s[15:0];
                x = (A ^ 17'd1) & (s ^ A);
                fout.of_ = x[t];
                x = s ^ A ^ 17'd1;
                fout.af = x[4];
                set_pzs(s[15:0]);
            end
            ALU_INC2: begin // No flags
                r = a + 16'd2;
            end
            ALU_DEC2: begin // No flags
                r = a - 16'd2;
            end

            // Logic
            ALU_OR, ALU_AND, ALU_XOR: begin
                unique case (op)
                    ALU_OR: begin
                        r = a | b;
                    end
                    ALU_AND: begin
                        r = a & b;
                    end
                    default: begin
                        r = a ^ b;
                    end
                endcase
                fout.cf = 1'b0;
                fout.of_ = 1'b0;
                fout.af = 1'b0;
                set_pzs(r);
            end
            ALU_COM1: begin // NOT
                r = ~a;
                fout.cf = 1'b0;
                fout.of_ = 1'b0;
            end

            // Rotates
            ALU_ROL: begin
                r = {a[14:0], a[t]};
                fout.cf = a[t];
                y = r ^ a;
                fout.of_ = y[t];
            end
            ALU_ROR: begin
                r = ((a & m) >> 1) | (16'(a[0]) << t);
                fout.cf = a[0];
                y = r ^ a;
                fout.of_ = y[t];
            end
            ALU_LRCY: begin // RCL
                r = {a[14:0], fin.cf};
                fout.cf = a[t];
                y = r ^ a;
                fout.of_ = y[t];
            end
            ALU_RRCY: begin // RCR
                r = ((a & m) >> 1) | (16'(fin.cf) << t);
                fout.cf = a[0];
                y = r ^ a;
                fout.of_ = y[t];
            end

            // Shifts
            ALU_SHL: begin
                r = {a[14:0], 1'b0};
                fout.cf = a[t];
                y = r ^ a;
                fout.of_ = y[t];
                fout.af = a[3];
                set_pzs(r);
            end
            ALU_SHR: begin
                r = (a & m) >> 1;
                fout.cf = a[0];
                y = r ^ a;
                fout.of_ = y[t];
                fout.af = 1'b0;
                set_pzs(r);
            end
            ALU_SAR: begin
                r = ((a & m) >> 1) | (16'(a[t]) << t);
                fout.cf = a[0];
                y = r ^ a;
                fout.of_ = y[t];
                fout.af = 1'b0;
                set_pzs(r);
            end
            ALU_SETMO: begin
                r = 16'hFFFF;
                fout.cf = 1'b0;
                fout.of_ = 1'b0;
                fout.af = 1'b0;
                set_pzs(16'hFFFF);
            end
            ALU_PASS: begin
                r = a;
                fout.af = 1'b0;
                set_pzs(a);
            end

            // BCD Adjust
            ALU_DAA: begin
                al = a[7:0];
                lo = (al[3:0] > 4'd9);
                fout.cf = fin.cf | (al[7:4] > 4'd9) | ((al[7:4] == 4'd9) & lo & ~fin.af);
                fout.af = fin.af | lo;
                v = {8'h00, 8'(al + (fout.af ? 8'h06 : 8'h00) + (fout.cf ? 8'h60 : 8'h00))};
                fout.of_ = ~al[7] & v[7];
                set_pzs(v);
                r = v;
            end
            ALU_DAS: begin
                fout.cf = fin.cf | (a > (fin.af ? 16'h009F : 16'h0099));
                fout.af = fin.af | (a[3:0] > 4'd9);
                v = a - (fout.af ? 16'h0006 : 16'h0000) - (fout.cf ? 16'h0060 : 16'h0000);
                fout.of_ = a[7] & ~v[7];
                set_pzs(v);
                r = v;
            end
            ALU_AAA, ALU_AAS: begin
                fout.cf = fin.af | (a[3:0] > 4'd9);
                fout.af = fout.cf;
                if (op == ALU_AAA) begin
                    v = a + (fout.cf ? 16'h0006 : 16'h0000);
                    fout.of_ = ~a[7] & v[7];
                end
                else begin
                    v = a - (fout.cf ? 16'h0006 : 16'h0000);
                    fout.of_ = a[7] & ~v[7];
                end
                set_pzs(v);
                r = v & 16'h000F; // Low nibble only, the microcode adjusts AH
            end

            default: begin // Unused codes: result 0, flags unchanged
            end
        endcase
    end

    // Parity, zero at the operation width, zero over 16 bits, and sign
    function automatic void set_pzs(logic [15:0] val);
        fout.pf = ~^val[7:0]; // Even number of ones in the low byte
        fout.zf = ((val & m) == '0);
        fout.z16 = (val == '0);
        fout.sf = val[t];
    endfunction

    // The add and subtract group writes CF only while the carry gate is open.
    function automatic void set_gated_cf(logic cy);
        if (carry_gate && !g_incdec) begin
            fout.cf = cy;
        end
    endfunction

endmodule
