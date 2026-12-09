// 8237A DMA controller: four channels with base and current address and count
// registers, mode, command, request, mask, and status registers. The transfer timing
// (hold request, the S0 to S4 states, and the CPU wait states) belongs to the system
// bus, which asks for a channel (hold_query), transfers, then calls service and
// complete. Memory-to-memory transfers, cascade mode, and the demand and block modes are
// not used in the PC/XT; channels are serviced one transfer at a time.
module dma8237 import periph_pkg::*; (
    input  logic        clk,
    input  logic        ce,         // One CPU cycle per pulse
    input  logic        rst,
    input  logic        cs,
    input  io_req_t     io,
    output logic [7:0]  rdata,
    input  logic [3:0]  dreq,       // Request lines, changes take effect in this cycle
    input  logic        hold_query, // Choose a channel if none is active
    output logic        hrq,        // A channel is active (after hold_query)
    input  logic        service,    // The active channel transferred one byte
    input  logic        complete,   // The transfer cycle has ended
    output logic [1:0]  channel,    // Active channel (stored state, valid from the cycle after hrq)
    output logic [15:0] addr,       // Current address of the active channel (stored state)
    output logic        mem_read,   // Active channel: memory to I/O (read transfer)
    output logic        mem_write,  // Active channel: I/O to memory (write transfer)
    output logic        tc          // Active channel at terminal count, after service
);
    typedef struct packed {
        logic [15:0] base_addr, base_count;
        logic [15:0] cur_addr, cur_count;
        logic [7:2]  mode;  // 7-6 transfer mode, 5 decrement, 4 autoinit, 3-2 transfer type
        logic        tc;
    } chan_t;

    // Registers
    typedef struct packed {
        chan_t [3:0] ch;
        logic [7:0]  command; // 2 = disable, 4 = rotating priority, 6 = DREQ active low
        logic [7:0]  status;  // 3-0 terminal count reached, 7-4 request pending
        logic [7:0]  temp;
        logic [3:0]  mask;
        logic [3:0]  request;
        logic [3:0]  lines;   // DREQ levels last seen
        logic        flip_flop; // Byte pointer: 0 = low byte next
        logic        active;
        logic [1:0]  channel;
        logic [1:0]  prio;    // First channel to look at with rotating priority
    } regs_t;

    // Reset and master clear: all channels masked
    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.mask = 4'hF;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        logic [1:0] c;
        regs_n = regs;
        c = io.addr[2:1];

        // Read Data. Address and count reads return the byte the pointer selects.
        unique casez (io.addr)
            4'b0??0: begin
                rdata = regs.flip_flop ? regs.ch[c].cur_addr[15:8] : regs.ch[c].cur_addr[7:0];
            end
            4'b0??1: begin
                rdata = regs.flip_flop ? regs.ch[c].cur_count[15:8] : regs.ch[c].cur_count[7:0];
            end
            4'h8: begin
                rdata = regs.status;
            end
            4'hD: begin
                rdata = regs.temp;
            end
            default: begin
                rdata = 8'hFF;
            end
        endcase

        // A status read clears the terminal count bits
        if (cs && io.rd) begin
            if (!io.addr[3]) begin
                regs_n.flip_flop = !regs.flip_flop;
            end
            else if (io.addr == 4'h8) begin
                regs_n.status[3:0] = 4'h0;
            end
        end
        if (cs && io.wr) begin
            write(io.addr, io.wdata);
        end

        // Request lines: a change sets or clears the request bit, as the software
        // request register does
        for (int i = 0; i < 4; i++) begin
            if (dreq[i] != regs_n.lines[i]) begin
                set_request(2'(i), dreq[i] != regs_n.command[6]);
            end
        end
        regs_n.lines = dreq;

        hrq = regs_n.active;
        if (hold_query && !regs_n.active && !regs_n.command[2]) begin
            choose_channel();
            hrq = regs_n.active;
        end

        // The active channel from the stored state: the bus uses these in S1 and S2 only, where
        // the channel was chosen cycles before and no I/O access can change the 8237, so they
        // equal the working copy there (and the memory paths stay short)
        channel = regs.channel;
        addr = regs.ch[regs.channel].cur_addr;
        mem_read = regs.active && regs.ch[regs.channel].mode[3:2] == 2'b10;
        mem_write = regs.active && regs.ch[regs.channel].mode[3:2] == 2'b01;
        if (service && regs_n.active) begin
            service_channel();
        end
        tc = regs_n.active && regs_n.ch[regs_n.channel].tc;
        if (complete) begin
            regs_n.active = 1'b0;
        end
    end

    // Ports 0 to 7 are the address (even) and count (odd) registers of channels 0 to 3
    function automatic void write(logic [3:0] a, logic [7:0] d);
        logic [1:0] c;
        c = a[2:1];
        unique casez (a)
            4'b0??0: begin
                if (regs.flip_flop) begin
                    regs_n.ch[c].base_addr[15:8] = d;
                    regs_n.ch[c].cur_addr[15:8] = d;
                end
                else begin
                    regs_n.ch[c].base_addr[7:0] = d;
                    regs_n.ch[c].cur_addr[7:0] = d;
                end
                regs_n.flip_flop = !regs.flip_flop;
            end
            4'b0??1: begin
                if (regs.flip_flop) begin
                    regs_n.ch[c].base_count[15:8] = d;
                    regs_n.ch[c].cur_count[15:8] = d;
                end
                else begin
                    regs_n.ch[c].base_count[7:0] = d;
                    regs_n.ch[c].cur_count[7:0] = d;
                end
                regs_n.ch[c].tc = 1'b0;
                regs_n.flip_flop = !regs.flip_flop;
            end
            4'h8: begin
                regs_n.command = d;
            end
            4'h9: begin // Software request
                set_request(d[1:0], d[2]);
            end
            4'hA: begin // Single mask bit
                regs_n.mask[d[1:0]] = d[2];
            end
            4'hB: begin
                regs_n.ch[d[1:0]].mode = d[7:2];
            end
            4'hC: begin // Clear the byte pointer
                regs_n.flip_flop = 1'b0;
            end
            4'hD: begin // Master clear
                regs_n = REGS_RESET;
                regs_n.lines = regs.lines;
            end
            4'hE: begin // Clear all mask bits
                regs_n.mask = 4'h0;
            end
            default: begin // Write all mask bits
                regs_n.mask = d[3:0];
            end
        endcase
    endfunction

    function automatic void set_request(logic [1:0] c, logic on);
        regs_n.request[c] = on;
        regs_n.status[4 + c] = on;
    endfunction

    // Fixed priority (channel 0 highest) or rotating, among unmasked requests
    function automatic void choose_channel();
        logic [1:0] c;
        for (int i = 0; i < 4; i++) begin
            c = regs_n.command[4] ? 2'(i) + regs_n.prio : 2'(i);
            if (!regs_n.active && regs_n.request[c] && !regs_n.mask[c]) begin
                regs_n.active = 1'b1;
                regs_n.channel = c;
                regs_n.prio = c + 2'd1;
            end
        end
    endfunction

    // One transfer done: step the address and count. When the count passes zero the
    // channel reaches terminal count and either reloads (autoinitialize) or stops.
    function automatic void service_channel();
        logic [1:0] c;
        c = regs_n.channel;
        if (!regs_n.ch[c].tc || regs_n.ch[c].mode[4]) begin
            regs_n.ch[c].cur_addr = regs_n.ch[c].mode[5] ? regs_n.ch[c].cur_addr - 16'd1 : regs_n.ch[c].cur_addr + 16'd1;
            regs_n.ch[c].cur_count = regs_n.ch[c].cur_count - 16'd1;
            if (regs_n.ch[c].cur_count == 16'hFFFF) begin
                regs_n.ch[c].tc = 1'b1;
                if (regs_n.ch[c].mode[4]) begin
                    regs_n.ch[c].cur_addr = regs_n.ch[c].base_addr;
                    regs_n.ch[c].cur_count = regs_n.ch[c].base_count;
                end
                else begin
                    regs_n.ch[c].cur_count = 16'h0000;
                end
            end
        end
        if (regs_n.ch[c].tc) begin
            regs_n.status[c] = 1'b1;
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
