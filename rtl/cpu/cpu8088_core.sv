module cpu8088_core import cpu8088_pkg::*; (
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
    input  logic       test_n     // -TEST pin; tie 0 (no 8087)
`ifdef CPU_TESTPORT
  , cpu_testport_if.cpu tp         // simulation only: state load and readback (chapter 9)
`endif
);
endmodule
