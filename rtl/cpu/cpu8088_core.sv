// Top of the 8088 CPU: connects the EU and the BIU.

module cpu8088_core import cpu8088_pkg::*; (
    input  logic       clk,
    input  logic       ce,        // One CPU cycle per pulse
    input  logic       rst,       // Synchronous, active high
    output cpu_bus_t   bus,       // Bus record of this cycle
    input  logic [7:0] bus_rdata, // Read data, used in the transfer cycle
    input  logic       bus_ready, // 0 inserts a wait state, sampled in T3 and Tw
    output qs_t        qs,        // Queue operation of the last cycle
    output logic       lock_n,
    output logic       bus_start, // A bus cycle starts next cycle
    input  logic       intr,      // Level, from the 8259
    input  logic       nmi,       // Rising edge
    input  logic       test_n     // Tie low, no 8087
`ifdef CPU_TESTPORT
    , input  tp_in_t   tp_in
    , output tp_eu_t   tp_eu
    , output tp_biu_t  tp_biu
`endif
);
    // EU and BIU Interface
    biu_early_t  e;
    biu_cmd_t    cmd;
    logic        eu_io_1st, eu_halt, lock, flag_if;
    logic [15:0] cs;

    cpu8088_eu u_eu (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .e(e),
        .cmd(cmd),
        .eu_io_1st(eu_io_1st),
        .eu_halt(eu_halt),
        .lock(lock),
        .flag_if(flag_if),
        .cs(cs),
        .bus_ready(bus_ready),
        .intr(intr),
        .nmi(nmi),
        .test_n(test_n)
`ifdef CPU_TESTPORT
        , .tp_in(tp_in)
        , .tp_out(tp_eu)
`endif
    );

    cpu8088_biu u_biu (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .bus_rdata(bus_rdata),
        .bus_ready(bus_ready),
        .e(e),
        .cmd(cmd),
        .eu_io_1st(eu_io_1st),
        .eu_halt(eu_halt),
        .lock(lock),
        .flag_if(flag_if),
        .cs(cs),
        .bus(bus),
        .qs(qs),
        .lock_n(lock_n),
        .bus_start(bus_start)
`ifdef CPU_TESTPORT
        , .tp_in(tp_in)
        , .tp_out(tp_biu)
`endif
    );

endmodule
