`timescale 1ps/1ps
// Self-checking test of the DDR3 adapter (rtl/mem/pcxt_mem_ddr3.sv). The testbench plays
// 8088 bus cycles at 4.77 MHz (one CPU cycle per six clocks of 28.636 MHz): reads with the
// address from T1, writes in T4, idle cycles, and floppy DMA reads that take the memory
// bus in the middle of a CPU read. It checks every byte read against a copy of the memory
// and counts reads that were not ready by the end of T3 (missed deadlines; the adapter
// then adds wait states).
//
// Two memories:
//   default   the behavioral MIG of mig_model.sv (random stalls and latencies)
//   REAL_MIG  the generated MIG (simulation variant, fast calibration) with a DDR3 memory
//             model, clocked as on the board (100 MHz system clock, 200 MHz reference).
//             The run also measures the controller's read latency (read command accepted
//             to last data beat) and the latency seen by the bus (T1 to data ready).
//
// Plusarg BUS_CYCLES=N sets the number of bus cycles; a progress line every 500.
module tb_mem_ddr3;
`ifdef REAL_MIG
    localparam int BUS_CYCLES_DEFAULT = 4000;
`else
    localparam int BUS_CYCLES_DEFAULT = 20000;
`endif
    localparam realtime CPU_CYCLE = 209_524; // ps
    localparam int BUCKET = 25_000;          // Latency histogram bucket, ps
    localparam int BUCKETS = 40;

    logic        clk, ce, rst, por;
    logic [2:0]  ce_cnt;
    logic [19:0] mem_addr;
    logic [7:0]  mem_wdata, ram_rdata;
    logic        ram_wr, ram_req, ram_ready, calib_done;
    logic [7:0]  shadow [1 << 20];

    int reads, writes, dma_reads, late, max_waits, errors, unchecked;

    // Latency measurement
    realtime t_cmd, t_t1;
    logic    bus_meas;
    int      mig_n, bus_n;
    realtime mig_min, mig_max, mig_sum, bus_max, bus_sum;
    int      mig_hist [BUCKETS];

    // DDR3 pins and controller clocks
    wire  [15:0] ddr3_dq;
    wire  [1:0]  ddr3_dqs_n, ddr3_dqs_p, ddr3_dm;
    wire  [12:0] ddr3_addr;
    wire  [2:0]  ddr3_ba;
    wire         ddr3_ras_n, ddr3_cas_n, ddr3_we_n, ddr3_reset_n;
    wire  [0:0]  ddr3_ck_p, ddr3_ck_n, ddr3_cke, ddr3_odt;
    logic        sys_clk, clk_ref, mig_rst;

    pcxt_mem_ddr3 u_dut (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .por(por),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .ram_wr(ram_wr),
        .ram_req(ram_req),
        .ram_rdata(ram_rdata),
        .ram_ready(ram_ready),
        .clk_ref_200(clk_ref),
        .mig_rst(mig_rst),
        .calib_done(calib_done),
        .sys_clk_p(sys_clk),
        .sys_clk_n(!sys_clk),
        .ddr3_dq(ddr3_dq),
        .ddr3_dqs_n(ddr3_dqs_n),
        .ddr3_dqs_p(ddr3_dqs_p),
        .ddr3_addr(ddr3_addr),
        .ddr3_ba(ddr3_ba),
        .ddr3_ras_n(ddr3_ras_n),
        .ddr3_cas_n(ddr3_cas_n),
        .ddr3_we_n(ddr3_we_n),
        .ddr3_reset_n(ddr3_reset_n),
        .ddr3_ck_p(ddr3_ck_p),
        .ddr3_ck_n(ddr3_ck_n),
        .ddr3_cke(ddr3_cke),
        .ddr3_dm(ddr3_dm),
        .ddr3_odt(ddr3_odt)
    );

