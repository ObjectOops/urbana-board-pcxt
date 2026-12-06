`timescale 1ns/1ps
// SingleStepTests testbench for the 8088 core, driven through XSI by run_moo.cpp.
// The testbench owns the clock, a 1 MB memory, and the per-cycle and final
// comparisons. The driver loads one test through the command port, starts it, waits
// for done, and reads results back. Commands take no simulation time, except RUN.
module tb_cpu8088 import cpu8088_pkg::*; (
    input  logic        cmd_stb,   // Every change executes one command
    input  logic [3:0]  cmd_op,
    input  logic [19:0] cmd_addr,
    input  logic [63:0] cmd_data,
    input  logic        vcd_en,    // Dump cpu8088.vcd during RUN, for a single test
    output logic        done,
    output logic        pass,
    output logic [7:0]  fail_field,
    output logic [15:0] fail_index,
    output logic [15:0] ncycles,   // Recorded cycles
    output logic [63:0] rd_data    // Result of OP_READ
);
    // Command Port, keep in step with run_moo.cpp
    typedef enum logic [3:0] {
        OP_NOP,
        OP_CLEAR,   // Forget the last test and zero the memory it touched
        OP_MEM,     // Memory byte, mem[addr] = data
        OP_REG,     // Initial register addr (MOO order) = data
        OP_QUEUE,   // Append data to the initial queue
        OP_FETCHES, // Code fetches that read memory, later ones read 90h
        OP_NBYTES,  // Instruction length, prefixes included
        OP_EXPCYC,  // Expected cycle record addr = data
        OP_EXPREG,  // Expected final register addr (MOO order) = data
        OP_EXPMEM,  // Expected final memory byte at addr = data
        OP_RUN,     // Run the test, then set done
        OP_READ     // Read a result, rd_data = result item addr, see read_item
    } op_t;

    typedef enum logic [7:0] { // First failure, keep in step with run_moo.cpp
        F_NONE, F_TSTATE, F_ALE, F_STATUS, F_SEG, F_MEM, F_IO, F_ADDR, F_DATA,
        F_QS, F_QBYTE, F_COUNT, F_REG, F_RAM, F_TIMEOUT
    } fail_t;

    // One bus cycle in MOO encoding, 54 bits, packed the same way by run_moo.cpp
    typedef struct packed {
        logic [7:0]  qbyte;
        logic [1:0]  qop;
        logic [2:0]  tstate;
        logic [2:0]  status; // MOO bus status
        logic [7:0]  data;
        logic [2:0]  io;     // R A W
        logic [2:0]  mem;    // R A W
        logic [2:0]  seg;    // 4 = not valid
        logic        ale;
        logic [19:0] addr;
    } cyc_t;

    // Internal state per recorded cycle, 25 bits. row is the microinstruction run in
    // the cycle, the other fields are the values at the end of the cycle.
    typedef struct packed {
        eu_state_t  eu_state;
        ld_state_t  ld_state;
        logic       row_run;
        logic [8:0] row;
        logic [2:0] qlen;
        logic       q_pfull, pf_en, eu_req;
        bus_type_t  bus_type;
    } dbg_t;

    localparam int MAX_CYC = 8192;   // Longest suite test is about 3800 cycles
    localparam int MAX_RUN = 20000;  // Timeout in cycles
    localparam int MAX_MEM = 4096;   // Memory bytes per test
    localparam int REG_IP = 12;
    localparam int REG_FLAGS = 13;

    // MOO register order: ax bx cx dx cs ss ds es sp bp si di ip flags
    localparam tp_sel_t MOO_SEL [14] = '{
        TP_REG16, TP_REG16, TP_REG16, TP_REG16, TP_SREG, TP_SREG, TP_SREG, TP_SREG,
        TP_REG16, TP_REG16, TP_REG16, TP_REG16, TP_PC, TP_FLAGS
    };
    localparam logic [2:0] MOO_IDX [14] = '{0, 3, 1, 2, 1, 2, 3, 0, 4, 5, 6, 7, 0, 0};

    // Test Data
    logic [15:0] init_reg [14];
    logic [7:0]  init_queue [4];
    int          nqueue, fetch_left, nbytes;
    cyc_t        exp_cyc [MAX_CYC];
    int          nexp;
    logic [15:0] exp_reg [14];
    logic [19:0] exp_mem_addr [MAX_MEM];
    logic [7:0]  exp_mem_val [MAX_MEM];
    int          nexp_mem;
    cyc_t        act_cyc [MAX_CYC];
    dbg_t        act_dbg [MAX_CYC];

    // Memory and the addresses to zero before the next test
    logic [7:0]  mem [1 << 20];
    logic [19:0] touched [MAX_MEM];
    int          ntouched;

    // DUT
    logic       clk, rst;
    tp_in_t     tp_in;
    tp_eu_t     tp_eu;
    tp_biu_t    tp_biu;
    cpu_bus_t   bus;
    logic [7:0] bus_rdata;
    qs_t        qs;
    logic       lock_n;

    // Pins
    logic       ale, s43_valid, mrdc, amwc, mwtc, iorc, aiowc, iowc, inta, xfer;
    bus_type_t  status;
    logic [1:0] s43;
    logic [7:0] data;

    cpu8088_core u_core (
        .clk(clk),
        .ce(1'b1),
        .rst(rst),
        .bus(bus),
        .bus_rdata(bus_rdata),
        .bus_ready(1'b1),
        .qs(qs),
        .lock_n(lock_n),
        .intr(1'b0),
        .nmi(1'b0),
        .test_n(1'b0),
        .tp_in(tp_in),
        .tp_eu(tp_eu),
        .tp_biu(tp_biu)
    );

    cpu8088_pins u_pins (
        .bus(bus),
        .bus_rdata(bus_rdata),
        .bus_ready(1'b1),
        .ale(ale),
        .status(status),
        .s43(s43),
        .s43_valid(s43_valid),
        .mrdc(mrdc),
        .amwc(amwc),
        .mwtc(mwtc),
        .iorc(iorc),
        .aiowc(aiowc),
        .iowc(iowc),
        .inta(inta),
        .xfer(xfer),
        .data(data)
    );

    // Bus Responder: IN and INTA read FFh, code past the test's bytes reads 90h (NOP)
    always_comb begin
        unique case (bus.ctype)
            CODE: begin
                bus_rdata = (fetch_left > 0) ? mem[bus.addr] : 8'h90;
            end
            MEMR: begin
                bus_rdata = mem[bus.addr];
            end
            default: begin
                bus_rdata = 8'hFF;
            end
        endcase
    end

    initial begin
        clk = 1'b0;
        rst = 1'b0;
        tp_in = '0;
        done = 1'b0;
        pass = 1'b0;
        fail_field = F_NONE;
        fail_index = '0;
        ncycles = '0;
        rd_data = '0;
        nqueue = 0;
        fetch_left = 0;
        nbytes = 0;
        nexp = 0;
        nexp_mem = 0;
        ntouched = 0;
        for (int i = 0; i < (1 << 20); i++) begin
            mem[i] = '0;
        end
    end

    // Command Execution
    always @(cmd_stb) begin
        unique case (op_t'(cmd_op))
            OP_CLEAR: begin
                for (int i = 0; i < ntouched; i++) begin
                    mem[touched[i]] = '0;
                end
                ntouched = 0;
                nqueue = 0;
                nexp = 0;
                nexp_mem = 0;
                done = 1'b0;
            end
            OP_MEM: begin
                write_mem(cmd_addr, cmd_data[7:0]);
            end
            OP_REG: begin
                init_reg[cmd_addr[3:0]] = cmd_data[15:0];
            end
            OP_QUEUE: begin
                init_queue[nqueue[1:0]] = cmd_data[7:0];
                nqueue++;
            end
            OP_FETCHES: begin
                fetch_left = int'(cmd_data[15:0]);
            end
            OP_NBYTES: begin
                nbytes = int'(cmd_data[15:0]);
            end
            OP_EXPCYC: begin
                exp_cyc[cmd_addr[12:0]] = cyc_t'(cmd_data[53:0]);
                nexp = int'(cmd_addr[12:0]) + 1;
            end
            OP_EXPREG: begin
                exp_reg[cmd_addr[3:0]] = cmd_data[15:0];
            end
            OP_EXPMEM: begin
                exp_mem_addr[nexp_mem] = cmd_addr;
                exp_mem_val[nexp_mem] = cmd_data[7:0];
                nexp_mem++;
            end
            OP_RUN: begin
                run_test();
            end
            OP_READ: begin
                rd_data = read_item(cmd_addr);
            end
            default: begin
            end
        endcase
    end

    // One Test: reset, load the state with the CPU held, run, and compare
    task automatic run_test();
        int   k, bytes_read;
        logic started, finished;
        cyc_t act;

        done = 1'b0;
        pass = 1'b0;
        fail_field = F_NONE;
        fail_index = '0;
        if (vcd_en) begin
            $dumpfile("cpu8088.vcd");
            $dumpvars(0, u_core);
        end

        rst = 1'b1;
        clock();
        rst = 1'b0;

        // IP is loaded as PC = IP + queue length, after the queue bytes.
        tp_in.hold = 1'b1;
        tp_in.we = 1'b1;
        for (int i = 0; i < 14; i++) begin
            if (i != REG_IP) begin
                tp_in.sel = MOO_SEL[i];
                tp_in.idx = MOO_IDX[i];
                tp_in.wdata = init_reg[i];
                clock();
            end
        end
        for (int i = 0; i < nqueue; i++) begin
            tp_in.sel = TP_QUEUE;
            tp_in.wdata = {8'h00, init_queue[i]};
            clock();
        end
        tp_in.sel = TP_PC;
        tp_in.wdata = init_reg[REG_IP] + 16'(nqueue);
        clock();
        tp_in = '0;

        // Recording starts at the first FIRST queue status and ends at the FIRST
        // status after all instruction bytes were read. That last cycle still runs
        // but is not recorded.
        k = 0;
        bytes_read = 0;
        started = 1'b0;
        finished = 1'b0;
        for (int c = 0; c < MAX_RUN && !finished; c++) begin
            #4;
            if (qs == QS_FIRST && bytes_read >= nbytes) begin
                finished = 1'b1;
            end
            else begin
                if (qs == QS_FIRST) begin
                    started = 1'b1;
                end
                if (started) begin
                    act = sample_cycle();
                    if (k < MAX_CYC) begin
                        act_cyc[k] = act;
                        act_dbg[k].row_run = tp_eu.row_run;
                        act_dbg[k].row = tp_eu.row;
                    end
                    if (fail_field == F_NONE && k < nexp) begin
                        compare_cycle(k, act);
                    end
                    k++;
                end
                if (qs inside {QS_FIRST, QS_SUBS}) begin
                    bytes_read++;
                end
            end
            bus_edge();
            clk = 1'b1;
            #1;
            if (started && !finished && k <= MAX_CYC) begin
                sample_dbg(k - 1);
            end
            clk = 1'b0;
        end
        ncycles = 16'(k);

        if (!finished) begin
            fail(F_TIMEOUT, k);
        end
        if (fail_field == F_NONE && k != nexp) begin
            fail(F_COUNT, k);
        end
        for (int i = 0; i < 14; i++) begin
            if (fail_field == F_NONE && final_reg(i) != exp_reg[i]) begin
                fail(F_REG, i);
            end
        end
        for (int i = 0; i < nexp_mem; i++) begin
            if (fail_field == F_NONE && mem[exp_mem_addr[i]] != exp_mem_val[i]) begin
                fail(F_RAM, i);
            end
        end
        pass = (fail_field == F_NONE);

        if (vcd_en) begin
            $dumpflush;
            $dumpoff;
        end
        done = 1'b1;
    endtask

    // One clock cycle while the test is loaded
    task automatic clock();
        #4;
        clk = 1'b1;
        #1;
        clk = 1'b0;
    endtask

    // Memory write and code fetch count, at the end of the transfer cycle
    task automatic bus_edge();
        if (xfer && bus.ctype == MEMW) begin
            write_mem(bus.addr, bus.wdata);
        end
        if (xfer && bus.ctype == CODE && fetch_left > 0) begin
            fetch_left--;
        end
    endtask

    task automatic write_mem(logic [19:0] a, logic [7:0] b);
        mem[a] = b;
        if (ntouched < MAX_MEM) begin
            touched[ntouched] = a;
            ntouched++;
        end
    endtask

    task automatic fail(fail_t f, int idx);
        fail_field = f;
        fail_index = 16'(idx);
    endtask

    function automatic cyc_t sample_cycle();
        cyc_t r;
        r.addr = bus.addr;
        r.ale = ale;
        r.seg = s43_valid ? {1'b0, s43} : 3'd4;
        r.mem = {mrdc, amwc, mwtc};
        r.io = {iorc, aiowc, iowc};
        r.data = data;
        r.status = moo_status(status);
        r.tstate = 3'(bus.tstate); // TW = 5 in both encodings
        r.qop = qs;
        r.qbyte = tp_biu.qbyte;
        return r;
    endfunction

    task automatic sample_dbg(int k);
        act_dbg[k].eu_state = tp_eu.eu_state;
        act_dbg[k].ld_state = tp_eu.ld_state;
        act_dbg[k].qlen = tp_biu.qlen;
        act_dbg[k].q_pfull = tp_biu.q_pfull;
        act_dbg[k].pf_en = tp_biu.pf_en;
        act_dbg[k].eu_req = tp_biu.eu_req;
        act_dbg[k].bus_type = tp_biu.bus_type;
    endtask

    // Address only on ALE cycles, data only in a T3 or Tw with a read or advanced
    // write strobe, the queue byte only with a FIRST or SUBS status
    task automatic compare_cycle(int k, cyc_t act);
        cyc_t x;
        x = exp_cyc[k];
        if (x.tstate != act.tstate) begin
            fail(F_TSTATE, k);
        end
        else if (x.ale != act.ale) begin
            fail(F_ALE, k);
        end
        else if (x.status != act.status) begin
            fail(F_STATUS, k);
        end
        else if (x.seg != act.seg) begin
            fail(F_SEG, k);
        end
        else if (x.mem != act.mem) begin
            fail(F_MEM, k);
        end
        else if (x.io != act.io) begin
            fail(F_IO, k);
        end
        else if (x.ale && act.ale && x.addr != act.addr) begin
            fail(F_ADDR, k);
        end
        else if (x.tstate inside {3'd3, 3'd5} && (x.mem[2:1] != '0 || x.io[2:1] != '0)
                 && x.data != act.data) begin
            fail(F_DATA, k);
        end
        else if (x.qop != act.qop) begin
            fail(F_QS, k);
        end
        else if (x.qop inside {QS_FIRST, QS_SUBS} && x.qbyte != act.qbyte) begin
            fail(F_QBYTE, k);
        end
    endtask

    // Final register in MOO order. IP is the IP of the opcode that ended the test.
    function automatic logic [15:0] final_reg(int i);
        if (i == REG_IP) begin
            return tp_eu.fc_ip;
        end
        if (i == REG_FLAGS) begin
            return flags16(tp_eu.flags);
        end
        if (MOO_SEL[i] == TP_SREG) begin
            return tp_eu.sreg[MOO_IDX[i][1:0]];
        end
        return tp_eu.reg16[MOO_IDX[i]];
    endfunction

    // Result items: 0kkkk recorded cycle k, 1kkkk its debug fields, 2000r final
    // register r, 3iiii final memory byte at expected address i
    function automatic logic [63:0] read_item(logic [19:0] a);
        unique case (a[19:16])
            4'h0: begin
                return 64'(act_cyc[a[12:0]]);
            end
            4'h1: begin
                return 64'(act_dbg[a[12:0]]);
            end
            4'h2: begin
                return 64'(final_reg(int'(a[3:0])));
            end
            4'h3: begin
                return 64'(mem[exp_mem_addr[a[11:0]]]);
            end
            default: begin
                return '0;
            end
        endcase
    endfunction

    function automatic logic [2:0] moo_status(bus_type_t s);
        unique case (s)
            INTA: begin
                return 3'd0;
            end
            IOR: begin
                return 3'd1;
            end
            IOW: begin
                return 3'd2;
            end
            MEMR: begin
                return 3'd3;
            end
            MEMW: begin
                return 3'd4;
            end
            HALT: begin
                return 3'd5;
            end
            CODE: begin
                return 3'd6;
            end
            default: begin
                return 3'd7;
            end
        endcase
    endfunction

endmodule
