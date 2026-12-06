// Simulation only: the 8088 maximum mode pins and the 8288 bus controller outputs, as
// recorded by the SingleStepTests suite. It only re-encodes the core's bus record.
// Strobes are active high here. The real pins are active low.
module cpu8088_pins import cpu8088_pkg::*; (
    input  cpu_bus_t    bus,
    input  logic [7:0]  bus_rdata,
    input  logic        bus_ready,
    output logic        ale,
    output bus_type_t   status,    // S2 to S0
    output logic [1:0]  s43,
    output logic        s43_valid, // S4 and S3 are not valid in Ti and T1
    output logic        mrdc, amwc, mwtc,
    output logic        iorc, aiowc, iowc,
    output logic        inta,      // 8288 INTA output
    output logic        xfer,      // Transfer cycle, data is valid
    output logic [7:0]  data
);
    always_comb begin
        logic strobe; // T2 to the transfer cycle
        logic late;   // T3 or Tw
        late = bus.tstate inside {T3, TW};
        strobe = (bus.tstate == T2) || late;
        xfer = late && bus_ready;

        ale = bus.ale || bus.halt;
        if (bus.halt) begin
            status = HALT;
        end
        else if (bus.tstate inside {T1, T2} || (late && !bus_ready)) begin
            status = bus.ctype;
        end
        else begin // Passive from the transfer cycle on
            status = PASV;
        end
        s43 = bus.s43;
        s43_valid = !(bus.tstate inside {TI, T1});

        mrdc = strobe && bus.ctype inside {CODE, MEMR};
        amwc = strobe && bus.ctype == MEMW;
        mwtc = late && bus.ctype == MEMW;
        iorc = strobe && bus.ctype == IOR;
        aiowc = strobe && bus.ctype == IOW;
        iowc = late && bus.ctype == IOW;
        inta = strobe && bus.ctype == INTA;

        if (!xfer) begin
            data = '0;
        end
        else if (bus.ctype inside {MEMW, IOW}) begin
            data = bus.wdata;
        end
        else begin
            data = bus_rdata;
        end
    end

endmodule
