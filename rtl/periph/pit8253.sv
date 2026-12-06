// 8253 programmable interval timer: three 16-bit down counters, modes 0 to 5, binary or
// BCD. The counters advance once per PIT clock (tick, CPU clock / 4). A count written
// by the CPU takes effect at the next tick. Control words, capture commands, reads, and
// gate changes take effect at once.
module pit8253 import periph_pkg::*; (
    input  logic       clk,
    input  logic       ce,       // One CPU cycle per pulse
    input  logic       rst,
    input  logic       tick,     // PIT clock, true in one of every four CPU cycles
    input  logic       cs,
    input  io_req_t    io,
    output logic [7:0] rdata,
    input  logic [2:0] gate,     // Gate levels at the end of this cycle
    output logic [2:0] out,      // Outputs at the start of this cycle
    output logic [2:0] out_next  // Outputs at the end of this cycle
);
    // Counter modes, control word bits 3 to 1. Modes 2 and 3 also have a second code.
    typedef enum logic [2:0] {
        M_TERMINAL,  // 0: interrupt on terminal count
        M_ONE_SHOT,  // 1: hardware retriggerable one-shot
        M_RATE,      // 2: rate generator
        M_SQUARE,    // 3: square wave generator
        M_SW_STROBE, // 4: software triggered strobe
        M_HW_STROBE, // 5: hardware triggered strobe
        M_RATE_X,    // Same as M_RATE
        M_SQUARE_X   // Same as M_SQUARE
    } pit_mode_t;

    // Read and write access, control word bits 5 and 4. RW_CAPTURE is the datasheet's
    // counter latch command: it stores the count in the capture register.
    typedef enum logic [1:0] {RW_CAPTURE, RW_LSB, RW_MSB, RW_WORD} pit_rw_t;

    typedef enum logic [2:0] {
        S_WAIT_COUNT, // No count written since the control word
        S_COUNTING,
        S_WAIT_GATE,  // Modes 1 and 5: waiting for a gate rising edge
        S_GATE_ROSE,  // Modes 1 and 5: the gate rose, start at the next tick
        S_LOAD_DELAY, // A count was written, load it at the next tick
        S_PULSING     // Modes 4 and 5: output low for one tick
    } ctr_state_t;

    typedef struct packed {
        logic [15:0] count;      // Count register, the reload value
        logic [15:0] value;      // Counting element
        logic [15:0] capture;    // Count stored by a capture command
        pit_rw_t     rw;
        pit_mode_t   mode;
        logic        bcd;
        logic [7:0]  low_byte;   // Low byte of a word write
        logic [7:0]  write_byte; // Data byte waiting for the next tick
        logic        have_write;
        logic        gate;
        logic        out;
        logic        first_byte; // The next byte of a word access is the low byte
        logic        captured;   // True while capture holds a count that is still to be read
        ctr_state_t  state;
    } ctr_t;

    // Registers
    typedef struct packed {
        ctr_t [2:0] ctr;
    } regs_t;

    // Reset state of a counter: LSB then MSB access, mode 0, output high
    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        for (int i = 0; i < 3; i++) begin
            r.ctr[i].rw = RW_WORD;
            r.ctr[i].mode = M_TERMINAL;
            r.ctr[i].out = 1'b1;
            r.ctr[i].first_byte = 1'b1;
            r.ctr[i].state = S_WAIT_COUNT;
        end
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        logic [1:0] sel;
        regs_n = regs;
        sel = io.addr[1:0];

        // Bus access. Port 3 is the control word register, it reads FFh.
        rdata = 8'hFF;
        if (cs && sel != 2'd3) begin
            rdata = read_data(regs.ctr[sel]);
        end
        if (cs && io.rd && sel != 2'd3) begin
            regs_n.ctr[sel] = read_effect(regs_n.ctr[sel]);
        end
        if (cs && io.wr) begin
            if (sel == 2'd3) begin
                if (io.wdata[7:6] != 2'd3) begin
                    regs_n.ctr[io.wdata[7:6]] = control(regs_n.ctr[io.wdata[7:6]], io.wdata[5:0]);
                end
            end
            else begin
                regs_n.ctr[sel].write_byte = io.wdata;
                regs_n.ctr[sel].have_write = 1'b1;
            end
        end

        for (int i = 0; i < 3; i++) begin
            regs_n.ctr[i] = set_gate(regs_n.ctr[i], gate[i]);
            if (tick) begin
                regs_n.ctr[i] = count_tick(regs_n.ctr[i]);
            end
            out[i] = regs.ctr[i].out;
            out_next[i] = regs_n.ctr[i].out;
        end
    end

    // Read Data and Its Side Effects
    // Without a capture command, a read returns the counting element.
    function automatic logic [7:0] read_data(ctr_t c);
        logic [15:0] v;
        v = c.captured ? c.capture : c.value;
        unique case (c.rw)
            RW_LSB: begin
                return v[7:0];
            end
            RW_MSB: begin
                return v[15:8];
            end
            RW_WORD: begin
                return c.first_byte ? v[7:0] : v[15:8];
            end
            default: begin
                return 8'h00;
            end
        endcase
    endfunction

    // A word read without a capture is not frozen: each byte comes from the counting
    // element as it is at that read. A capture ends with the last byte of the access.
    function automatic ctr_t read_effect(ctr_t c);
        if (c.rw == RW_WORD && c.first_byte) begin
            c.first_byte = 1'b0;
        end
        else begin
            if (c.rw == RW_WORD) begin
                c.first_byte = 1'b1;
            end
            c.captured = 1'b0;
        end
        return c;
    endfunction

    // Control word bits 5 to 0. Access mode 0 captures the count, the others reprogram
    // the counter: it waits for a count, with the output level of the new mode.
    function automatic ctr_t control(ctr_t c, logic [5:0] d);
        if (pit_rw_t'(d[5:4]) == RW_CAPTURE) begin
            c.capture = c.value;
            c.captured = 1'b1;
            return c;
        end
        c.rw = pit_rw_t'(d[5:4]);
        c.mode = pit_mode_t'(d[3:1]);
        c.bcd = d[0];
        c.first_byte = 1'b1;
        c.captured = 1'b0;
        c.state = S_WAIT_COUNT;
        c.out = (c.mode != M_TERMINAL);
        return c;
    endfunction

    // Gate edges. Modes 2 and 3 force the output high while the gate is low and reload
    // the count when it rises. Modes 1 and 5 trigger on the rising edge.
    function automatic ctr_t set_gate(ctr_t c, logic g);
        if (g == c.gate) begin
            return c;
        end
        unique case (c.mode)
            M_ONE_SHOT, M_HW_STROBE: begin
                if (g) begin
                    c.state = S_GATE_ROSE;
                end
            end
            M_RATE, M_RATE_X, M_SQUARE, M_SQUARE_X: begin
                if (!g) begin
                    c.out = 1'b1;
                end
                else begin
                    c.value = c.count;
                end
            end
            default: begin
            end
        endcase
        c.gate = g;
        return c;
    endfunction

    // One PIT clock: count, then take a byte the CPU wrote since the last tick
    function automatic ctr_t count_tick(ctr_t c);
        unique case (c.mode)
            M_TERMINAL: begin
                if (c.state == S_LOAD_DELAY) begin
                    c.state = S_COUNTING;
                    c.value = c.count;
                end
                else if (c.gate && c.state == S_COUNTING) begin
                    c.value = count_down(c.value, c.bcd);
                    if (c.value == '0) begin
                        c.out = 1'b1;
                    end
                end
            end
            M_ONE_SHOT: begin
                if (c.state == S_LOAD_DELAY) begin
                    c.state = S_WAIT_GATE;
                end
                else begin
                    if (c.state == S_GATE_ROSE) begin
                        c.out = 1'b0;
                        c.value = c.count;
                        c.state = S_COUNTING;
                    end
                    c.value = count_down(c.value, c.bcd);
                    if (c.value == '0) begin
                        c.out = 1'b1;
                        c.state = S_WAIT_GATE;
                    end
                end
            end
            M_RATE, M_RATE_X: begin
                if (c.state == S_LOAD_DELAY) begin
                    c.state = S_COUNTING;
                    c.value = c.count;
                end
                else if (c.gate && c.state == S_COUNTING) begin
                    c.value = count_down(c.value, c.bcd);
                    if (c.value == 16'd1) begin
                        c.out = 1'b0;
                    end
                    if (c.value == '0) begin
                        c.out = 1'b1;
                        c.value = c.count;
                    end
                end
            end
            M_SQUARE, M_SQUARE_X: begin
                // Counts by two. An odd count takes one extra count while the output is
                // high and one fewer while it is low.
                if (c.state == S_LOAD_DELAY) begin
                    c.state = S_COUNTING;
                    c.value = c.count;
                end
                else if (c.gate && c.state == S_COUNTING) begin
                    if (c.value[0]) begin
                        if (!c.out) begin
                            c.value = count_down(count_down(c.value, c.bcd), c.bcd);
                        end
                    end
                    else begin
                        c.value = count_down(c.value, c.bcd);
                    end
                    c.value = count_down(c.value, c.bcd);
                    if (c.value == '0) begin
                        c.out = !c.out;
                        c.value = c.count;
                    end
                end
            end
            M_SW_STROBE: begin
                if (c.state == S_LOAD_DELAY) begin
                    c.state = S_COUNTING;
                    c.value = c.count;
                end
                else begin
                    if (c.state == S_PULSING) begin
                        c.out = 1'b1;
                        c.state = S_WAIT_COUNT;
                    end
                    if (c.gate && c.state == S_COUNTING) begin
                        c.value = count_down(c.value, c.bcd);
                        if (c.value == '0) begin
                            c.out = 1'b0;
                            c.state = S_PULSING;
                        end
                    end
                end
            end
            M_HW_STROBE: begin
                if (c.state == S_LOAD_DELAY) begin
                    c.state = S_WAIT_GATE;
                end
                else begin
                    if (c.state == S_PULSING) begin
                        c.out = 1'b1;
                        c.state = S_WAIT_COUNT;
                    end
                    if (c.state == S_GATE_ROSE) begin
                        c.out = 1'b0;
                        c.value = c.count;
                        c.state = S_COUNTING;
                    end
                    if (c.state == S_COUNTING) begin
                        c.value = count_down(c.value, c.bcd);
                        if (c.value == 16'd1) begin
                            c.out = 1'b0;
                        end
                        if (c.value == '0) begin
                            c.out = 1'b1;
                            c.state = S_WAIT_GATE;
                        end
                    end
                end
            end
            default: begin
            end
        endcase

        if (c.have_write) begin
            c.have_write = 1'b0;
            unique case (c.rw)
                RW_LSB: begin
                    c = load(c, {8'h00, c.write_byte});
                end
                RW_MSB: begin
                    c = load(c, {c.write_byte, 8'h00});
                end
                RW_WORD: begin
                    if (c.first_byte) begin
                        c.low_byte = c.write_byte;
                        c.first_byte = 1'b0;
                    end
                    else begin
                        c = load(c, {c.write_byte, c.low_byte});
                        c.first_byte = 1'b1;
                    end
                end
                default: begin
                end
            endcase
        end
        return c;
    endfunction

    // A complete count was written. Mode 0 restarts on every count; modes 1 and 5 load
    // unless counting; the others load only the first count after a control word.
    function automatic ctr_t load(ctr_t c, logic [15:0] v);
        c.count = v;
        unique case (c.mode)
            M_TERMINAL: begin
                c.state = S_LOAD_DELAY;
                c.out = 1'b0;
            end
            M_ONE_SHOT, M_HW_STROBE: begin
                if (c.state != S_COUNTING) begin
                    c.state = S_LOAD_DELAY;
                end
            end
            default: begin
                if (c.state == S_WAIT_COUNT) begin
                    c.state = S_LOAD_DELAY;
                end
            end
        endcase
        return c;
    endfunction

    // Decrement, in binary or in four BCD digits
    function automatic logic [15:0] count_down(logic [15:0] v, logic bcd);
        if (!bcd || v[3:0] != 4'h0) begin
            return v - 16'd1;
        end
        else if (v[7:4] != 4'h0) begin
            return v - 16'h0007;
        end
        else if (v[11:8] != 4'h0) begin
            return v - 16'h0067;
        end
        else begin
            return v - 16'h0667;
        end
    endfunction

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

endmodule
