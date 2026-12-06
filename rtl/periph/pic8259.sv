// 8259A programmable interrupt controller, single (no cascade) and 8086 mode as in the
// PC/XT. Edge or level triggered inputs, fully nested or rotating priority, normal or
// automatic EOI, special mask mode, and poll. INTR is evaluated after the CPU's access
// in a cycle, with the request levels of that moment, and reaches the CPU in the next
// cycle. Requests raised by clocked logic later in the cycle are seen one cycle later.
module pic8259 import periph_pkg::*; (
    input  logic       clk,
    input  logic       ce,         // One CPU cycle per pulse
    input  logic       rst,
    input  logic       cs,
    input  io_req_t    io,
    output logic [7:0] rdata,
    input  logic       inta,       // INTA transfer cycle
    output logic [7:0] inta_rdata, // First INTA: FFh (bus not driven), second: the vector
    input  logic [7:0] irq_mid,    // Request levels after the CPU phase of this cycle
    input  logic [7:0] irq,        // Request levels at the end of this cycle
    output logic       intr
);
    // Initialization sequence: the ICW expected next on port 1, or none (OCW1 = IMR)
    typedef enum logic [1:0] {INIT_NONE, INIT_ICW2, INIT_ICW3, INIT_ICW4} init_t;

    // Registers
    typedef struct packed {
        logic [7:0] irr, imr, isr;
        logic [7:0] lines;     // Request levels last seen, for edge detection
        logic [7:0] icw1, icw2, icw4;
        logic [7:0] ocw3;
        logic [2:0] level;     // Level chosen by the first INTA (7 if none)
        logic       inta_2nd;  // The next INTA cycle is the second
        logic [2:0] top_level; // Level with the highest priority
        logic       smm;       // Special mask mode
        logic       rot_aeoi;  // Rotate in automatic EOI mode
        init_t      init;
        logic       intr;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.init = INIT_NONE;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    // Highest-priority request that is unmasked and not blocked by a level in service
    function automatic logic best_valid(regs_t r);
        logic [2:0] n;
        n = r.top_level;
        for (int i = 0; i < 8; i++) begin
            if (r.isr[n] && !r.smm) begin
                return 1'b0;
            end
            if (r.irr[n] && !r.imr[n] && !r.isr[n]) begin
                return 1'b1;
            end
            n = n + 3'd1;
        end
        return 1'b0;
    endfunction

    function automatic logic [2:0] best_level(regs_t r);
        logic [2:0] n;
        n = r.top_level;
        for (int i = 0; i < 8; i++) begin
            if (r.isr[n] && !r.smm) begin
                return 3'd7;
            end
            if (r.irr[n] && !r.imr[n] && !r.isr[n]) begin
                return n;
            end
            n = n + 3'd1;
        end
        return 3'd7;
    endfunction

    always_comb begin
        logic level_trig, poll;
        regs_n = regs;
        level_trig = regs.icw1[3];
        poll = regs.ocw3[2];
        intr = regs.intr;

        // Read data. A poll read returns bit 7 = request present and the level.
        if (poll) begin
            rdata = {best_valid(regs), 4'h0, best_level(regs)};
        end
        else if (!io.addr[0]) begin
            rdata = regs.ocw3[0] ? regs.isr : regs.irr;
        end
        else begin
            rdata = regs.imr;
        end
        inta_rdata = regs.inta_2nd ? {regs.icw2[7:3], regs.level} : 8'hFF;

        // A poll read acknowledges like the first INTA, and ends the poll command
        if (cs && io.rd && poll) begin
            acknowledge(level_trig);
            regs_n.ocw3[2] = 1'b0;
        end
        if (cs && io.wr) begin
            if (!io.addr[0]) begin
                write_port0(io.wdata);
            end
            else begin
                write_port1(io.wdata);
            end
        end
        if (inta) begin
            if (!regs.inta_2nd) begin
                acknowledge(level_trig);
                regs_n.inta_2nd = 1'b1;
            end
            else begin
                regs_n.inta_2nd = 1'b0;
                if (regs.icw4[1]) begin
                    eoi_nonspecific(regs_n.rot_aeoi);
                end
            end
        end

        apply_lines(irq_mid);
        regs_n.intr = best_valid(regs_n);
        apply_lines(irq);
    end

    // Requests: an edge sets IRR on a rising input, a level sets it while the input is
    // high. A low input clears IRR in both modes.
    function automatic void apply_lines(logic [7:0] levels);
        for (int i = 0; i < 8; i++) begin
            if (levels[i]) begin
                if (regs_n.icw1[3] || !regs_n.lines[i]) begin
                    regs_n.irr[i] = 1'b1;
                end
            end
            else begin
                regs_n.irr[i] = 1'b0;
            end
        end
        regs_n.lines = levels;
    endfunction

    // ICW1 (bit 4 set), OCW2 (bits 4 and 3 clear), or OCW3 (bit 3 set)
    function automatic void write_port0(logic [7:0] d);
        logic [2:0] l;
        l = d[2:0];
        if (d[4]) begin
            regs_n = REGS_RESET;
            regs_n.icw1 = d;
            regs_n.irr = d[3] ? regs.lines : 8'h00;
            regs_n.lines = regs.lines;
            regs_n.init = INIT_ICW2;
        end
        else if (!d[3]) begin
            unique case (d[7:5])
                3'b000: begin // Clear rotate in automatic EOI mode
                    regs_n.rot_aeoi = 1'b0;
                end
                3'b001: begin // Nonspecific EOI
                    eoi_nonspecific(1'b0);
                end
                3'b011: begin // Specific EOI
                    regs_n.isr[l] = 1'b0;
                end
                3'b100: begin // Set rotate in automatic EOI mode
                    regs_n.rot_aeoi = 1'b1;
                end
                3'b101: begin // Rotate on nonspecific EOI
                    eoi_nonspecific(1'b1);
                end
                3'b110: begin // Set priority: level l becomes the lowest
                    regs_n.top_level = l + 3'd1;
                end
                3'b111: begin // Rotate on specific EOI
                    if (regs_n.isr[l]) begin
                        regs_n.isr[l] = 1'b0;
                        regs_n.top_level = l + 3'd1;
                    end
                end
                default: begin // No operation
                end
            endcase
        end
        else begin
            regs_n.ocw3 = d;
            if (d[6]) begin
                regs_n.smm = d[5];
            end
        end
    endfunction

    // ICW2 to ICW4 during initialization, OCW1 (the mask) after it. ICW3 is only
    // expected in cascade mode (ICW1 bit 1 clear) and is not stored.
    function automatic void write_port1(logic [7:0] d);
        unique case (regs_n.init)
            INIT_ICW2: begin
                regs_n.icw2 = d;
                if (!regs_n.icw1[1]) begin
                    regs_n.init = INIT_ICW3;
                end
                else begin
                    regs_n.init = regs_n.icw1[0] ? INIT_ICW4 : INIT_NONE;
                end
            end
            INIT_ICW3: begin
                regs_n.init = regs_n.icw1[0] ? INIT_ICW4 : INIT_NONE;
            end
            INIT_ICW4: begin
                regs_n.icw4 = d;
                regs_n.init = INIT_NONE;
            end
            default: begin
                regs_n.imr = d;
            end
        endcase
    endfunction

    // First INTA or poll: the best request goes in service. With none, level 7 is
    // reported and nothing is set (spurious interrupt).
    function automatic void acknowledge(logic level_trig);
        logic [2:0] l;
        if (best_valid(regs_n)) begin
            l = best_level(regs_n);
            regs_n.isr[l] = 1'b1;
            if (!level_trig) begin
                regs_n.irr[l] = 1'b0;
            end
            regs_n.level = l;
        end
        else begin
            regs_n.level = 3'd7;
        end
    endfunction

    // Clears the highest-priority level in service, and with rotate makes it the lowest
    function automatic void eoi_nonspecific(logic rotate);
        logic [2:0] n;
        logic       found;
        n = regs_n.top_level;
        found = 1'b0;
        for (int i = 0; i < 8; i++) begin
            if (!found && regs_n.isr[n]) begin
                regs_n.isr[n] = 1'b0;
                if (rotate) begin
                    regs_n.top_level = n + 3'd1;
                end
                found = 1'b1;
            end
            n = n + 3'd1;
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
