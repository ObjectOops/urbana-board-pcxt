// Execution unit and loader of the 8088.

module cpu8088_eu import cpu8088_pkg::*; (
    input  logic        clk, ce, rst,
    input  biu_early_t  e,         // BIU state after its early phases
    output biu_cmd_t    cmd,       // Commands to the BIU late phases
    output logic        eu_io_1st, // True when eu_state == IO_1ST, for the INTA lock
    output logic        eu_halt,   // True when eu_state == HLT_2, the HALT status cycle
    output logic        lock,      // LOCK prefix active
    output logic        flag_if,   // IF flag, for the S5 pin
    output logic [15:0] cs,        // CS after the execution phase, for code fetch addresses
    input  logic        bus_ready,
    input  logic        intr,      // Level, from the 8259
    input  logic        nmi,       // Rising edge
    input  logic        test_n     // Tie low, no 8087
`ifdef CPU_TESTPORT
    , input  tp_in_t    tp_in
    , output tp_eu_t    tp_out
`endif
);
    // Registers
    typedef struct packed {
        // Sequencer and Decode
        ld_state_t  ld_state;
        eu_state_t  eu_state;
        mp_t        mp;          // Address of the next microinstruction
        mp_t        sr;          // Subroutine return address
        mp_t        next_mp;     // Entry of the instruction whose opcode was read
        logic [8:0] row;         // ROM row of mp, the microcode ROM address
        grp_t       grp;
        logic [7:0] ir, modrm;
        logic       word;        // 16-bit operation
        logic       use_mem;     // ModR/M names memory, the operand is in OPR
        logic       m_is_m;      // M is the RM side, else M and R swap
        logic       ea_ss;       // The EA uses BP, so the default segment is SS
        alu_op_t    alu_op;
        alu_sel_t   alu_sel;
        io_op_t     io_op;
        logic       rni;         // Run next instruction
        logic       nx;          // Next instruction may start one microinstruction early
        logic       skip_rni;    // M was written to memory, ignore the next RNI
        logic       halt_extra;  // HLT wakes one cycle later

        // Programmer Visible
        logic [7:0][15:0] reg16; // AX CX DX BX SP BP SI DI
        logic [3:0][15:0] sreg;  // ES CS SS DS
        flags_t           flags;

        // Microcode Visible and Internal
        logic [2:0][15:0] tmp;   // Temporaries tmpa, tmpb, and tmpc
        logic [15:0]      ind, opr;
        flag_store_t      fstore;
        logic             carry_gate;
        logic [3:0]       cnt;   // Loop counter
        logic             f1;    // REP active, or the MUL and DIV sign flag
        logic             repne;
        logic             seg_ovr_en;
        logic [1:0]       seg_ovr;
        logic             lock;
        logic             read_prefix; // The last opcode was a prefix

        // Interrupts
        logic inhibit, trap_en_dly, trap_dis_dly;
        logic nmi_pending, nmi_d, intr_q;

        // Simulation Only, trimmed in synthesis because nothing reads it
        logic [15:0] fc_ip;      // IP of the instruction whose opcode was read last
    } regs_t;

    // Reset values: all zero, then the named fields. A packed struct may be cleared as
    // a whole, but an assignment pattern cannot give its enum members a plain '0.
    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.ld_state = LD_IDLE;
        r.eu_state = RUN;
        r.alu_op = ALU_ADD;
        r.alu_sel = SEL_TMPA;
        r.sreg[CS] = 16'hFFFF;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    // Interrupt entries of the microcode
    localparam mp_t TRAP_ENTRY = '{ar: 9'h100, cr: 4'h0};
    localparam mp_t NMI_ENTRY = '{ar: 9'h100, cr: 4'h1};
    localparam mp_t INTR_ENTRY = '{ar: 9'h100, cr: 4'h2};

    localparam logic [7:0] OPCODE_POP_SS = 8'h17;

    // Register Stores and Working Copies
    regs_t regs, regs_n;
    logic [2:0] qlen_n;     // Queue length after this cycle's pops and flushes
    bus_type_t  bus_type_n; // BIU request after this cycle's cancels and starts

    // Microinstruction
    logic [20:0] uc;        // ROM word of regs.mp, the ROM output register
    logic [8:0]  rom_addr;
    src_t        uop_src;
    dst_t        uop_dst;
    logic        uop_f;     // Commit the ALU flags on a SIGMA read
    uop_type_t   uop_type;

    // Decode ROMs, read in the same cycle, so they are LUT ROMs
    // PLA: 7-bit block of {AR, CR[3:2]}, the ROM row is {block, CR[1:0]}.
    // XLAT: {target AR.CR, ea_ss} of a translation index. GROUP: grp_t of {irq, opcode}.
    logic [6:0]  pla_rom [2048];
    logic [13:0] xlat_rom [256];
    (* rom_style = "distributed" *) logic [20:0] group_rom [512];
    grp_t        next_grp;  // GROUP word of next_mp, the instruction whose opcode was read

    // ALU
    logic [15:0] alu_a, alu_b, alu_r;
    flag_store_t alu_fout;

    // Test Port, all zero when the test port is absent
    tp_in_t tp;
    logic   row_run;        // A microinstruction runs this cycle

    // Direct Outputs to the BIU
    // These decode registers only. The BIU reads them in its early phases, before
    // this unit's main block, so they stay outside it.
    assign eu_io_1st = (regs.eu_state == IO_1ST);
    assign eu_halt = (regs.eu_state == HLT_2);
    assign lock = regs.lock;
    assign flag_if = regs.flags.if_;

    // CS after this cycle's moves, read only by the BIU late phases
    assign cs = regs_n.sreg[CS];

    // GROUP decode of the stored next_mp, a ROM read before the main block. set_next stores
    // next_mp in the opcode cycle; its users run in later cycles only, so they see this value.
    assign next_grp = grp_t'(group_rom[regs.next_mp.ar]);

    // Microinstruction Fields, pure wiring of the ROM word
    assign uop_dst = dst_t'({uc[16], uc[17], uc[18], uc[19], uc[20]});
    assign uop_src = src_t'({uc[15], uc[14], uc[12], uc[11], uc[13]});
    assign uop_f = uc[10];
    assign uop_type = uop_type_t'(uc[9] ? uc[9:7] : {2'b00, uc[8]});

    // ALU Operands
    // A SIGMA read happens before anything else changes them in a cycle, so the ALU
    // reads the stored values. Reading the working copy would form a loop.
    assign alu_a = (regs.alu_sel == SEL_ZERO) ? '0 : regs.tmp[regs.alu_sel];
    assign alu_b = regs.tmp[SEL_TMPB];

    // One Cycle: Execution, Loader, and Interrupt Inputs
    always_comb begin
        regs_n = regs;
        cmd = '0;
        qlen_n = e.qlen;
        bus_type_n = e.bus_type;

        if (tp.hold) begin
            test_port_write();
        end
        else begin
            if (regs_n.ld_state inside {LD_RUN, LD_RUN_NEXT}) begin
                execute();
            end
            load();
            sample_interrupts();
        end

        regs_n.row = pla_row(regs_n.mp);
    end

    // Execution Phase, one transition per EU state
    function automatic void execute();
        unique case (regs_n.eu_state)
            RUN: begin
                // A Q source with an empty queue stalls the microinstruction.
                if (!(uop_src == SRC_Q && qlen_n == '0)) begin
                    execute_uop();
                end
            end
            BUBBLE: begin
                regs_n.eu_state = RUN;
            end
            SUSP_WAIT: begin
                if (e.tstate == T4) begin
                    regs_n.eu_state = RUN;
                end
            end
            CORR_WAIT: begin
                if (bus_type_n == PASV && e.tstate != T4) begin
                    cmd.corr = 1'b1;
                    qlen_n = '0;
                    regs_n.eu_state = RUN;
                end
            end
            IO_DLY2: begin
                if (bus_ready || !(e.tstate inside {T3, TW})) begin
                    regs_n.eu_state = IO_DLY1;
                end
            end
            IO_DLY1: begin
                if (e.tstate != T4) begin
                    regs_n.eu_state = IO_START;
                end
            end
            IO_START: begin
                if (bus_type_n == PASV) begin
                    send_wdata(regs_n.opr[7:0]);
                    start_bus(regs_n.ind);
                    regs_n.eu_state = IO_1ST;
                end
            end
            IO_1ST: begin
                if (!regs_n.word) begin
                    cmd.req_clr = 1'b1;
                end
                // PASV again means the transfer completed in this cycle.
                if (bus_type_n == PASV) begin
                    send_wdata(regs_n.opr[15:8]);
                    regs_n.opr = {8'h00, e.rdata_q};
                    if (!regs_n.word) begin
                        access_done(8'h00);
                    end
                    else begin
                        start_bus(regs_n.ind + 16'd1);
                        regs_n.eu_state = IO_2ND;
                    end
                end
            end
            IO_2ND: begin
                cmd.req_clr = 1'b1;
                if (bus_type_n == PASV) begin
                    access_done(e.rdata_q);
                end
            end
            HLT_START: begin
                cmd.pf_off = 1'b1;
                regs_n.eu_state = (bus_type_n != PASV) ? HLT_3 : HLT_2;
            end
            HLT_3: begin
                if (bus_type_n == PASV) begin
                    regs_n.eu_state = HLT_2;
                end
            end
            HLT_2: begin
                regs_n.eu_state = HLT_1;
            end
            HLT_1: begin
                regs_n.eu_state = HALTED;
            end
            HALTED: begin
                if (int_req()) begin
                    if (regs_n.halt_extra) begin
                        regs_n.halt_extra = 1'b0;
                    end
                    else begin
                        regs_n.rni = 1'b1;
                        regs_n.eu_state = RUN;
                    end
                end
            end
            default: begin
            end
        endcase
    endfunction

    // One microinstruction: advance, move source to destination, then the typed action
    function automatic void execute_uop();
        logic [15:0] v;
        regs_n.mp.cr = regs_n.mp.cr + 4'd1;
        v = read_src(uop_src);
        write_dst(uop_dst, v);
        action();
    endfunction

    // Loader Phase
    function automatic void load();
        unique case (regs_n.ld_state)
            LD_IDLE: begin
                read_opcode(LD_IDLE);
            end
            LD_FIRST, LD_RUN_NEXT: begin
                second_clock();
            end
            LD_RUN: begin
                if (regs_n.rni) begin
                    read_opcode(LD_IDLE);
                end
                else if (regs_n.nx) begin
                    read_opcode(LD_RUN);
                end
            end
            default: begin
            end
        endcase
    endfunction

    // First clock: take an interrupt or the next opcode. ns is LD_IDLE or LD_RUN.
    // No interrupt is taken right after a prefix.
    function automatic void read_opcode(ld_state_t ns);
        logic [7:0] opcode;
        if (!regs_n.read_prefix && regs_n.nmi_pending) begin
            regs_n.nmi_pending = 1'b0;
            set_next(ns, NMI_ENTRY);
        end
        else if (!regs_n.read_prefix && intr_ok()) begin
            set_next(ns, INTR_ENTRY);
        end
        else if (!regs_n.read_prefix && trap_req()) begin
            set_next(ns, TRAP_ENTRY);
        end
        else if (qlen_n != '0) begin
            regs_n.fc_ip = (cmd.pc_we ? cmd.pc_wdata : e.pc) - 16'(qlen_n);
            opcode = pop(QS_FIRST);
            set_next(ns, '{ar: {1'b0, opcode}, cr: 4'h0});
        end
        else begin
            regs_n.ld_state = ns; // Try again next cycle
        end
    endfunction

    function automatic void set_next(ld_state_t ns, mp_t a);
        regs_n.next_mp = a;
        regs_n.ld_state = (ns == LD_RUN) ? LD_RUN_NEXT : LD_FIRST;
        regs_n.inhibit = 1'b0;
        regs_n.trap_en_dly = 1'b0;
        regs_n.trap_dis_dly = 1'b0;
    endfunction

    // Second clock: start the instruction whose opcode was read
    function automatic void second_clock();
        if (!regs_n.grp.g_prefix) begin // The grp field still names the previous instruction
            regs_n.seg_ovr_en = 1'b0;
            regs_n.f1 = 1'b0;
            regs_n.repne = 1'b0;
            regs_n.lock = 1'b0;
        end
        if (next_grp.g_1bl) begin
            start_1bl();
        end
        else if (!next_grp.g_modrm) begin
            start_micro(8'h00);
        end
        else begin
            regs_n.ld_state = LD_FIRST; // The EU waits for the ModR/M byte
            if (qlen_n != '0) begin
                start_micro(pop(QS_SUBS));
            end
        end
    endfunction

    // Start the microcode of an instruction
    function automatic void start_micro(logic [7:0] modrm_in);
        logic [13:0] t;
        regs_n.ld_state = LD_RUN;
        regs_n.read_prefix = 1'b0;
        regs_n.ir = regs_n.next_mp.ar[7:0];
        regs_n.grp = next_grp;
        regs_n.mp = regs_n.next_mp;
        regs_n.word = ~(regs_n.grp.g_w_bit0 & ~regs_n.ir[0]) & ~regs_n.grp.g_byte;
        store_flags();
        regs_n.alu_op = ALU_ADD;
        regs_n.alu_sel = SEL_TMPA;
        regs_n.m_is_m = ~regs_n.grp.g_dir | ~regs_n.ir[1];
        regs_n.rni = 1'b0;
        regs_n.nx = 1'b0;
        regs_n.skip_rni = 1'b0;
        regs_n.eu_state = RUN;
        regs_n.use_mem = 1'b0;
        // POP SS holds off INTR until one more instruction has run, so that a POP SS
        // and the SP load after it are never split by an interrupt. MOV SS does not.
        if (regs_n.ir == OPCODE_POP_SS) begin
            regs_n.inhibit = 1'b1;
        end
        if (regs_n.grp.g_modrm) begin
            regs_n.carry_gate = 1'b0;
            regs_n.modrm = modrm_in;
            if (regs_n.grp.g_ar_modrm) begin // Group opcodes F6, F7, FE, and FF
                regs_n.mp = '{ar: {regs_n.ir[0], 4'b1111, regs_n.ir[3], regs_n.modrm[5:3]}, cr: 4'h0};
                regs_n.eu_state = BUBBLE;
            end
            regs_n.use_mem = (regs_n.modrm[7:6] != 2'b11);
            if (regs_n.use_mem) begin // Call the EA routine
                t = xlat_rom[{regs_n.modrm[7:6], regs_n.modrm[2:0], 3'b010}];
                regs_n.ea_ss = t[0];
                regs_n.sr = regs_n.mp;
                regs_n.mp = mp_t'(t[13:1]);
                regs_n.eu_state = BUBBLE;
            end
        end
    endfunction

    // Start a one-byte instruction that has no microcode: prefixes, HLT, and flag operations
    function automatic void start_1bl();
        regs_n.ld_state = LD_IDLE;
        regs_n.ir = regs_n.next_mp.ar[7:0];
        regs_n.grp = next_grp;
        regs_n.read_prefix = 1'b0;
        if (regs_n.grp.g_lock) begin
            regs_n.lock = 1'b1;
            regs_n.read_prefix = 1'b1;
        end
        else if (regs_n.grp.g_rep) begin
            regs_n.f1 = 1'b1;
            regs_n.repne = ~regs_n.ir[0];
            regs_n.read_prefix = 1'b1;
        end
        else if (regs_n.grp.g_segovr) begin
            regs_n.seg_ovr_en = 1'b1;
            regs_n.seg_ovr = regs_n.ir[4:3];
            regs_n.read_prefix = 1'b1;
        end
        else if (regs_n.grp.g_hlt) begin
            regs_n.ld_state = LD_RUN;
            regs_n.rni = 1'b0;
            regs_n.nx = 1'b0;
            regs_n.eu_state = HLT_START;
            // One extra HALTED cycle unless the bus was idle
            regs_n.halt_extra = ~((e.tstate == TI && !e.t4_d1 && !e.t4_d2 && bus_type_n == PASV)
                                  || (e.t4_d1 && e.last_type != CODE));
        end
        else if (regs_n.grp.g_cmc) begin
            regs_n.flags.cf = ~regs_n.flags.cf;
        end
        else if (regs_n.grp.g_flag_op) begin
            unique case (regs_n.ir[2:1])
                2'b00: begin // CLC STC
                    regs_n.flags.cf = regs_n.ir[0];
                end
                2'b01: begin // CLI STI
                    if (!regs_n.flags.if_ && regs_n.ir[0]) begin
                        regs_n.inhibit = 1'b1;
                    end
                    regs_n.flags.if_ = regs_n.ir[0];
                end
                2'b10: begin // CLD STD
                    regs_n.flags.df = regs_n.ir[0];
                end
                default: begin
                end
            endcase
        end
    endfunction

    // Interrupt Inputs, sampled at the end of every cycle
    function automatic void sample_interrupts();
        regs_n.intr_q = intr;
        if (nmi && !regs_n.nmi_d) begin
            regs_n.nmi_pending = 1'b1;
        end
        regs_n.nmi_d = nmi;
    endfunction

    function automatic logic intr_ok();
        return regs_n.flags.if_ & regs_n.intr_q & ~regs_n.inhibit;
    endfunction

    function automatic logic trap_req();
        return (regs_n.flags.tf | regs_n.trap_dis_dly) & ~regs_n.trap_en_dly;
    endfunction

    // Interrupt request for condition INT and the HALTED wake-up. A trap does not count.
    function automatic logic int_req();
        return regs_n.nmi_pending | intr_ok();
    endfunction

    // Test Port Writes, only while the CPU is held
    function automatic void test_port_write();
        if (tp.we) begin
            unique case (tp.sel)
                TP_REG16: begin
                    regs_n.reg16[tp.idx] = tp.wdata;
                end
                TP_SREG: begin
                    regs_n.sreg[tp.idx[1:0]] = tp.wdata;
                end
                TP_FLAGS: begin
                    regs_n.flags = flags_from16(tp.wdata);
                end
                default: begin // PC and QUEUE belong to the BIU
                end
            endcase
        end
    endfunction

    // Source Read
    function automatic logic [15:0] read_src(src_t s);
        unique case (s) inside
            [SRC_RA:SRC_RD]: begin
                return regs_n.sreg[s[1:0]];
            end
            SRC_PC: begin
                return e.pc;
            end
            SRC_IND: begin
                return regs_n.ind;
            end
            SRC_OPR: begin
                return regs_n.opr;
            end
            SRC_Q: begin
                return {8'h00, pop(QS_SUBS)};
            end
            [SRC_A:SRC_L]: begin // AL CL DL BL
                return reg8_read({1'b0, s[1:0]});
            end
            [SRC_TMPA:SRC_TMPC]: begin
                return regs_n.tmp[s[1:0]];
            end
            SRC_F: begin
                return flags16(regs_n.flags);
            end
            [SRC_X:SRC_B]: begin // AH CH
                return reg8_read({2'b10, s[0]});
            end
            SRC_M: begin
                return m_read();
            end
            SRC_R: begin
                return r_read();
            end
            SRC_SIGMA: begin
                regs_n.fstore = alu_fout; // Every SIGMA read updates the flag store
                if (uop_f) begin
                    commit_flags();
                end
                return alu_r;
            end
            SRC_ONES: begin
                return 16'hFFFF;
            end
            SRC_CR: begin
                regs_n.word = 1'b1; // Keeps interrupt pushes 16-bit after a byte divide
                return {12'h000, regs_n.mp.cr};
            end
            SRC_ZERO: begin
                return '0;
            end
            default: begin // XA to IK
                return regs_n.reg16[s[2:0]];
            end
        endcase
    endfunction

    // Destination Write
    function automatic void write_dst(dst_t d, logic [15:0] val);
        unique case (d) inside
            [DST_RA:DST_RD]: begin
                regs_n.sreg[d[1:0]] = val;
            end
            DST_PC: begin
                cmd.pc_we = 1'b1;
                cmd.pc_wdata = val;
            end
            DST_IND: begin
                regs_n.ind = val;
            end
            DST_OPR: begin
                regs_n.opr = val;
            end
            DST_NONE: begin
            end
            [DST_A:DST_L]: begin // AL CL DL BL
                reg8_write({1'b0, d[1:0]}, val[7:0]);
            end
            [DST_TMPA:DST_TMPC]: begin
                regs_n.tmp[d[1:0]] = val;
            end
            DST_F: begin
                flags_write(val);
            end
            [DST_X:DST_B]: begin // AH CH
                reg8_write({2'b10, d[0]}, val[7:0]);
            end
            DST_M: begin
                m_write(val);
            end
            DST_R: begin
                r_write(val);
            end
            DST_TMPAL: begin
                regs_n.tmp[SEL_TMPA][7:0] = val[7:0];
            end
            DST_TMPBL: begin // Sign-extends
                regs_n.tmp[SEL_TMPB] = {{8{val[7]}}, val[7:0]};
            end
            DST_TMPAH: begin
                regs_n.tmp[SEL_TMPA][15:8] = val[7:0];
            end
            DST_TMPBH: begin
                regs_n.tmp[SEL_TMPB][15:8] = val[7:0];
            end
            default: begin // XA to IK
                regs_n.reg16[d[2:0]] = val;
            end
        endcase
    endfunction

    // A move to F writes the nine stored flags. While the next opcode is still to be
    // read, a change of IF or TF also sets the matching delay bit.
    function automatic void flags_write(logic [15:0] val);
        flags_t old;
        old = regs_n.flags;
        regs_n.flags = flags_from16(val);
        if (regs_n.ld_state == LD_RUN) begin
            if (!old.if_ && regs_n.flags.if_) begin
                regs_n.inhibit = 1'b1;
            end
            if (!old.tf && regs_n.flags.tf) begin
                regs_n.trap_en_dly = 1'b1;
            end
            if (old.tf && !regs_n.flags.tf) begin
                regs_n.trap_dis_dly = 1'b1;
            end
        end
    endfunction

    // Typed Action of a Microinstruction
    function automatic void action();
        unique case (uop_type)
            UT_SHORT_JUMP: begin // Replaces CR only
                if (cond(cond_t'(uc[7:4]))) begin
                    regs_n.mp.cr = uc[3:0];
                    regs_n.eu_state = BUBBLE;
                end
            end
            UT_ALU_SETUP: begin
                alu_setup();
            end
            UT_MISC: begin
                misc_opqr(opqr_t'(uc[6:3]));
                misc_stu(stu_t'(uc[2:0]));
            end
            UT_BUS: begin
                start_io();
            end
            default: begin // Long jump and long call, uc[7] is always 1
                long_jump();
            end
        endcase
    endfunction

    // The operation code stays a plain vector until it is stored: a cast of the ROM
    // field to a local alu_op_t crashes the Vivado 2022.2 simulator compiler (xelab
    // --O1 and above).
    function automatic void alu_setup();
        logic [4:0] a;
        a = uc[7:3];
        // A memory destination ignores the NX request, unless the operation is literally CMP.
        regs_n.nx = uc[0] & ~(regs_n.m_is_m & regs_n.use_mem & regs_n.grp.g_modrm & (a != ALU_CMP));
        regs_n.carry_gate = 1'b1;
        regs_n.alu_op = alu_op_t'(a);
        regs_n.alu_sel = alu_sel_t'(uc[2:1]);
        if (a == ALU_XI) begin // The operation comes from the opcode
            store_flags();
            regs_n.alu_op = alu_op_t'({regs_n.grp.g_alu_top, regs_n.ir[6],
                                       regs_n.ir[7] ? regs_n.modrm[5:3] : regs_n.ir[5:3]});
        end
    endfunction

    function automatic void long_jump();
        logic [7:0] xi;
        if (cond(cond_t'({1'b1, uc[6:4]}))) begin
            regs_n.skip_rni = 1'b0;
            if (uop_type == UT_LONG_CALL) begin
                regs_n.sr = regs_n.mp; // Returns to the next microinstruction
            end
            xi = {uc[8], uc[3:0], ~regs_n.grp.g_ea_read, 1'b0, (regs_n.modrm[7:6] == 2'b00)};
            regs_n.mp = mp_t'(xlat_rom[xi][13:1]);
            regs_n.eu_state = BUBBLE;
        end
    endfunction

    // First action of a type 4 microinstruction
    function automatic void misc_opqr(opqr_t o);
        unique case (o)
            OPQR_MAXC: begin
                regs_n.cnt = regs_n.word ? 4'd15 : 4'd7;
            end
            OPQR_FLUSH: begin
                cmd.flush = 1'b1;
                qlen_n = '0;
            end
            OPQR_CF1: begin
                regs_n.f1 = ~regs_n.f1;
            end
            OPQR_CITF: begin
                regs_n.flags.if_ = 1'b0;
                regs_n.flags.tf = 1'b0;
            end
            OPQR_RCY: begin
                regs_n.fstore.cf = 1'b0;
                regs_n.carry_gate = 1'b0;
            end
            OPQR_CCOF: begin
                regs_n.fstore.cf = 1'b0;
                regs_n.flags.cf = 1'b0;
                regs_n.flags.of_ = 1'b0;
            end
            OPQR_SCOF: begin
                regs_n.fstore.cf = 1'b1;
                regs_n.flags.cf = 1'b1;
                regs_n.flags.of_ = 1'b1;
            end
            default: begin // WAIT, none, and unused codes
            end
        endcase
    endfunction

    // Second action of a type 4 microinstruction
    function automatic void misc_stu(stu_t s);
        unique case (s)
            STU_RNI: begin
                if (!regs_n.skip_rni) begin
                    regs_n.rni = 1'b1;
                end
            end
            STU_WB_NX: begin
                if (!regs_n.m_is_m || !regs_n.use_mem || regs_n.alu_op == ALU_CMP) begin
                    regs_n.nx = 1'b1;
                end
            end
            STU_CORR: begin
                regs_n.eu_state = CORR_WAIT;
            end
            STU_SUSP: begin
                cmd.pf_off = 1'b1;
                if (e.tstate inside {T4, TI}) begin
                    cancel_request();
                end
                else begin
                    regs_n.eu_state = SUSP_WAIT;
                end
            end
            STU_RTN: begin
                regs_n.flags.cf = regs_n.fstore.cf;
                regs_n.mp = regs_n.sr;
                regs_n.eu_state = BUBBLE;
            end
            STU_NX: begin
                regs_n.nx = 1'b1;
            end
            default: begin // None
            end
        endcase
    endfunction

    // Conditions, evaluated after the move. NCZ decrements cnt whether taken or not.
    function automatic logic cond(cond_t c);
        logic jcc;
        logic nz;
        unique case (c)
            C_F1ZZ: begin
                if (regs_n.grp.g_f1zz_rep) begin // REPE and REPNE exit
                    return regs_n.flags.zf == (regs_n.f1 & regs_n.repne);
                end
                return regs_n.flags.zf != regs_n.ir[0]; // LOOPE and LOOPNE
            end
            C_MOD1: begin
                return regs_n.modrm[6];
            end
            C_L8: begin
                if (regs_n.grp.g_mov_imm) begin
                    return ~regs_n.ir[3];
                end
                return ~regs_n.ir[0] | (regs_n.ir[2:1] == 2'b01);
            end
            C_Z: begin
                return regs_n.fstore.z16;
            end
            C_NCZ: begin
                nz = (regs_n.cnt != 4'd0);
                regs_n.cnt = regs_n.cnt - 4'd1;
                return nz;
            end
            C_TEST: begin
                return test_n;
            end
            C_OF: begin
                return regs_n.flags.of_;
            end
            C_CY: begin
                return regs_n.fstore.cf;
            end
            C_UNC: begin
                return 1'b1;
            end
            C_NF1: begin
                return ~regs_n.f1;
            end
            C_NZ: begin
                return ~regs_n.fstore.z16;
            end
            C_X0: begin
                return regs_n.grp.g_ar_modrm ? regs_n.modrm[3] : regs_n.ir[3];
            end
            C_NCY: begin
                return ~regs_n.fstore.cf;
            end
            C_F1: begin
                return regs_n.f1;
            end
            C_INT: begin
                return int_req();
            end
            default: begin // XC, the Jcc condition
                unique case (regs_n.ir[3:1])
                    3'd0: begin
                        jcc = regs_n.flags.of_;
                    end
                    3'd1: begin
                        jcc = regs_n.flags.cf;
                    end
                    3'd2: begin
                        jcc = regs_n.flags.zf;
                    end
                    3'd3: begin
                        jcc = regs_n.flags.cf | regs_n.flags.zf;
                    end
                    3'd4: begin
                        jcc = regs_n.flags.sf;
                    end
                    3'd5: begin
                        jcc = regs_n.flags.pf;
                    end
                    3'd6: begin
                        jcc = regs_n.flags.sf ^ regs_n.flags.of_;
                    end
                    default: begin
                        jcc = (regs_n.flags.sf ^ regs_n.flags.of_) | regs_n.flags.zf;
                    end
                endcase
                return jcc ^ regs_n.ir[0];
            end
        endcase
    endfunction

    // Flag Store
    function automatic void store_flags(); // Leaves z16 unchanged
        regs_n.fstore.cf = regs_n.flags.cf;
        regs_n.fstore.pf = regs_n.flags.pf;
        regs_n.fstore.af = regs_n.flags.af;
        regs_n.fstore.zf = regs_n.flags.zf;
        regs_n.fstore.sf = regs_n.flags.sf;
        regs_n.fstore.of_ = regs_n.flags.of_;
    endfunction

    function automatic void commit_flags(); // DF, IF, and TF are unchanged
        regs_n.flags.cf = regs_n.fstore.cf;
        regs_n.flags.pf = regs_n.fstore.pf;
        regs_n.flags.af = regs_n.fstore.af;
        regs_n.flags.zf = regs_n.fstore.zf;
        regs_n.flags.sf = regs_n.fstore.sf;
        regs_n.flags.of_ = regs_n.fstore.of_;
    endfunction

    // EU Bus Sequence
    // A type 6 microinstruction requests the bus. The address is computed later, when
    // the transfer can start.
    function automatic void start_io();
        regs_n.io_op = io_op_t'(uc[6:0]);
        regs_n.eu_state = (e.tstate inside {T3, TW} || e.can_prefetch) ? IO_DLY2 : IO_DLY1;
        if (e.tstate inside {T4, TI}) begin
            cancel_request();
        end
        cmd.req_set = 1'b1;
    endfunction

    // Drop a code fetch request that has not started
    function automatic void cancel_request();
        cmd.cancel = 1'b1;
        bus_type_n = PASV;
    endfunction

    // One byte transfer at seg:off. The second byte of a word recomputes the same
    // segment, because io_op, the prefixes, grp, and ea_ss do not change in between.
    function automatic void start_bus(logic [15:0] off);
        cmd.start = 1'b1;
        cmd.seg = segsel(regs_n.io_op.seg);
        cmd.addr = phys(cmd.seg, off);
        cmd.btype = bustype(regs_n.io_op.kind);
        bus_type_n = cmd.btype;
    endfunction

    function automatic void send_wdata(logic [7:0] b);
        cmd.wdata_we = 1'b1;
        cmd.wdata = b;
    endfunction

    // Finish an EU transfer, h is the high byte of OPR
    function automatic void access_done(logic [7:0] h);
        regs_n.opr[15:8] = h;
        if (regs_n.io_op.rni) begin
            regs_n.rni = 1'b1;
        end
        unique case (regs_n.io_op.step)
            STEP_INC2: begin
                regs_n.ind = regs_n.ind + 16'd2;
            end
            STEP_STRING: begin
                if (regs_n.flags.df) begin
                    regs_n.ind = regs_n.ind - (regs_n.word ? 16'd2 : 16'd1);
                end
                else begin
                    regs_n.ind = regs_n.ind + (regs_n.word ? 16'd2 : 16'd1);
                end
            end
            STEP_DEC2: begin
                regs_n.ind = regs_n.ind - 16'd2;
            end
            default: begin // No update
            end
        endcase
        regs_n.eu_state = RUN;
    endfunction

    function automatic bus_seg_t segsel(seg_sel_t s);
        unique case (s)
            SEGSEL_ES: begin
                return ES;
            end
            SEGSEL_ZERO: begin
                return ZERO;
            end
            SEGSEL_SS: begin
                return SS;
            end
            default: begin // Override prefix, else SS for a BP-based EA, else DS
                if (regs_n.seg_ovr_en) begin
                    return bus_seg_t'({1'b0, regs_n.seg_ovr});
                end
                return (regs_n.grp.g_modrm && regs_n.ea_ss) ? SS : DS;
            end
        endcase
    endfunction

    function automatic bus_type_t bustype(bus_kind_t k);
        unique case (k)
            BK_READ: begin
                return regs_n.grp.g_mem ? MEMR : IOR;
            end
            BK_INTA: begin
                return INTA;
            end
            BK_WRITE: begin
                return regs_n.grp.g_mem ? MEMW : IOW;
            end
            default: begin // Unused by the ROM
                return HALT;
            end
        endcase
    endfunction

    function automatic logic [19:0] phys(bus_seg_t seg, logic [15:0] off);
        logic [15:0] base;
        base = (seg == ZERO) ? 16'h0000 : regs_n.sreg[seg[1:0]];
        return {base, 4'h0} + {4'h0, off};
    endfunction

    // Pop the front queue byte. At most one pop happens per cycle.
    function automatic logic [7:0] pop(qs_t code);
        cmd.pop = 1'b1;
        cmd.pop_qs = code;
        qlen_n = qlen_n - 3'd1;
        return e.q_front;
    endfunction

    // Operands M and R
    // M and R name the two operands of a ModR/M instruction, the RM side and the REG
    // side, swapped when the direction bit says so. Without ModR/M they name the
    // register in the opcode.
    function automatic logic [15:0] reg8_read(logic [2:0] n); // AL to BH, zero-extended
        if (n[2]) begin
            return {8'h00, regs_n.reg16[n[1:0]][15:8]};
        end
        return {8'h00, regs_n.reg16[n[1:0]][7:0]};
    endfunction

    function automatic void reg8_write(logic [2:0] n, logic [7:0] b);
        if (n[2]) begin
            regs_n.reg16[n[1:0]][15:8] = b;
        end
        else begin
            regs_n.reg16[n[1:0]][7:0] = b;
        end
    endfunction

    function automatic logic [15:0] rm_side_read();
        if (regs_n.use_mem) begin
            return regs_n.opr;
        end
        if (regs_n.word) begin
            return regs_n.reg16[regs_n.modrm[2:0]];
        end
        return reg8_read(regs_n.modrm[2:0]);
    endfunction

    function automatic void rm_side_write(logic [15:0] val);
        if (regs_n.use_mem) begin
            regs_n.opr = val;
        end
        else if (regs_n.word) begin
            regs_n.reg16[regs_n.modrm[2:0]] = val;
        end
        else begin
            reg8_write(regs_n.modrm[2:0], val[7:0]);
        end
    endfunction

    // A byte read of the REG side returns the whole word, byte-swapped for AH to BH.
    function automatic logic [15:0] reg_side_read();
        logic [15:0] w;
        if (regs_n.grp.g_r_sreg) begin
            return regs_n.sreg[regs_n.modrm[4:3]];
        end
        if (regs_n.word) begin
            return regs_n.reg16[regs_n.modrm[5:3]];
        end
        w = regs_n.reg16[regs_n.modrm[4:3]];
        return regs_n.modrm[5] ? {w[7:0], w[15:8]} : w;
    endfunction

    function automatic void reg_side_write(logic [15:0] val);
        if (regs_n.grp.g_r_sreg) begin
            regs_n.sreg[regs_n.modrm[4:3]] = val;
        end
        else if (regs_n.word) begin
            regs_n.reg16[regs_n.modrm[5:3]] = val;
        end
        else begin
            reg8_write(regs_n.modrm[5:3], val[7:0]);
        end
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

    // CMP writes nothing, and its skip_rni is not updated.
    function automatic void m_write(logic [15:0] val);
        if (regs_n.alu_op != ALU_CMP) begin
            if (regs_n.grp.g_m_acc) begin
                if (regs_n.word) begin
                    regs_n.reg16[0] = val;
                end
                else begin
                    regs_n.reg16[0][7:0] = val[7:0];
                end
            end
            else if (!regs_n.grp.g_modrm) begin
                if (regs_n.grp.g_mov_imm && !regs_n.ir[3]) begin
                    reg8_write(regs_n.ir[2:0], val[7:0]);
                end
                else begin
                    regs_n.reg16[regs_n.ir[2:0]] = val;
                end
            end
            else if (regs_n.m_is_m) begin
                rm_side_write(val);
                regs_n.skip_rni = regs_n.use_mem;
            end
            else begin
                reg_side_write(val);
                regs_n.skip_rni = 1'b0;
            end
        end
    endfunction

    function automatic logic [15:0] r_read();
        if (!regs_n.grp.g_modrm) begin
            return regs_n.sreg[regs_n.ir[4:3]];
        end
        return regs_n.m_is_m ? reg_side_read() : rm_side_read();
    endfunction

    function automatic void r_write(logic [15:0] val);
        if (!regs_n.grp.g_modrm) begin
            regs_n.sreg[regs_n.ir[4:3]] = val;
        end
        else if (regs_n.m_is_m) begin
            reg_side_write(val);
        end
        else begin
            rm_side_write(val);
        end
    endfunction

    // Decode ROM Contents
    initial begin
        $readmemh("pla.mem", pla_rom);
        $readmemh("xlat.mem", xlat_rom);
        $readmemh("group.mem", group_rom);
    end

    function automatic logic [8:0] pla_row(mp_t a);
        return {pla_rom[{a.ar, a.cr[3:2]}], a.cr[1:0]};
    endfunction

    // Microcode ROM: Block Memory Generator IP, single port ROM, 512 x 21, one cycle latency
    assign rom_addr = rst ? pla_row(REGS_RESET.mp) : regs_n.row;

    ucode_rom u_ucode_rom (
        .clka(clk),
        .ena(ce | rst),
        .addra(rom_addr),
        .douta(uc)
    );

    // ALU
    cpu8088_alu u_alu (
        .a(alu_a),
        .b(alu_b),
        .op(regs.alu_op),
        .word(regs.word),
        .carry_gate(regs.carry_gate),
        .g_incdec(regs.grp.g_incdec),
        .fin(regs.fstore),
        .r(alu_r),
        .fout(alu_fout)
    );

    // Test Port
    assign row_run = (regs.ld_state inside {LD_RUN, LD_RUN_NEXT}) && regs.eu_state == RUN
                     && !(uop_src == SRC_Q && e.qlen == '0);
`ifdef CPU_TESTPORT
    assign tp = tp_in;
    assign tp_out = '{
        reg16: regs.reg16,
        sreg: regs.sreg,
        flags: regs.flags,
        fc_ip: regs.fc_ip,
        eu_state: regs.eu_state,
        ld_state: regs.ld_state,
        row_run: row_run,
        row: regs.row
    };
`else
    assign tp = '0;
`endif

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

endmodule
