// PC/XT system bus: memory map, I/O decode, READY, DMA bus hand-over, and the small
// motherboard registers (DMA page registers, NMI mask, refresh request, IRQ0 line).
// Reads take place in the CPU's transfer cycle (T3 or Tw with READY high). Writes reach
// memory and devices in the next cycle (T4), as the write strobe ends at the start of T4.
//
// Memories read the address of mem_addr at the end of each cycle and deliver the data in
// the next one. The CPU's address is stable from T1, and a floppy DMA transfer puts its
// address out in S1 and S2. ram_req tells RAM that cannot answer within a cycle (DDR3)
// that mem_addr is a read it should fetch, from T1 or S1 on; it holds READY low (or the
// DMA in S2) with ram_ready until it has the data, and ram_late marks a cycle lost that way.
//
// Each cycle has two phases, in this order: the CPU's accesses, then the clocked
// motherboard logic (the PIT clock, the DMA states, the slow tick). Values passed between
// modules "at the end of this cycle" include both phases.
// PIT_PHASE and SLOW_PHASE set the phase of the PIT clock and of the slow tick at reset
// (the cycle after reset is cycle 0): the first PIT clock comes in cycle
// (3 - PIT_PHASE) mod 4, the first slow tick in cycle 16383 - SLOW_PHASE.
//
// CGA video RAM accesses wait for the card's memory slot: the number of wait states (3 to
// 8) follows from the CGA dot clock phase at T2. cga_wait_en = 0 turns this off, as in
// emulators without CGA wait states.
module pcxt_bus import cpu8088_pkg::*, periph_pkg::*; #(
    parameter logic [1:0]  PIT_PHASE = 2'd2,
    parameter logic [13:0] SLOW_PHASE = 14'd0
) (
    input  logic        clk,
    input  logic        ce,        // One CPU cycle per pulse
    input  logic        rst,
    input  logic [6:0]  ram_size,  // Conventional RAM in 16 KB blocks, at most 46 (736 KB)

    // CPU
    input  cpu_bus_t    bus,
    input  logic        bus_start, // A bus cycle starts next cycle
    input  logic        lock_n,
    output logic [7:0]  bus_rdata,
    output logic        bus_ready,
    output logic        nmi,

    // Memory: RAM, CGA video RAM, and ROM share the address and write data
    output logic [19:0] mem_addr,
    output logic [7:0]  mem_wdata,
    output logic        ram_rd, ram_wr,
    input  logic [7:0]  ram_rdata,
    output logic        ram_req,   // mem_addr is a RAM read in progress
    input  logic        ram_ready, // ram_rdata holds the data of mem_addr
    output logic        ram_late,  // A RAM read waits for ram_ready in this cycle
    output logic        vram_rd, vram_wr,
    input  logic [7:0]  vram_rdata,
    input  logic [7:0]  rom_rdata,    // BIOS ROM byte at mem_addr[12:0]
    input  logic [7:0]  optrom_rdata, // Option ROM byte at mem_addr[13:0] (C8000h is 0)
    input  logic [3:0]  cga_phase, // CGA dot clock count mod 16 at the start of this cycle
    input  logic        cga_wait_en,

    // I/O devices
    output io_req_t     io,
    output io_dev_t     io_dev,
    input  logic [7:0]  dma_rdata, pic_rdata, pit_rdata, ppi_rdata, cga_rdata, fdc_rdata, ide_rdata,
    input  logic [7:0]  inta_rdata, // Data of an INTA cycle, from the PIC
    output logic        inta,       // INTA transfer cycle

    // Clock enables, true in the last CPU cycle of each period
    output logic        pit_tick,  // PIT clock, every 4 CPU cycles
    output logic        slow_tick, // Keyboard and FDC delays, every 16384 CPU cycles

    // PIT outputs at the end of this cycle, and the IRQ0 line they drive. The line
    // follows timer 0 at PIT clocks only.
    input  logic [1:0]  pit_out_next, // Timers 1 and 0
    output logic        irq0_mid,     // IRQ0 after the CPU phase
    output logic        irq0,         // IRQ0 at the end of this cycle

    // 8237: the bus runs its transfer states
    output logic        dma_dreq0,  // Refresh request (DREQ0)
    output logic        dma_hold_query,
    input  logic        dma_hrq,
    output logic        dma_service,
    output logic        dma_complete,
    input  logic [1:0]  dma_channel,
    input  logic [15:0] dma_addr,
    input  logic        dma_mem_read, dma_mem_write,
    input  logic        dma_tc,

    // Floppy controller DMA on channel 2, in state S2
    output logic        fdc_dma_wr,    // Memory to FDC: fdc_dma_wdata is the byte
    output logic [7:0]  fdc_dma_wdata,
    output logic        fdc_dma_rd,    // FDC to memory: fdc_dma_rdata is the byte
    input  logic [7:0]  fdc_dma_rdata,
    output logic        fdc_eop,       // Terminal count of a channel 2 transfer

    output io_trace_t   io_trace
);
    // DMA bus hand-over. HRQ waits until the CPU bus is passive and not locked. From
    // S1 to the second cycle after S4 READY is low, so a CPU bus cycle in progress waits.
    typedef enum logic [3:0] {
        D_IDLE, D_DREQ, D_HRQ, D_AEN, D_S0, D_S1, D_S2, D_S3, D_S4, D_DT1, D_DT2, D_DT3
    } dma_state_t;

    // Registers
    typedef struct packed {
        logic [3:0][7:0] page;      // DMA page registers, by channel; the DMA uses bits 3 to 0
        logic            nmi_en;    // NMI mask register bit 7
        logic [1:0]      bus_cyc;   // Cycles since T1 or DMA S1+4, saturating at 3
        logic            last_io;   // The latest bus cycle is I/O
        logic            last_dmac_wr; // The latest bus cycle is an I/O write to the 8237
        logic            ready_io;  // I/O READY at the end of the last cycle
        logic            poh;       // CPU bus passive or halted
        logic            poh_prev;
        dma_state_t      dma_state;
        logic            refresh;   // DREQ0 flip-flop, set by timer 1
        logic            out1;      // Timer 1 output at the last PIT clock
        logic            irq0;
        logic            wr_pend;   // A write transfer completed in the last cycle
        logic            wr_io;
        logic [19:0]     wr_addr;
        logic [7:0]      wr_data;
        logic [1:0]      pit_phase;
        logic [13:0]     slow_cnt;
        logic [3:0]      vram_wait; // CGA wait states left in this bus cycle
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.poh = 1'b1;
        r.poh_prev = 1'b1;
        r.ready_io = 1'b1;
        r.dma_state = D_IDLE;
        r.out1 = 1'b1;
        r.pit_phase = PIT_PHASE;
        r.slow_cnt = SLOW_PHASE;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    // Decodes of the current bus cycle, and the floppy DMA address
    logic        is_io, xfer, dma_xfer;
    mem_region_t region, dma_region;
    logic [19:0] dma_mem_addr;

    // Pure wiring and a decode of it, read by the main block
    assign dma_mem_addr = {regs.page[2][3:0], dma_addr};
    assign dma_region = mem_decode(dma_mem_addr, ram_size);

    always_comb begin
        logic dma_ready, cur_io, cur_dmac_wr, ready_now, ready_fsm, lock, dack0, rise1, ram_wait;
        logic [1:0] cur_cyc;
        regs_n = regs;

        pit_tick = regs.pit_phase == 2'd3;
        slow_tick = regs.slow_cnt == 14'h3FFF;
        regs_n.pit_phase = regs.pit_phase + 2'd1;
        regs_n.slow_cnt = regs.slow_cnt + 14'd1;

        is_io = bus.ctype inside {IOR, IOW};
        io_dev = io_decode(bus.addr[9:0]);
        region = mem_decode(bus.addr, ram_size);

        // READY. The motherboard adds one wait state to every I/O cycle: READY is low
        // until three cycles after T1, so the first T3 is followed by one Tw. The DMA
        // holds READY low from S1 to DT2. A CGA memory access is held for the wait
        // states set at T2, counted from T3.
        dma_ready = !(regs.dma_state inside {D_S1, D_S2, D_S3, D_S4, D_DT1, D_DT2});
        ram_wait = bus.ctype inside {CODE, MEMR} && region == MEM_RAM && !ram_ready;
        bus_ready = dma_ready && (!is_io || regs.bus_cyc == 2'd3) && regs.vram_wait == 4'd0 && !ram_wait;
        ram_req = bus.tstate inside {T1, T2, T3, TW} && bus.ctype inside {CODE, MEMR} && region == MEM_RAM;
        ram_late = bus.tstate inside {T3, TW} && dma_ready && ram_wait;
        if (cga_wait_en && bus.tstate == T2 && bus.ctype inside {CODE, MEMR, MEMW} && region == MEM_VRAM) begin
            regs_n.vram_wait = cga_waits(cga_phase + 4'd1);
        end
        if (bus.tstate inside {T3, TW} && regs.vram_wait != 4'd0) begin
            regs_n.vram_wait = regs.vram_wait - 4'd1;
        end
        xfer = bus.tstate inside {T3, TW} && bus_ready;

        // CPU Phase: reads of this cycle, the write of the last transfer, and the bus
        // status seen by the DMA logic
        mem_addr = bus.addr;
        mem_wdata = bus.wdata;
        ram_rd = xfer && bus.ctype inside {CODE, MEMR} && region == MEM_RAM;
        vram_rd = xfer && bus.ctype inside {CODE, MEMR} && region == MEM_VRAM;
        ram_wr = 1'b0;
        vram_wr = 1'b0;
        io.addr = bus.addr[3:0];
        io.rd = xfer && bus.ctype == IOR;
        io.wr = 1'b0;
        io.wdata = regs.wr_data;
        inta = xfer && bus.ctype == INTA;
        io_trace.port = bus.addr[15:0];

        if (regs.wr_pend) begin
            if (regs.wr_io) begin
                io_dev = io_decode(regs.wr_addr[9:0]);
                io.addr = regs.wr_addr[3:0];
                io.wr = 1'b1;
                io_trace.port = regs.wr_addr[15:0];
                if (io_dev == DEV_PAGE) begin
                    regs_n.page[page_channel(regs.wr_addr[2:0])] = regs.wr_data;
                end
                if (io_dev == DEV_NMI) begin
                    regs_n.nmi_en = regs.wr_data[7];
                end
            end
            else begin
                mem_addr = regs.wr_addr;
                mem_wdata = regs.wr_data;
                ram_wr = mem_decode(regs.wr_addr, ram_size) == MEM_RAM;
                vram_wr = mem_decode(regs.wr_addr, ram_size) == MEM_VRAM;
            end
        end
        regs_n.wr_pend = xfer && bus.ctype inside {MEMW, IOW};
        regs_n.wr_io = bus.ctype == IOW;
        regs_n.wr_addr = bus.addr;
        regs_n.wr_data = bus.wdata;

        unique case (bus.ctype)
            CODE, MEMR: begin
                bus_rdata = mem_rdata_of(region);
            end
            IOR: begin
                bus_rdata = io_rdata_of(io_dev);
            end
            INTA: begin
                bus_rdata = inta_rdata;
            end
            default: begin
                bus_rdata = 8'hFF;
            end
        endcase

        // The bus is passive from the transfer cycle until the cycle before the next T1,
        // where the CPU drives its status. A halt counts as passive.
        if (xfer) begin
            regs_n.poh = 1'b1;
        end
        if (bus_start) begin
            regs_n.poh = 1'b0;
        end

        // The I/O wait-state logic uses the latest bus cycle, which starts its count at T1
        if (bus.tstate == T1) begin
            cur_io = is_io;
            cur_dmac_wr = bus.ctype == IOW && bus.addr[9:5] == 5'd0;
            cur_cyc = 2'd0;
            regs_n.last_io = cur_io;
            regs_n.last_dmac_wr = cur_dmac_wr;
        end
        else begin
            cur_io = regs.last_io;
            cur_dmac_wr = regs.last_dmac_wr;
            cur_cyc = regs.bus_cyc;
        end
        ready_now = !cur_io || cur_cyc == 2'd3;
        regs_n.ready_io = ready_now;

        // Clocked Phase: PIT outputs, refresh request, and IRQ0. Timer 1 rising sets the
        // refresh request unless DACK0 is active.
        dack0 = regs.dma_state inside {D_S1, D_S2, D_S3};
        rise1 = 1'b0;
        irq0_mid = regs.irq0;
        if (pit_tick) begin
            rise1 = pit_out_next[1] && !regs.out1;
            regs_n.out1 = pit_out_next[1];
            regs_n.irq0 = pit_out_next[0];
        end
        irq0 = regs_n.irq0;
        if (rise1 && !dack0) begin
            regs_n.refresh = 1'b1;
        end
        dma_dreq0 = regs_n.refresh;

        // DMA states. An I/O write to the 8237 keeps the READY value of the cycle before
        // (the XT's fix that stops the DMA from starting during such a write).
        ready_fsm = cur_dmac_wr ? regs.ready_io : ready_now;
        lock = !lock_n;
        dma_hold_query = 1'b0;
        dma_service = 1'b0;
        dma_complete = 1'b0;
        dma_xfer = 1'b0;
        unique case (regs.dma_state)
            D_IDLE: begin
                dma_hold_query = 1'b1;
                if (dma_hrq) begin
                    regs_n.dma_state = D_DREQ;
                end
            end
            D_DREQ: begin
                regs_n.dma_state = D_HRQ;
            end
            D_HRQ: begin
                if ((regs_n.poh || regs.poh_prev) && !lock && ready_fsm) begin
                    regs_n.dma_state = D_AEN;
                end
            end
            D_AEN: begin
                regs_n.dma_state = D_S0;
            end
            D_S0: begin
                regs_n.refresh = 1'b0;
                regs_n.dma_state = D_S1;
            end
            D_S1: begin
                regs_n.dma_state = D_S2;
            end
            D_S2: begin
                // A floppy read transfer from RAM that is not ready yet stays in S2
                if (dma_channel == 2'd2 && dma_mem_read && dma_region == MEM_RAM && !ram_ready) begin
                    ram_late = 1'b1;
                end
                else begin
                    dma_xfer = dma_channel == 2'd2;
                    dma_service = 1'b1;
                    regs_n.dma_state = D_S3;
                end
            end
            D_S3: begin
                regs_n.dma_state = D_S4;
            end
            D_S4: begin
                dma_complete = 1'b1;
                regs_n.dma_state = D_DT1;
            end
            D_DT1: begin
                regs_n.dma_state = D_DT2;
            end
            D_DT2: begin
                regs_n.dma_state = D_DT3;
            end
            default: begin
                regs_n.dma_state = D_IDLE;
            end
        endcase
        regs_n.poh_prev = regs_n.poh;

        // Cycle count for the I/O wait state: restarts at T1 and after a DMA transfer
        if (bus.tstate == T1 || regs.dma_state == D_DT1) begin
            regs_n.bus_cyc = 2'd1;
        end
        else if (regs.bus_cyc != 2'd3) begin
            regs_n.bus_cyc = regs.bus_cyc + 2'd1;
        end

        // Floppy DMA: the address goes out in S1 for the memory's read, the transfer is in
        // S2. The DMA owns the memory bus, the CPU waits in T3 or Tw.
        if (regs.dma_state inside {D_S1, D_S2} && dma_channel == 2'd2) begin
            mem_addr = dma_mem_addr;
            ram_req = dma_mem_read && dma_region == MEM_RAM;
        end
        fdc_dma_wr = dma_xfer && dma_mem_read;
        fdc_dma_rd = dma_xfer && dma_mem_write;
        fdc_dma_wdata = 8'hFF;
        fdc_eop = dma_xfer && dma_tc;
        if (dma_xfer) begin
            mem_addr = dma_mem_addr;
            mem_wdata = fdc_dma_rdata;
            region = dma_region;
            fdc_dma_wdata = mem_rdata_of(region);
            ram_rd = dma_mem_read && region == MEM_RAM;
            ram_wr = dma_mem_write && region == MEM_RAM;
            vram_rd = dma_mem_read && region == MEM_VRAM;
            vram_wr = dma_mem_write && region == MEM_VRAM;
        end

        // No parity or I/O channel check source exists
        nmi = 1'b0;

        io_trace.valid = io.rd || io.wr;
        io_trace.write = io.wr;
        io_trace.mapped = io_dev != DEV_NONE;
        io_trace.data = io.wr ? regs.wr_data : bus_rdata;
    end

    // CGA wait states for a memory access by dot clock phase. The card serves the CPU in a
    // fixed slot of each 16-dot cycle: the wait is ((5 - phase) mod 16) + 9 dots, rounded
    // up to CPU cycles of three dots.
    function automatic logic [3:0] cga_waits(logic [3:0] phase);
        logic [4:0] dots;
        dots = {1'b0, 4'd5 - phase} + 5'd9;
        return 4'((dots + 5'd2) / 5'd3);
    endfunction

    // The XT decodes I/O address bits 9 to 0 only
    function automatic io_dev_t io_decode(logic [9:0] port);
        unique casez (port)
            10'b00_000?_????: begin
                return DEV_DMA;
            end
            10'b00_001?_????: begin
                return DEV_PIC;
            end
            10'b00_010?_????: begin
                return DEV_PIT;
            end
            10'b00_011?_????: begin
                return DEV_PPI;
            end
            10'h081, 10'h082, 10'h083, 10'h087: begin
                return DEV_PAGE;
            end
            10'b00_101?_????: begin
                return DEV_NMI;
            end
            10'b11_1101_????: begin
                return DEV_CGA;
            end
            10'b11_1111_0???: begin
                return DEV_FDC;
            end
            10'b11_0000_????: begin
                return DEV_IDE;
            end
            default: begin
                return DEV_NONE;
            end
        endcase
    endfunction

    function automatic mem_region_t mem_decode(logic [19:0] addr, logic [6:0] size);
        if (addr[19:14] < size) begin
            return MEM_RAM;
        end
        else if (addr[19:15] == 5'b10111) begin
            return MEM_VRAM;
        end
        else if (addr[19:12] inside {8'hC8, 8'hC9, 8'hCA}) begin
            return MEM_OPTROM;
        end
        else if (addr[19:13] == 7'b1111111) begin
            return MEM_ROM;
        end
        else begin
            return MEM_NONE;
        end
    endfunction

    // Page register ports in channel order: 87h, 83h, 81h, 82h
    function automatic logic [1:0] page_channel(logic [2:0] a);
        unique case (a)
            3'd7: begin
                return 2'd0;
            end
            3'd3: begin
                return 2'd1;
            end
            3'd1: begin
                return 2'd2;
            end
            default: begin // 82h
                return 2'd3;
            end
        endcase
    endfunction

    function automatic logic [7:0] mem_rdata_of(mem_region_t r);
        unique case (r)
            MEM_RAM: begin
                return ram_rdata;
            end
            MEM_VRAM: begin
                return vram_rdata;
            end
            MEM_OPTROM: begin
                return optrom_rdata;
            end
            MEM_ROM: begin
                return rom_rdata;
            end
            default: begin
                return 8'hFF;
            end
        endcase
    endfunction

    function automatic logic [7:0] io_rdata_of(io_dev_t d);
        unique case (d)
            DEV_DMA: begin
                return dma_rdata;
            end
            DEV_PIC: begin
                return pic_rdata;
            end
            DEV_PIT: begin
                return pit_rdata;
            end
            DEV_PPI: begin
                return ppi_rdata;
            end
            DEV_PAGE: begin
                return regs.page[page_channel(bus.addr[2:0])];
            end
            DEV_CGA: begin
                return cga_rdata;
            end
            DEV_FDC: begin
                return fdc_rdata;
            end
            DEV_IDE: begin
                return ide_rdata;
            end
            default: begin // Unmapped and write-only ports
                return 8'hFF;
            end
        endcase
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