`ifdef REAL_MIG
    ddr3_model u_ddr3 (
        .rst_n(ddr3_reset_n),
        .ck(ddr3_ck_p[0]),
        .ck_n(ddr3_ck_n[0]),
        .cke(ddr3_cke[0]),
        .cs_n(1'b0),
        .ras_n(ddr3_ras_n),
        .cas_n(ddr3_cas_n),
        .we_n(ddr3_we_n),
        .dm_tdqs(ddr3_dm),
        .ba(ddr3_ba),
        .addr(ddr3_addr),
        .dq(ddr3_dq),
        .dqs(ddr3_dqs_p),
        .dqs_n(ddr3_dqs_n),
        .tdqs_n(),
        .odt(ddr3_odt[0])
    );
`endif

    // Clocks: PC 28.636 MHz with ce in one clock of six, controller 100 MHz and 200 MHz
    initial begin
        clk = 1'b0;
        forever begin
            #17_460 clk = !clk;
        end
    end

    initial begin
        sys_clk = 1'b0;
        forever begin
            #5_000 sys_clk = !sys_clk;
        end
    end

    initial begin
        clk_ref = 1'b0;
        forever begin
            #2_500 clk_ref = !clk_ref;
        end
    end

    always @(posedge clk) begin
        ce_cnt <= (ce_cnt == 3'd5) ? 3'd0 : ce_cnt + 3'd1;
    end

    assign ce = ce_cnt == 3'd5;

    // Controller read latency: one read at a time, from the accepted command to the last beat
    always @(posedge u_dut.ui_clk) begin
        realtime l;
        int      b;
        if (u_dut.app_en && u_dut.app_rdy && u_dut.app_cmd == 3'b001) begin
            t_cmd = $realtime;
        end
        if (u_dut.app_rd_data_valid && u_dut.app_rd_data_end) begin
            l = $realtime - t_cmd;
            mig_n++;
            mig_sum += l;
            mig_min = (mig_n == 1 || l < mig_min) ? l : mig_min;
            mig_max = (l > mig_max) ? l : mig_max;
            b = int'(l) / BUCKET;
            mig_hist[(b < BUCKETS) ? b : BUCKETS - 1]++;
        end
    end

    // Bus latency of CPU reads: from the start of T1 to the first clock with the data
    always @(posedge clk) begin
        if (bus_meas && ram_ready) begin
            bus_meas = 1'b0;
            bus_n++;
            bus_sum += $realtime - t_t1;
            bus_max = ($realtime - t_t1 > bus_max) ? $realtime - t_t1 : bus_max;
        end
    end

    // Waits for the end of the current CPU cycle; signals change just after it
    task automatic next_cycle();
        do begin
            @(posedge clk);
        end while (!ce);
        #1_000;
    endtask

    // Waits in the transfer cycle until the read is ready, then checks the byte. Bytes the
    // test never wrote are only checked against the behavioral model's contents.
    task automatic transfer(input logic [19:0] a, output int waits);
        logic       r;
        logic [7:0] d;
        waits = 0;
        forever begin
            do begin
                @(posedge clk);
            end while (!ce);
            r = ram_ready;
            d = ram_rdata;
            #1_000;
            if (r) begin
                break;
            end
            waits++;
        end
        if ($isunknown(shadow[a])) begin
            unchecked++;
        end
        else if (d !== shadow[a]) begin
            errors++;
            if (errors <= 10) begin
                $display("ERROR at %0t: read %05h = %02h, expected %02h", $time, a, d, shadow[a]);
            end
        end
    endtask

    function automatic logic [19:0] pick_addr();
        // Half from a small window, to exercise the cache and write ordering
        return ($urandom % 2) ? 20'h12340 + 20'($urandom % 64) : 20'($urandom);
    endfunction

    task automatic read_cycle(input logic [19:0] a);
        int          waits, w2;
        logic [19:0] b;
        logic        dma;
        dma = $urandom % 20 == 0;
        mem_addr = a;
        ram_req = 1'b1;
        t_t1 = $realtime;
        bus_meas = !dma;
        next_cycle(); // T1
        if (dma) begin
            // Floppy DMA read takes the bus in S1 and transfers in S2
            b = pick_addr();
            mem_addr = b;
            next_cycle(); // S1
            transfer(b, w2); // S2
            dma_reads++;
            mem_addr = a;
        end
        next_cycle(); // T2
        transfer(a, waits); // T3 and Tw
        reads++;
        if (waits > 0) begin
            late++;
        end
        if (waits > max_waits) begin
            max_waits = waits;
        end
        ram_req = 1'b0;
        next_cycle(); // T4
    endtask

    task automatic write_cycle(input logic [19:0] a, input logic [7:0] d);
        mem_addr = a;
        ram_req = 1'b0;
        next_cycle(); // T1
        next_cycle(); // T2
        next_cycle(); // T3
        mem_wdata = d;
        ram_wr = 1'b1;
        next_cycle(); // T4: the write takes place at its end
        shadow[a] = d;
        ram_wr = 1'b0;
        writes++;
    endtask

    initial begin
        logic [19:0] a;
        int          bus_cycles;
        if (!$value$plusargs("BUS_CYCLES=%d", bus_cycles)) begin
            bus_cycles = BUS_CYCLES_DEFAULT;
        end
        ce_cnt = '0;
        rst = 1'b1;
        por = 1'b1;
        mig_rst = 1'b1;
        mem_addr = '0;
        mem_wdata = '0;
        ram_wr = 1'b0;
        ram_req = 1'b0;
        reads = 0;
        writes = 0;
        dma_reads = 0;
        late = 0;
        max_waits = 0;
        errors = 0;
        unchecked = 0;
        bus_meas = 1'b0;
        mig_n = 0;
        bus_n = 0;
        mig_sum = 0;
        mig_max = 0;
        mig_min = 0;
        bus_sum = 0;
        bus_max = 0;
        t_cmd = 0;
        t_t1 = 0;
        for (int i = 0; i < BUCKETS; i++) begin
            mig_hist[i] = 0;
        end
        #1_000;
        for (int i = 0; i < (1 << 20); i++) begin
`ifdef REAL_MIG
            shadow[i] = 'x;
`else
            shadow[i] = u_dut.u_mig.mem[i];
`endif
        end
        #200_000;
        mig_rst = 1'b0;
        repeat (20) @(posedge clk);
        por = 1'b0;
        wait (calib_done);
        $display("calibration done at %0t", $time);
        repeat (10) @(posedge clk);
        rst = 1'b0;
        next_cycle();

        for (int n = 0; n < bus_cycles; n++) begin
            if (n % 500 == 0 && n != 0) begin
                $display("%0t: %0d bus cycles, %0d reads, %0d late, controller latency max %0.1f ns",
                         $time, n, reads, late, mig_max / 1000.0);
            end
            a = pick_addr();
            if ($urandom % 10 < 3) begin
                write_cycle(a, 8'($urandom));
            end
            else begin
                read_cycle(a);
            end
            repeat ($urandom % 3) begin
                next_cycle(); // Idle cycles
            end
        end

        $display("reads %0d (DMA %0d), writes %0d, errors %0d, reads of unwritten bytes %0d",
                 reads, dma_reads, writes, errors, unchecked);
        $display("reads not ready at the end of T3: %0d, most wait states: %0d", late, max_waits);
        $display("controller read latency (command to last beat): min %0.1f ns, mean %0.1f ns, max %0.1f ns over %0d reads",
                 mig_min / 1000.0, mig_sum / 1000.0 / mig_n, mig_max / 1000.0, mig_n);
        $display("bus latency of CPU reads (T1 to data ready): mean %0.1f ns, max %0.1f ns; deadline %0.1f ns (end of T3)",
                 bus_sum / 1000.0 / bus_n, bus_max / 1000.0, 3.0 * CPU_CYCLE / 1000.0);
        $display("controller latency histogram:");
        for (int i = 0; i < BUCKETS; i++) begin
            if (mig_hist[i] != 0) begin
                $display("  %4d to %4d ns: %0d", i * BUCKET / 1000, (i + 1) * BUCKET / 1000, mig_hist[i]);
            end
        end
        // Late reads cost wait states but not correctness
        if (errors == 0) begin
            $display("PASS");
        end
        else begin
            $display("FAIL");
        end
        $finish;
    end

endmodule
