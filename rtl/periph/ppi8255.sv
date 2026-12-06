// 8255A peripheral interface of the PC/XT motherboard, with the logic around it: the
// keyboard interface (shift register, IRQ1, clock and clear lines), a keyboard model
// that answers a reset with AAh, the configuration switches, and the speaker.
//
// Only mode 0 is implemented (the XT sets 99h: A and C in, B out). Port A reads the
// keyboard byte. Port B: bit 0 = timer 2 gate, 1 = speaker data, 3 = switch select,
// 6 = keyboard clock (0 holds it low), 7 = keyboard clear. Port C: bits 3 to 0 =
// switches 1 to 4 (PB3 = 0) or 5 to 8 (PB3 = 1), 4 = speaker monitor, 5 = timer 2
// output, 7 and 6 (parity and I/O channel check) = 0.
//
// The keyboard advances on the slow tick (every 16384 CPU cycles). At a slow tick with
// the clock line high and IRQ1 low it sends one byte: AAh after a reset, otherwise the
// next scancode from the input stream. A byte sent while PB7 holds the register clear
// is lost. Pulling the clock low and releasing it resets the keyboard.
module ppi8255 import periph_pkg::*; (
    input  logic       clk,
    input  logic       ce,          // One CPU cycle per pulse
    input  logic       rst,
    input  logic       slow_tick,
    input  logic       cs,
    input  io_req_t    io,
    output logic [7:0] rdata,
    input  logic [7:0] switches,    // SW1, bit 0 = switch 1, 1 = off
    input  logic       timer2_out,  // At the start of this cycle
    input  logic       timer2_next, // At the end of this cycle
    output logic       timer2_gate, // At the end of this cycle
    output logic       speaker,     // Speaker drive: timer 2 output AND speaker data
    output logic       irq1_mid,    // After the CPU phase of this cycle
    output logic       irq1,        // At the end of this cycle

    // Scancode stream: kbd_pop takes kbd_data while kbd_valid
    input  logic       kbd_valid,
    input  logic [7:0] kbd_data,
    output logic       kbd_pop
);
    localparam logic [3:0] KBD_RESET_TICKS = 4'd10; // Clock low long enough to reset
    localparam logic [7:0] KBD_RESET_BYTE = 8'hAA;

    // Registers
    typedef struct packed {
        logic [7:0] mode;      // Control word
        logic [7:0] a, b, c;   // Output registers of ports A, B, and C
        logic [7:0] kbd_byte;  // Shift register, read through port A
        logic       kbd_irq;   // IRQ1
        logic       kbd_clk;   // Keyboard clock line, as the keyboard sees it
        logic       kbd_resetting;
        logic       kbd_send_reset;
        logic [3:0] kbd_low;   // Slow ticks with the clock low, saturating
        logic       spk_out;   // Speaker monitor level, PC4
        logic       spk_next;  // Level it is moving to
        logic [1:0] spk_delay; // Cycles until spk_out takes spk_next
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.mode = 8'h99;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        logic [7:0] pb, c_in;
        logic       a_in, b_in, cu_in, cl_in;
        regs_n = regs;
        kbd_pop = 1'b0;

        // Read data from start-of-cycle registers
        a_in = regs.mode[4];
        b_in = regs.mode[1];
        cu_in = regs.mode[3];
        cl_in = regs.mode[0];
        c_in = {2'b00, timer2_out, regs.spk_out, regs.b[3] ? switches[7:4] : switches[3:0]};
        unique case (io.addr[1:0])
            2'd0: begin
                rdata = a_in ? regs.kbd_byte : regs.a;
            end
            2'd1: begin
                rdata = b_in ? 8'hFF : regs.b;
            end
            2'd2: begin
                rdata[7:4] = cu_in ? c_in[7:4] : regs.c[7:4];
                rdata[3:0] = cl_in ? c_in[3:0] : regs.c[3:0];
                rdata[7:6] = 2'b00;
            end
            default: begin
                rdata = regs.mode;
            end
        endcase

        if (cs && io.wr) begin
            write(io.addr[1:0], io.wdata);
        end

        // Port B pins: an input port floats high
        pb = regs_n.mode[1] ? 8'hFF : regs_n.b;
        timer2_gate = pb[0];
        speaker = timer2_next && pb[1];

        // Keyboard clock and clear, applied as soon as port B changes. Clear holds IRQ1
        // low and empties the register for as long as PB7 is set.
        set_kbd_clock(pb[6]);
        if (pb[7]) begin
            regs_n.kbd_irq = 1'b0;
            regs_n.kbd_byte = 8'h00;
        end
        irq1_mid = regs_n.kbd_irq;

        // Speaker monitor: PC4 follows the inverted speaker drive after 2 cycles when it
        // falls and 3 when it rises
        speaker_update(!(timer2_next && pb[1]));

        if (slow_tick) begin
            kbd_tick(pb);
        end
        irq1 = regs_n.kbd_irq;
    end

    function automatic void write(logic [1:0] port, logic [7:0] d);
        unique case (port)
            2'd0: begin
                regs_n.a = d;
            end
            2'd1: begin
                regs_n.b = d;
            end
            2'd2: begin
                regs_n.c = d;
            end
            default: begin
                if (d[7]) begin // Mode set clears the output registers
                    regs_n.mode = d;
                    regs_n.a = 8'h00;
                    regs_n.b = 8'h00;
                    regs_n.c = 8'h00;
                end
                else begin // Port C bit set or reset
                    regs_n.c[d[3:1]] = d[0];
                end
            end
        endcase
    endfunction

    // Clock falling: the keyboard starts a reset. Clock rising after enough slow ticks
    // low: also a reset. The reset byte follows one slow tick after the rise.
    function automatic void set_kbd_clock(logic level);
        if (!level && regs_n.kbd_clk) begin
            regs_n.kbd_resetting = 1'b1;
            regs_n.kbd_low = '0;
        end
        else if (level && !regs_n.kbd_clk) begin
            if (regs_n.kbd_low >= KBD_RESET_TICKS) begin
                regs_n.kbd_resetting = 1'b1;
            end
        end
        regs_n.kbd_clk = level;
    endfunction

    function automatic void kbd_tick(logic [7:0] pb);
        if (!regs_n.kbd_clk) begin
            if (regs_n.kbd_low != 4'hF) begin
                regs_n.kbd_low = regs_n.kbd_low + 4'd1;
            end
        end
        else begin
            if (regs_n.kbd_resetting) begin
                regs_n.kbd_send_reset = 1'b1;
                regs_n.kbd_resetting = 1'b0;
            end
        end

        if (pb[6] && !regs_n.kbd_irq && (regs_n.kbd_send_reset || kbd_valid)) begin
            if (!pb[7]) begin
                regs_n.kbd_byte = regs_n.kbd_send_reset ? KBD_RESET_BYTE : kbd_data;
                regs_n.kbd_irq = 1'b1;
            end
            if (regs_n.kbd_send_reset) begin
                regs_n.kbd_send_reset = 1'b0;
            end
            else begin
                kbd_pop = 1'b1;
            end
        end
    endfunction

    function automatic void speaker_update(logic level);
        if (level != regs_n.spk_next) begin
            if (regs_n.spk_out == level) begin
                regs_n.spk_delay = 2'd0;
            end
            else begin
                regs_n.spk_delay = level ? 2'd3 : 2'd2;
            end
            regs_n.spk_next = level;
        end
        if (regs_n.spk_delay != 2'd0) begin
            regs_n.spk_delay = regs_n.spk_delay - 2'd1;
            if (regs_n.spk_delay == 2'd0) begin
                regs_n.spk_out = regs_n.spk_next;
            end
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
