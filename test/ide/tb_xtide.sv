`timescale 1ns/1ps
// Directed test of the XT-IDE controller (rtl/periph/xtide.sv). The testbench is the host
// (port reads and writes as the bus delivers them) and the MicroBlaze (mailbox answers and
// the buffer's port A). Sequence: task file and status reads, a read command with two
// sectors (the MicroBlaze fills the buffer twice, the host reads 512 bytes through ports 0
// and 1 each time), a write command with one sector (the host writes, the MicroBlaze checks
// the buffer), the absent slave (status 00h), and the disabled controller reading FFh.
module tb_xtide import periph_pkg::*; ();
    logic        clk, ce, rst, enable, cs;
    io_req_t     io;
    logic [7:0]  rdata;
    logic        req, busy, req_kind, resp_host_writes;
    logic [55:0] req_taskfile;
    logic [7:0]  resp_status, resp_error;
    logic        buf_en, buf_we;
    logic [8:0]  buf_addr;
    logic [7:0]  buf_wdata, buf_rdata;
    int          errors;

    xtide u_dut (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .enable(enable),
        .cs(cs),
        .io(io),
        .rdata(rdata),
        .req(req),
        .busy(busy),
        .req_kind(req_kind),
        .req_taskfile(req_taskfile),
        .resp_status(resp_status),
        .resp_error(resp_error),
        .resp_host_writes(resp_host_writes),
        .buf_clk(clk),
        .buf_en(buf_en),
        .buf_we(buf_we),
        .buf_addr(buf_addr),
        .buf_wdata(buf_wdata),
        .buf_rdata(buf_rdata)
    );

    initial begin
        clk = 1'b0;
        forever begin
            #5 clk = !clk;
        end
    end

    // One CPU cycle per clock
    assign ce = 1'b1;

    task automatic check(input string what, input logic [7:0] got, input logic [7:0] want);
        if (got !== want) begin
            errors++;
            $display("ERROR %s: %02h, expected %02h", what, got, want);
        end
    endtask

    // Host port access: a read returns the data of its cycle, a write takes effect at the
    // end of its cycle
    task automatic port_rd(input logic [3:0] a, output logic [7:0] d);
        cs = 1'b1;
        io = '{addr: a, rd: 1'b1, wr: 1'b0, wdata: 8'h00};
        #1;
        d = rdata;
        @(posedge clk);
        #1;
        cs = 1'b0;
        io = '0;
        repeat (3) @(posedge clk);
        #1;
    endtask

    task automatic port_wr(input logic [3:0] a, input logic [7:0] d);
        cs = 1'b1;
        io = '{addr: a, rd: 1'b0, wr: 1'b1, wdata: d};
        @(posedge clk);
        #1;
        cs = 1'b0;
        io = '0;
        repeat (3) @(posedge clk);
        #1;
    endtask

    // Mailbox: busy rises at the clock edge that takes a request, as in mailbox_cdc, and
    // falls when the MicroBlaze answers
    always @(posedge clk) begin
        if (req) begin
            busy <= 1'b1;
        end
    end

    // MicroBlaze: wait for a request
    task automatic mb_wait(input logic kind);
        int n;
        n = 0;
        while (!busy) begin
            @(posedge clk);
            #1;
            n++;
            if (n == 10000) begin
                $display("ERROR: no request");
                $display("FAIL");
                $finish;
            end
        end
        check("request kind", 8'(req_kind), 8'(kind));
    endtask

    task automatic mb_answer(input logic [7:0] st, input logic host_writes);
        resp_status = st;
        resp_error = 8'h00;
        resp_host_writes = host_writes;
        repeat (5) @(posedge clk);
        #1;
        busy = 1'b0;
        repeat (3) @(posedge clk);
        #1;
    endtask

    task automatic mb_fill(input int seed);
        for (int i = 0; i < 512; i++) begin
            buf_en = 1'b1;
            buf_we = 1'b1;
            buf_addr = 9'(i);
            buf_wdata = 8'(i * 7 + seed);
            @(posedge clk);
            #1;
        end
        buf_en = 1'b0;
        buf_we = 1'b0;
    endtask

    task automatic mb_check(input int seed);
        for (int i = 0; i < 512; i++) begin
            buf_en = 1'b1;
            buf_addr = 9'(i);
            @(posedge clk);
            #1;
            check($sformatf("buffer byte %0d", i), buf_rdata, 8'(i * 3 + seed));
        end
        buf_en = 1'b0;
    endtask

    initial begin
        logic [7:0] d;
        errors = 0;
        rst = 1'b1;
        enable = 1'b1;
        cs = 1'b0;
        io = '0;
        busy = 1'b0;
        resp_status = 8'h00;
        resp_error = 8'h00;
        resp_host_writes = 1'b0;
        buf_en = 1'b0;
        buf_we = 1'b0;
        buf_addr = '0;
        buf_wdata = '0;
        repeat (4) @(posedge clk);
        #1;
        rst = 1'b0;

        // Task file and status
        port_rd(4'hE, d);
        check("status after reset", d, 8'h50);
        port_wr(4'h2, 8'h02);   // Sector count
        port_wr(4'hA, 8'h11);   // Sector number
        port_wr(4'h4, 8'h22);   // Cylinder low
        port_wr(4'hC, 8'h33);   // Cylinder high
        port_wr(4'h6, 8'hE0);   // Drive and head (LBA, master)
        port_wr(4'h8, 8'h01);   // Features
        port_rd(4'h4, d);
        check("cylinder low", d, 8'h22);

        // Read two sectors
        port_wr(4'hE, 8'h20);
        port_rd(4'hE, d);
        check("status busy", d, 8'h80);
        mb_wait(1'b0);
        check("command", req_taskfile[55:48], 8'h20);
        check("count", req_taskfile[15:8], 8'h02);
        check("features", req_taskfile[7:0], 8'h01);
        check("drive and head", req_taskfile[47:40], 8'hE0);
        for (int s = 0; s < 2; s++) begin
            mb_fill(s);
            mb_answer(8'h58, 1'b0);
            port_rd(4'hE, d);
            check("status DRQ", d, 8'h58);
            for (int i = 0; i < 512; i++) begin
                port_rd((i % 2 == 0) ? 4'h0 : 4'h1, d);
                check($sformatf("sector %0d byte %0d", s, i), d, 8'(i * 7 + s));
            end
            mb_wait(1'b1);
        end
        mb_answer(8'h50, 1'b0);
        port_rd(4'hE, d);
        check("status after the read", d, 8'h50);

        // Write one sector
        port_wr(4'h2, 8'h01);
        port_wr(4'hE, 8'h30);
        mb_wait(1'b0);
        mb_answer(8'h58, 1'b1);
        for (int i = 0; i < 512; i++) begin
            port_wr((i % 2 == 0) ? 4'h0 : 4'h1, 8'(i * 3 + 5));
        end
        mb_wait(1'b1);
        mb_check(5);
        mb_answer(8'h50, 1'b0);
        port_rd(4'hE, d);
        check("status after the write", d, 8'h50);

        // Absent slave: status 00h, commands ignored, the master unchanged
        port_wr(4'h6, 8'hF0);
        port_rd(4'hE, d);
        check("slave status", d, 8'h00);
        port_wr(4'hE, 8'hEC);
        repeat (100) @(posedge clk);
        #1;
        check("no request for the slave", 8'(busy), 8'h00);
        port_wr(4'h6, 8'hE0);
        port_rd(4'hE, d);
        check("master status", d, 8'h50);

        // Disabled: no controller
        enable = 1'b0;
        port_rd(4'hE, d);
        check("disabled status", d, 8'hFF);

        if (errors == 0) begin
            $display("PASS");
        end
        else begin
            $display("FAIL: %0d errors", errors);
        end
        $finish;
    end

endmodule
