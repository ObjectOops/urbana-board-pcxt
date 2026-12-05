module cpu8088_eu import cpu8088_pkg::*; (
    biu_cmd_t c,
    // ---???
    input  logic       clk,
    input  logic       ce,        // ce_cpu: one CPU cycle per pulse
    input  logic       rst,       // synchronous, active high
    output cpu_bus_t   bus,       // per-cycle bus state, chapter 8
    input  logic [7:0] bus_rdata, // read data, used in the T3/Tw cycle that completes
    input  logic       bus_ready, // READY: 1 = no wait state, sampled in T3/Tw
    output logic [1:0] qs,        // queue status (last cycle's queue operation)
    output logic       lock_n,
    input  logic       intr,      // level, from the 8259
    input  logic       nmi,       // rising edge
    input  logic       test_n,    // -TEST pin; tie 0 (no 8087)
    input  biu_early_t e
`ifdef CPU_TESTPORT
  , cpu_testport_if.cpu tp         // simulation only: state load and readback (chapter 9)
`endif
    // ---e
);
    // ALU Instantiation
    cpu8088_alu alu (
        .a(alu_a),
        .b(alu_b),
        .op(regs.alu_op),
        .word(regs.word),
        .lin(regs.flag_latch),
        .carry_gate(regs.carry_gate),
        .g_incdec(regs.grp.g_incdec),
        
        .r(alu_r),
        .lout(alu_lout)
    );

    typedef struct {
        // Sequencer and Decode Registers
        logic [1:0] ld_state;
        eu_state_t eu_state;
        mp_t mp;
        logic [7:0] ir; // opcode
        logic [7:0] modrm; // ModR/M byte
        grp_t grp;      // group signals of ir
        logic word;     // 16-bit operation
        logic use_mem;  // ModR/M names memory (mod != 11), operand is in OPR
        logic m_is_m;   // M = RM side (else the sides swap)
        logic [1:0] alu_sel;
        alu_op_t alu_op;
        
        // Programmer-visible Registers
        logic [15:0] reg16 [8];
        logic [15:0] sreg [4];
        // Redundant bits omitted for flags.
        flags_t flags; // Read with `flags16`
        
        // Microcode-visible and Internal Registers
        logic [15:0] tmp [3];
        logic [15:0] ind;
        logic [15:0] opr;
        flag_latch_t flag_latch;
        logic carry_gate;
    } regs_t;
    
    // Registers
    regs_t regs;
    
    // Combinational
    // NOTE: NEED TO PROVIDE DEFAULTS FOR THESE LATER
    regs_t regs_n;
    logic [4:0] dst, src;
    logic [15:0] v;
    biu_cmd_t biu_cmd;
    logic [2:0] qlen_n; // Local copy of `qlen` from BIU.
    
    logic [15:0] alu_a, alu_b, alu_r;
    logic flag_latch_t alu_lout;
    
    // ---s
    // THIS NEEDS TO BE AN EXPLICIT BRAM!
    logic [20:0] rom [0:511];
    initial $readmemh("ucode_8088.hex", rom);
    always_ff @(posedge clk) if (ce) uc <= rom[{pla_rom[mp_n[12:2]], mp_n[1:0]}];
    
    // ___
    
    logic f;  logic [2:0] typ;    
    assign dst = {uc[16], uc[17], uc[18], uc[19], uc[20]};
    assign src = {uc[15], uc[14], uc[12], uc[11], uc[13]};
    assign f   = uc[10];
    assign typ = uc[9] ? uc[9:7] : {2'b00, uc[8]};
    
    assign alu_a = (regs.alu_sel == 2'd3) ? '0 : regs.tmp[regs.alu_sel]; // sel 11 is unused
    assign alu_b = regs.tmp[1];
    // ---e
    
    assign c = biu_cmd;

    always_comb begin
        
        // Defaults
        regs_n = regs;
        qlen_n = e.qlen;
        
        if (regs.ld_state[1]) begin // `ld_state == 2 || ld_state == 3`
            execute();
        end
        else begin
            load();
        end
    end
    
    function void execute_uop();
        regs_n.mp.cr += 1;
        v = read(src);
    endfunction
    
    function logic [15:0] read(input logic [4:0] src);
        unique case (src) inside
            [SRC_RA:SRC_RD]:     return regs_n.sreg[src[1:0]];
            SRC_PC:              return pc; // BIU prefetch pointer
            SRC_IND:             return regs_n.ind;
            SRC_OPR:             return regs_n.opr;
            SRC_Q: begin
                biu_cmd.pop = 1'b1;
                biu_cmd.pop_qs = QS_SUBS;
                --qlen_n;
                return {8'h00, q_front};
            end
            [SRC_A:SRC_L]:       return {8'h00, regs_n.reg16[src[1:0]][7:0]};
            [SRC_TMPA:SRC_TMPC]: return regs_n.tmp[src[1:0]];
            SRC_F:               return flags16(regs_n.flags);
            // AH / CH (microcode doesn't need DH / BH)
            [SRC_X:SRC_B]:       return {8'h00, regs_n.reg16[src[0]][15:8]};
            SRC_M:               return m_read();
            SRC_R:               return r_read();
            SRC_SIGMA: begin
                regs_n.flag_latch = alu_lout; // every SIGMA read updates the latches
                if (f) begin                  // flag commit (S6.4)
                    regs_n.flags.of_ = alu_lout.of_l;
                    regs_n.flags.sf  = alu_lout.sf_l;
                    regs_n.flags.zf  = alu_lout.zf_l;
                    regs_n.flags.af  = alu_lout.af_l;
                    regs_n.flags.pf  = alu_lout.pf_l;
                    regs_n.flags.cf  = alu_lout.cf_l; // DF, IF, TF unchanged
                end
                return alu_r;
            end
            SRC_ONES: return 16'hFFFF;
            SRC_CR: begin
                regs_n.word = 1'b1;
                return {12'h000, regs_n.mp.cr};
            end // cr after E1
            SRC_ZERO: return '0;
            [SRC_XA:SRC_IK]:     return regs_n.reg16[src[2:0]];
            default:;
        endcase
    endfunction
    
    function void execute();
        unique case (regs.eu_state)
            RUN: begin
                if (src == SRC_Q && e.qlen == 0) begin
                    // Queue stall, do nothing.
                    regs_n.eu_state = RUN;
                end
                else begin
                    execute_uop();
                end
            end
            RUN: begin // WIP
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            RUN: begin
                
            end
            default: 
        endcase
    endfunction

    function void load();
        
    endfunction
    
    function automatic logic [15:0] reg8_read(logic [2:0] n); // AL..BH, zero-extended
        // n < 4
        return {8'h00, n[2] ? regs_n.reg16[n[1:0]][15:8] : regs_n.reg16[n[1:0]][7:0]};
    endfunction

    function automatic logic [15:0] rm_side_read();
        if (regs_n.use_mem) begin
            return regs_n.opr; // memory operand
        end
        if (regs_n.word) begin
            return regs_n.reg16[regs_n.modrm[2:0]];
        end
        return reg8_read(regs_n.modrm[2:0]);
    endfunction

    function automatic logic [15:0] reg_side_read();
        logic [15:0] w;
        if (regs_n.grp.g_r_sreg) begin
            return regs_n.sreg[regs_n.modrm[4:3]];
        end
        if (regs_n.word) begin
            return regs_n.reg16[regs_n.modrm[5:3]];
        end
        w = regs_n.reg16[regs_n.modrm[4:3]]; // byte-swap read
        return regs_n.modrm[5] ? {w[7:0], w[15:8]} : w;
    endfunction

    function automatic logic [15:0] m_read();
        if (regs_n.grp.g_m_acc) begin
            return regs_n.word ? regs_n.reg16[0] : {8'h00, regs_n.reg16[0][7:0]};
        end
        if (!regs_n.grp.g_modrm) begin
            return regs_n.reg16[regs_n.ir[2:0]];
        end
        return regs_n.m_is_m ? rm_side_read() : reg_side_read();
    endfunction

    function automatic logic [15:0] r_read();
        if (!regs_n.grp.g_modrm) begin
            return regs_n.sreg[regs_n.ir[4:3]];
        end
        return regs_n.m_is_m ? reg_side_read() : rm_side_read();
    endfunction
    
    always_ff @(posedge clk) begin
        regs <= regs_n;
       
    //    // ---s
    //    if (rst) s <= RESET_VALUE; else if (ce) s <= s_n; 
    //    // ---e
    end

endmodule
