// Types and helpers shared by the 8088 modules.

package cpu8088_pkg;

    // Bus Cycle Encodings
    typedef enum logic [2:0] {TI, T1, T2, T3, T4, TW} tstate_t; // Values equal the MOO T-state codes

    typedef enum logic [2:0] { // S2 to S0 status pin encoding
        INTA = 3'b000, IOR = 3'b001, IOW = 3'b010, HALT = 3'b011,
        CODE = 3'b100, MEMR = 3'b101, MEMW = 3'b110, PASV = 3'b111
    } bus_type_t;

    typedef enum logic [2:0] {ES, CS, SS, DS, ZERO} bus_seg_t; // Values equal the sreg index

    typedef enum logic [1:0] {QS_NONE, QS_FIRST, QS_FLUSH, QS_SUBS} qs_t; // QS1 and QS0 pin values

    // Core Bus, one record per CPU cycle, built from start-of-cycle register values
    typedef struct packed {
        tstate_t     tstate; // T-state of this cycle
        bus_type_t   ctype;  // T1 to T3 and Tw: bus_type, T4: last_type, Ti: PASV
        logic        ale;    // True when tstate == T1
        logic [19:0] addr;   // Valid from T1 to the transfer cycle, may change in T4
        logic [1:0]  s43;    // S4 and S3, valid from T2 to T4
        logic        s5_if;  // S5 = flags.IF
        logic [7:0]  wdata;  // Write data, valid from T1 to the transfer cycle
        logic        halt;   // One HALT status cycle
    } cpu_bus_t;

    // Sequencer States
    typedef enum logic [1:0] {
        LD_IDLE,    // No instruction, waiting for an opcode
        LD_FIRST,   // First byte taken, second clock (SC) still to come
        LD_RUN,     // Microcode running
        LD_RUN_NEXT // Microcode running and the next opcode already taken
    } ld_state_t;

    typedef enum logic [3:0] {
        RUN, BUBBLE, SUSP_WAIT, CORR_WAIT, IO_DLY2, IO_DLY1, IO_START, IO_1ST,
        IO_2ND, HLT_START, HLT_3, HLT_2, HLT_1, HALTED
    } eu_state_t;

    // EU and BIU Interface
    typedef struct packed { // BIU state after its early phases, read by the EU
        tstate_t     tstate;       // Start of cycle
        bus_type_t   bus_type;     // PASV in the transfer cycle
        bus_type_t   last_type;
        logic [7:0]  rdata_q;      // Data of a transfer in this cycle
        logic [2:0]  qlen;
        logic [7:0]  q_front;      // Front queue byte, valid when qlen != 0
        logic [15:0] pc;
        logic        q_pfull, pf_en, eu_req;
        logic        t4_d1, t4_d2; // T4 one and two cycles ago
        logic        can_prefetch; // A code fetch could be decided now
    } biu_early_t;

    typedef struct packed { // EU commands, applied by the BIU before its late phases
        logic        pop;      // Remove the front queue byte
        qs_t         pop_qs;   // QS code of the pop (FIRST or SUBS)
        logic        flush;    // Empty the queue, report FLUSH, and enable prefetch at cycle end
        logic        corr;     // Point PC back, pc <- pc - qlen, then empty the queue
        logic        pc_we;
        logic [15:0] pc_wdata;
        logic        pf_off;   // Disable prefetch
        logic        cancel;   // Drop a bus request that has not started
        logic        req_set;  // Set eu_req, eu_req <- 1
        logic        req_clr;  // Clear eu_req, eu_req <- 0
        logic        start;    // Request an EU bus cycle with btype, seg, and addr
        bus_type_t   btype;
        bus_seg_t    seg;
        logic [19:0] addr;
        logic        wdata_we;
        logic [7:0]  wdata;
    } biu_cmd_t;

    // Microinstruction Fields
    typedef enum logic [4:0] { // Source codes, in ROM order so that ranges work
        SRC_RA, SRC_RC, SRC_RS, SRC_RD, SRC_PC, SRC_IND, SRC_OPR, SRC_Q,
        SRC_A, SRC_C, SRC_E, SRC_L, SRC_TMPA, SRC_TMPB, SRC_TMPC, SRC_F,
        SRC_X, SRC_B, SRC_M, SRC_R, SRC_SIGMA, SRC_ONES, SRC_CR, SRC_ZERO,
        SRC_XA, SRC_BC, SRC_DE, SRC_HL, SRC_SP, SRC_MP, SRC_IJ, SRC_IK
    } src_t;

    typedef enum logic [4:0] { // Destination codes, in ROM order so that ranges work
        DST_RA, DST_RC, DST_RS, DST_RD, DST_PC, DST_IND, DST_OPR, DST_NONE,
        DST_A, DST_C, DST_E, DST_L, DST_TMPA, DST_TMPB, DST_TMPC, DST_F,
        DST_X, DST_B, DST_M, DST_R, DST_TMPAL, DST_TMPBL, DST_TMPAH, DST_TMPBH,
        DST_XA, DST_BC, DST_DE, DST_HL, DST_SP, DST_MP, DST_IJ, DST_IK
    } dst_t;

    typedef enum logic [2:0] { // Types 2 and 3 do not exist
        UT_SHORT_JUMP = 3'd0, UT_ALU_SETUP = 3'd1, UT_MISC = 3'd4,
        UT_LONG_JUMP = 3'd5, UT_BUS = 3'd6, UT_LONG_CALL = 3'd7
    } uop_type_t;

    typedef enum logic [3:0] {
        C_F1ZZ, C_MOD1, C_L8, C_Z, C_NCZ, C_TEST, C_OF, C_CY,
        C_UNC, C_NF1, C_NZ, C_X0, C_NCY, C_F1, C_INT, C_XC
    } cond_t;

    typedef enum logic [3:0] { // First action of a type 4 microinstruction, other codes do nothing
        OPQR_MAXC = 4'h0, OPQR_FLUSH = 4'h1, OPQR_CF1 = 4'h2, OPQR_CITF = 4'h3,
        OPQR_RCY = 4'h4, OPQR_CCOF = 4'h6, OPQR_SCOF = 4'h7, OPQR_WAIT = 4'h8,
        OPQR_NONE = 4'hF
    } opqr_t;

    typedef enum logic [2:0] { // Second action of a type 4 microinstruction
        STU_RNI = 3'd0, STU_WB_NX = 3'd1, STU_CORR = 3'd2, STU_SUSP = 3'd3,
        STU_RTN = 3'd4, STU_NX = 3'd5, STU_NONE = 3'd7
    } stu_t;

    typedef enum logic [1:0] {BK_READ, BK_INTA, BK_WRITE, BK_HALT} bus_kind_t;

    typedef enum logic [1:0] {SEGSEL_ES, SEGSEL_ZERO, SEGSEL_SS, SEGSEL_DEFAULT} seg_sel_t;

    typedef enum logic [1:0] { // IND update after a transfer
        STEP_INC2, STEP_STRING, STEP_DEC2, STEP_NONE
    } ind_step_t;

    typedef struct packed { // Operand of a type 6 (bus) microinstruction
        bus_kind_t kind;
        logic      rni; // Run next instruction when the transfer completes
        seg_sel_t  seg;
        ind_step_t step;
    } io_op_t;

    // ALU operation codes 11h to 13h, 1Eh, and 1Fh are unused.
    typedef enum logic [4:0] {
        ALU_ADD = 5'h00, ALU_OR = 5'h01, ALU_ADC = 5'h02, ALU_SBB = 5'h03,
        ALU_AND = 5'h04, ALU_SUBT = 5'h05, ALU_XOR = 5'h06, ALU_CMP = 5'h07,
        ALU_ROL = 5'h08, ALU_ROR = 5'h09, ALU_LRCY = 5'h0A, ALU_RRCY = 5'h0B,
        ALU_SHL = 5'h0C, ALU_SHR = 5'h0D, ALU_SETMO = 5'h0E, ALU_SAR = 5'h0F,
        ALU_PASS = 5'h10, ALU_XI = 5'h11, // XI is replaced at setup
        ALU_DAA = 5'h14, ALU_DAS = 5'h15, ALU_AAA = 5'h16, ALU_AAS = 5'h17,
        ALU_INC = 5'h18, ALU_DEC = 5'h19, ALU_COM1 = 5'h1A, ALU_NEG = 5'h1B,
        ALU_INC2 = 5'h1C, ALU_DEC2 = 5'h1D
    } alu_op_t;

    typedef enum logic [1:0] {SEL_TMPA, SEL_TMPB, SEL_TMPC, SEL_ZERO} alu_sel_t; // SEL_ZERO is unused by the ROM

    // Decode and Data Types
    typedef struct packed { // Microcode address, AR.CR
        logic [8:0] ar;
        logic [3:0] cr;
    } mp_t;

    typedef struct packed { // Group decode signals, bit 20 first, as stored in group.mem
        logic g_lock, g_segovr, g_rep, g_hlt, g_cmc, g_mov_imm, g_incdec, g_f1zz_rep,
            g_byte, g_w_bit0, g_1bl, g_dir, g_r_sreg, g_m_acc, g_flag_op, g_alu_top,
            g_modrm, g_prefix, g_ar_modrm, g_ea_read, g_mem;
    } grp_t;

    typedef struct packed { // The nine stored flags, if and of are keywords
        logic of_, df, if_, tf, sf, zf, af, pf, cf;
    } flags_t;

    typedef struct packed { // ALU flag store, loaded when a microinstruction reads SIGMA
        logic cf, pf, af, zf, sf, of_;
        logic z16; // Whole 16-bit result is zero
    } flag_store_t;

    // FLAGS as a 16-bit word, with the constant bits filled in
    function automatic logic [15:0] flags16(flags_t f);
        return {4'b1111, f.of_, f.df, f.if_, f.tf, f.sf, f.zf, 1'b0, f.af, 1'b0, f.pf, 1'b1, f.cf};
    endfunction

    function automatic flags_t flags_from16(logic [15:0] v);
        return '{of_: v[11], df: v[10], if_: v[9], tf: v[8], sf: v[7], zf: v[6], af: v[4], pf: v[2], cf: v[0]};
    endfunction

    // Test Port, simulation only (the ports exist only with CPU_TESTPORT)
    typedef enum logic [2:0] {TP_REG16, TP_SREG, TP_FLAGS, TP_PC, TP_QUEUE} tp_sel_t;

    typedef struct packed {
        logic        hold;  // CPU frozen, only test port writes change state
        logic        we;    // Write wdata into the register named by sel and idx
        tp_sel_t     sel;
        logic [2:0]  idx;   // Index into reg16 or sreg
        logic [15:0] wdata;
    } tp_in_t;

    typedef struct packed {
        logic [7:0][15:0] reg16;    // AX CX DX BX SP BP SI DI
        logic [3:0][15:0] sreg;     // ES CS SS DS
        flags_t           flags;
        logic [15:0]      fc_ip;    // IP of the instruction whose opcode was read last
        eu_state_t        eu_state;
        ld_state_t        ld_state;
        logic             row_run;  // A microinstruction ran this cycle
        logic [8:0]       row;      // ROM row of that microinstruction
    } tp_eu_t;

    typedef struct packed {
        logic [7:0] qbyte;    // Byte popped last cycle
        logic [2:0] qlen;
        logic       q_pfull, pf_en, eu_req;
        bus_type_t  bus_type; // Pending or current request
    } tp_biu_t;

endpackage
