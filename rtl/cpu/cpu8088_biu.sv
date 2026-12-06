// Bus interface unit of the 8088:
// Early phases run before the EU and its late phases after it, 
// so that each cycle sees the EU's commands in the right order.

module cpu8088_biu import cpu8088_pkg::*; (
    input  logic        clk, ce, rst,
    input  logic [7:0]  bus_rdata,
    input  logic        bus_ready,
    output biu_early_t  e,         // State after the early phases
    input  biu_cmd_t    cmd,       // EU commands, applied before the late phases
    input  logic        eu_io_1st, // EU register decodes, valid at the start of the cycle
    input  logic        eu_halt,
    input  logic        lock,
    input  logic        flag_if,
    input  logic [15:0] cs,        // CS after the EU's moves, for code fetch addresses
    output cpu_bus_t    bus,
    output qs_t         qs,        // Queue operation of the last cycle
    output logic        lock_n,
    output logic        bus_start  // A bus cycle starts next cycle: S2 to S0 leave passive now
`ifdef CPU_TESTPORT
    , input  tp_in_t    tp_in
    , output tp_biu_t   tp_out
`endif
);
    // Registers
    typedef struct packed {
        // Bus Cycle
        tstate_t         tstate;
        bus_type_t       bus_type;  // In Ti and T4: request for the next cycle, PASV = none
        bus_type_t       last_type; // Type of the last completed transfer
        bus_seg_t        bus_seg;
        logic [19:0]     bus_addr;
        logic [1:0]      s43;       // S4 and S3 code, from T2 to T4
        logic [7:0]      wdata, rdata_q;
        logic            inta_lock; // LOCK from the first to the second INTA cycle

        // Prefetch Policy
        logic            eu_req;    // The EU waits for the bus
        logic            pf_en;     // Prefetch enabled
        logic            q_pfull;   // Queue policy full, blocks code fetches
        logic            t4_d1, t4_d2;
        logic            popped;    // A byte was popped last cycle

        // Queue, a ring of four bytes
        logic [3:0][7:0] queue;
        logic [1:0]      q_head;
        logic [2:0]      qlen;
        logic [15:0]     pc;        // Address of the next code fetch
        qs_t             qs_out;
        logic [7:0]      qbyte_out;
    } regs_t;

    // Reset values: all zero, then the named fields. A packed struct may be cleared as
    // a whole, but an assignment pattern cannot give its enum members a plain '0.
    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.tstate = TI;
        r.bus_type = PASV;
        r.last_type = PASV;
        r.bus_seg = CS;
        r.s43 = 2'b10;
        r.pf_en = 1'b1;
        r.qs_out = QS_NONE;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    // Register Stores and Working Copies
    regs_t   regs;
    regs_t   regs_e;   // After the early phases
    regs_t   regs_n;   // After the late phases
    tstate_t tstate_e; // Next T-state after the T-state actions
    tstate_t tstate_n; // Next T-state after a bus cycle start

    // Per-Cycle Queue Report
    qs_t        qs_rec;
    logic [7:0] qbyte_rec;
    logic       pop_now, flush_now;

    // Test Port, all zero when the test port is absent
    tp_in_t tp;

    // Early Phases: T-State Actions and Queue Policy Release
    always_comb begin
        regs_e = regs;
        tstate_e = regs_e.tstate;

        if (!tp.hold) begin
            unique case (regs_e.tstate)
                T1: begin
                    tstate_e = T2;
                end
                T2: begin
                    regs_e.s43 = s43_code(regs_e.bus_seg);
                    if (regs_e.bus_type == INTA) begin
                        regs_e.inta_lock = eu_io_1st;
                    end
                    tstate_e = T3;
                end
                T3, TW: begin
                    // This fetch fills the queue, so block the next one.
                    if (regs_e.tstate == T3 && regs_e.bus_type == CODE && regs_e.qlen == 3'd3
                        && !regs_e.popped) begin
                        regs_e.q_pfull = 1'b1;
                    end
                    if (!bus_ready) begin
                        tstate_e = TW;
                    end
                    else begin // Transfer
                        regs_e.rdata_q = (regs_e.bus_type inside {MEMW, IOW}) ? regs_e.wdata : bus_rdata;
                        regs_e.last_type = regs_e.bus_type;
                        regs_e.bus_type = PASV;
                        tstate_e = T4;
                    end
                end
                T4: begin
                    tstate_e = TI;
                end
                default: begin // Ti stays
                end
            endcase

            // Release the block once the bus is idle and there is room, but not in the
            // Ti right after the T4 of the fetch that filled the queue.
            if (regs_e.tstate == TI && regs_e.qlen < 3'd4
                && (regs_e.qlen < 3'd3 || regs_e.last_type != CODE || !regs_e.t4_d1)) begin
                regs_e.q_pfull = 1'b0;
            end
        end

        e = '{
            tstate: regs_e.tstate,
            bus_type: regs_e.bus_type,
            last_type: regs_e.last_type,
            rdata_q: regs_e.rdata_q,
            qlen: regs_e.qlen,
            q_front: regs_e.queue[regs_e.q_head],
            pc: regs_e.pc,
            q_pfull: regs_e.q_pfull,
            pf_en: regs_e.pf_en,
            eu_req: regs_e.eu_req,
            t4_d1: regs_e.t4_d1,
            t4_d2: regs_e.t4_d2,
            can_prefetch: can_prefetch(regs_e)
        };
    end

    // Bus Outputs
    // Every field is a start-of-cycle value, so the bus record is stable for the whole cycle.
    always_comb begin
        bus.tstate = regs.tstate;
        unique case (regs.tstate)
            T1, T2, T3, TW: begin
                bus.ctype = regs.bus_type;
            end
            T4: begin
                bus.ctype = regs.last_type;
            end
            default: begin
                bus.ctype = PASV;
            end
        endcase
        bus.ale = (regs.tstate == T1);
        bus.addr = regs.bus_addr;
        bus.s43 = (regs.tstate == T2) ? s43_code(regs.bus_seg) : regs.s43;
        bus.s5_if = flag_if;
        bus.wdata = regs.wdata;
        bus.halt = eu_halt;
    end

    // Pins driven straight from registers
    assign qs = regs.qs_out;
    assign lock_n = ~(lock | regs.inta_lock);

    // Late Phases: EU Commands, Queue Push, Bus Cycle Start, Prefetch Decision, and Cycle End
    always_comb begin
        regs_n = regs_e;
        tstate_n = tstate_e;
        qs_rec = QS_NONE;
        qbyte_rec = '0;
        pop_now = 1'b0;
        flush_now = 1'b0;

        if (tp.hold) begin
            test_port_write();
        end
        else begin
            apply_commands();
            queue_push();
            bus_cycle_start();
            prefetch_decision();
            cycle_end();
        end
        bus_start = (tstate_n == T1);
    end

    function automatic void apply_commands();
        if (cmd.pop) begin
            qs_rec = cmd.pop_qs;
            qbyte_rec = regs_n.queue[regs_n.q_head];
            pop_now = 1'b1;
            regs_n.q_head = regs_n.q_head + 2'd1;
            regs_n.qlen = regs_n.qlen - 3'd1;
        end
        if (cmd.flush) begin
            regs_n.qlen = '0;
            qs_rec = QS_FLUSH;
            qbyte_rec = '0;
            flush_now = 1'b1;
        end
        if (cmd.corr) begin // Point PC back at the first unused queue byte
            regs_n.pc = regs_n.pc - 16'(regs_n.qlen);
            regs_n.qlen = '0;
        end
        if (cmd.pc_we) begin
            regs_n.pc = cmd.pc_wdata;
        end
        if (cmd.pf_off) begin
            regs_n.pf_en = 1'b0;
        end
        if (cmd.cancel) begin
            regs_n.bus_type = PASV;
        end
        if (cmd.req_set) begin
            regs_n.eu_req = 1'b1;
        end
        if (cmd.req_clr) begin
            regs_n.eu_req = 1'b0;
        end
        if (cmd.start) begin
            regs_n.bus_type = cmd.btype;
            regs_n.bus_seg = cmd.seg;
            regs_n.bus_addr = cmd.addr;
        end
        if (cmd.wdata_we) begin
            regs_n.wdata = cmd.wdata;
        end
    endfunction

    function automatic void queue_push();
        if (regs_n.tstate == T4 && regs_n.last_type == CODE) begin
            push(regs_n.rdata_q);
            regs_n.pc = regs_n.pc + 16'd1;
        end
    endfunction

    // A code fetch takes its address now, so that it uses the latest PC and CS.
    function automatic void bus_cycle_start();
        if (regs_n.tstate inside {T4, TI} && regs_n.bus_type != PASV) begin
            tstate_n = T1;
            if (regs_n.bus_type == CODE) begin
                regs_n.bus_addr = {cs, 4'h0} + {4'h0, regs_n.pc};
            end
        end
    endfunction

    function automatic void prefetch_decision();
        if (can_prefetch(regs_n)) begin
            regs_n.bus_type = CODE;
            regs_n.bus_seg = CS;
        end
    endfunction

    // A flush enables prefetch only here, so its first fetch is decided next cycle.
    function automatic void cycle_end();
        if (flush_now) begin
            regs_n.pf_en = 1'b1;
        end
        regs_n.t4_d2 = regs_n.t4_d1;
        regs_n.t4_d1 = (regs_n.tstate == T4);
        regs_n.popped = pop_now;
        regs_n.qs_out = qs_rec;
        regs_n.qbyte_out = qbyte_rec;
        regs_n.tstate = tstate_n;
    endfunction

    // Test Port Writes, only while the CPU is held
    function automatic void test_port_write();
        if (tp.we) begin
            unique case (tp.sel)
                TP_PC: begin
                    regs_n.pc = tp.wdata;
                end
                TP_QUEUE: begin
                    push(tp.wdata[7:0]);
                    regs_n.q_pfull = (regs_n.qlen == 3'd4);
                end
                default: begin // Registers of the EU
                end
            endcase
        end
    endfunction

    function automatic void push(logic [7:0] b);
        regs_n.queue[regs_n.q_head + regs_n.qlen[1:0]] = b;
        regs_n.qlen = regs_n.qlen + 3'd1;
    endfunction

    function automatic logic can_prefetch(regs_t r);
        return r.pf_en && !r.eu_req && r.bus_type == PASV && r.tstate != T4 && !r.q_pfull;
    endfunction

    function automatic logic [1:0] s43_code(bus_seg_t seg);
        unique case (seg)
            ES: begin
                return 2'b00;
            end
            SS: begin
                return 2'b01;
            end
            DS: begin
                return 2'b11;
            end
            default: begin // CS or none
                return 2'b10;
            end
        endcase
    endfunction

`ifdef CPU_TESTPORT
    assign tp = tp_in;
    assign tp_out = '{
        qbyte: regs.qbyte_out,
        qlen: regs.qlen,
        q_pfull: regs.q_pfull,
        pf_en: regs.pf_en,
        eu_req: regs.eu_req,
        bus_type: regs.bus_type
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
