package cpu8088_pkg
    typedef enum logic [2:0] { TI, T1, T2, T3, T4, TW } tstate_t;
    
    typedef enum logic [2:0] { // S2..S0 encoding
        INTA = 3'b000, IOR  = 3'b001, IOW  = 3'b010, HALT = 3'b011,
        CODE = 3'b100, MEMR = 3'b101, MEMW = 3'b110, PASV = 3'b111
    } bus_type_t;
    
    typedef enum logic [2:0] { ES, CS, SS, DS, ZERO } bus_seg_t;
    
    // For `ld_state`: 0 = no instruction, 1 = first byte taken, waiting for SC, 
    // 2 = microcode running, 3 = microcode running and the next instruction's first byte taken
    
    typedef enum logic [3:0] {
        RUN, BUBBLE, SUSP_WAIT, CORR_WAIT, IO_DLY2, IO_DLY1, IO_START, IO_1ST, 
        IO_2ND, HLT_START, HLT_3, HLT_2, HLT_1, HALTED
    } eu_state_t;
        
    typedef enum logic [1:0] {
        QS_NONE = 2'b00, QS_FIRST = 2'b01, QS_FLUSH = 2'b10, QS_SUBS = 2'b11
    } qs_t;

    typedef struct packed {
        tstate_t     tstate; // T-state of this cycle
        bus_type_t   ctype;  // type of the cycle in progress: T1..T3/Tw: bus_type; T4: last_type; Ti: PASV
        logic        ale;    // tstate == T1
        logic [19:0] addr;   // bus_addr, valid T1 .. transfer cycle (not T4, see below)
        logic [1:0]  s43;    // S4:S3: in T2 S43(bus_seg), in T3/Tw/T4 the s43 register
        logic        s5_if;  // S5 = flags.IF
        logic [7:0]  wdata;  // write data of MEMW/IOW, valid T1 .. transfer cycle
        logic        halt;   // 1 in the HLT_2 cycle (one HALT status, chapter 7.5)
    } cpu_bus_t;
    
    typedef enum logic [4:0] {
        SRC_RA = 5'h00, // All others below must increment sequentially!
        SRC_RC,
        SRC_RS,
        SRC_RD,
        SRC_PC,
        SRC_IND,
        SRC_OPR,
        SRC_Q,
        SRC_A, SRC_C, SRC_E, SRC_L,
        SRC_TMPA, SRC_TMPB, SRC_TMPC,
        SRC_F,
        SRC_X, SRC_B,
        SRC_M,
        SRC_R,
        SRC_SIGMA,
        SRC_ONES,
        SRC_CR,
        SRC_ZERO,
        SRC_XA, SRC_BC, SRC_DE, SRC_HL, SRC_SP, SRC_MP, SRC_IJ, SRC_IK
    } src_t;
    
    typedef struct packed {
        tstate_t tstate;
        bus_type_t bus_type;
        bus_type_t last_type;
        logic [7:0] rdata_q;
        
        logic [2:0] qlen;
        
        // ???
        logic [15:0] q_front;
        
        // Others...
        logic [15:0] pc;
    } biu_early_t;
    
    typedef struct packed {
        logic [8:0] ar;
        logic [3:0] cr;
    } mp_t;
    
    // ALU operation codes 11h-13h, 1Eh, 1Fh are unused.
    typedef enum logic [4:0] {
        ALU_ADD  = 5'h00, ALU_OR   = 5'h01, ALU_ADC  = 5'h02, ALU_SBB  = 5'h03,
        ALU_AND  = 5'h04, ALU_SUBT = 5'h05, ALU_XOR  = 5'h06, ALU_CMP  = 5'h07,
        ALU_ROL  = 5'h08, ALU_ROR  = 5'h09, ALU_LRCY = 5'h0A, ALU_RRCY = 5'h0B,
        ALU_SHL  = 5'h0C, ALU_SHR  = 5'h0D, ALU_SETMO= 5'h0E, ALU_SAR  = 5'h0F,
        ALU_PASS = 5'h10,
        ALU_DAA  = 5'h14, ALU_DAS  = 5'h15, ALU_AAA  = 5'h16, ALU_AAS  = 5'h17,
        ALU_INC  = 5'h18, ALU_DEC  = 5'h19, ALU_COM1 = 5'h1A, ALU_NEG  = 5'h1B,
        ALU_INC2 = 5'h1C, ALU_DEC2 = 5'h1D
    } alu_op_t;

    typedef struct packed {
        logic of_, df, if_, tf, sf, zf, af, pf, cf; // `if` is a keyword: use if_ (and of_ for symmetry)
    } flags_t;
    
    function automatic logic [15:0] flags16(flags_t f); // 16-bit read form (S5.1)
        return {4'b1111, f.of_, f.df, f.if_, f.tf, f.sf, f.zf, 1'b0, f.af, 1'b0, f.pf, 1'b1, f.cf};
    endfunction
    
    typedef struct packed {
        logic        flush;                       // FLUSH: empty queue, QS = FLUSH, pf_en <- 1 at P9
        logic        corr;                        // CORR done: pc <- pc − qlen, qlen <- 0
        logic        pc_we; // dst == PC
        logic [15:0] pc_wdata;  // dst == PC
        logic        pop; // Q (SUBS), FC (FIRST), ModR/M (SUBS)
        qs_t         pop_qs;    // Q (SUBS), FC (FIRST), ModR/M (SUBS)
        logic        pf_off;                      // SUSP, HLT_START: pf_en <- 0
        logic        cancel;                      // bus_type <- PASV
        logic        req_set, req_clr;            // eu_req <- 1 / 0
        logic        start;                       // start an EU bus cycle:
        bus_type_t   btype;                       //   bus_type <- btype ("type" is a keyword)
        bus_seg_t    seg;                         //   bus_seg  <- seg
        logic [19:0] addr;                        //   bus_addr <- addr
        logic        wdata_we; // wdata <- wdata
        logic [7:0]  wdata; // wdata <- wdata
    } biu_cmd_t;
    
    typedef struct packed {
        logic g_lock, g_segovr, g_rep, g_hlt, g_cmc, g_mov_imm, g_incdec, g_f1zz_rep,
            g_byte, g_w_bit0, g_1bl, g_dir, g_r_sreg, g_m_acc, g_flag_op, g_alu_top,
            g_modrm, g_prefix, g_ar_modrm, g_ea_read, g_mem;
    } grp_t;
    
    typedef struct packed {
        logic cf_l, pf_l, af_l, zf_l, sf_l, of_l, z16;
    } flag_latch_t;
endpackage
