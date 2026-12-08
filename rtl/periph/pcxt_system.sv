// PC/XT 5160 system: the 8088 core, the system bus, and the motherboard peripherals.
// Memory and the CGA card are outside: RAM, video RAM, and ROM through the memory
// ports, CGA registers through the CGA I/O port. The keyboard is a scancode stream.
// Memories read mem_addr at the end of each cycle and answer in the next, see pcxt_bus.
module pcxt_system import cpu8088_pkg::*, periph_pkg::*; (
    input  logic        clk,
    input  logic        ce,       // One CPU cycle per pulse
    input  logic        rst,      // Synchronous, active high
    input  logic [6:0]  ram_size, // Conventional RAM in 16 KB blocks
    input  logic [7:0]  switches, // SW1, bit 0 = switch 1, 1 = off

    // Memory
    output logic [19:0] mem_addr,
    output logic [7:0]  mem_wdata,
    output logic        ram_rd, ram_wr,
    input  logic [7:0]  ram_rdata,
    output logic        ram_req,
    input  logic        ram_ready,
    output logic        ram_late,
    output logic        vram_rd, vram_wr,
    input  logic [7:0]  vram_rdata,
    input  logic [7:0]  rom_rdata,

    // CGA registers and dot clock phase
    output io_req_t     cga_io,
    input  logic [7:0]  cga_rdata,
    input  logic [3:0]  cga_phase,
    input  logic        cga_wait_en, // CGA video RAM wait states, see pcxt_bus

    // Keyboard: kbd_pop takes kbd_data while kbd_valid
    input  logic        kbd_valid,
    input  logic [7:0]  kbd_data,
    output logic        kbd_pop,

    output logic        speaker,

    // Floppy images: see fdc765
    input  logic [3:0]  disk_present,
    input  logic [3:0]  disk_wp,
    input  logic [7:0]  disk_cyls,
    input  logic [1:0]  disk_heads,
    input  logic [7:0]  disk_sectors,
    output logic [1:0]  disk_drive,
    output logic [20:0] disk_offset,
    output logic        disk_rd,
    input  logic [7:0]  disk_rdata,
    output logic        disk_wr,
    output logic [7:0]  disk_wdata,

    // Observation
    output cpu_bus_t  cpu_bus,
    output io_trace_t io_trace
);
    // CPU
    cpu_bus_t   bus;
    logic [7:0] bus_rdata;
    logic       bus_ready, intr, nmi, lock_n, bus_start;
    qs_t        qs;

    // Bus
    io_req_t io;
    io_dev_t io_dev;
    logic    inta, pit_tick, slow_tick, irq0_mid, irq0;

    // DMA
    logic [7:0]  dma_rdata, fdc_dma_wdata;
    logic        dma_dreq0, dma_hold_query, dma_hrq, dma_service, dma_complete;
    logic [1:0]  dma_channel;
    logic [15:0] dma_addr;
    logic        dma_mem_read, dma_mem_write, dma_tc;
    logic        fdc_dma_wr, fdc_dma_rd, fdc_eop;
    logic [7:0]  fdc_rdata, fdc_dma_rdata;
    logic        fdc_irq_mid, fdc_irq, fdc_drq;

    // Peripherals
    logic [7:0] pic_rdata, inta_rdata, pit_rdata, ppi_rdata, irq_mid, irq;
    logic [2:0] pit_out, pit_out_next;
    logic       timer2_gate, irq1_mid, irq1;

    cpu8088_core u_cpu (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .bus(bus),
        .bus_rdata(bus_rdata),
        .bus_ready(bus_ready),
        .qs(qs),
        .lock_n(lock_n),
        .bus_start(bus_start),
        .intr(intr),
        .nmi(nmi),
        .test_n(1'b0)
    );

    pcxt_bus u_bus (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .ram_size(ram_size),
        .bus(bus),
        .bus_start(bus_start),
        .lock_n(lock_n),
        .bus_rdata(bus_rdata),
        .bus_ready(bus_ready),
        .nmi(nmi),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .ram_rd(ram_rd),
        .ram_wr(ram_wr),
        .ram_rdata(ram_rdata),
        .ram_req(ram_req),
        .ram_ready(ram_ready),
        .ram_late(ram_late),
        .vram_rd(vram_rd),
        .vram_wr(vram_wr),
        .vram_rdata(vram_rdata),
        .rom_rdata(rom_rdata),
        .cga_phase(cga_phase),
        .cga_wait_en(cga_wait_en),
        .io(io),
        .io_dev(io_dev),
        .dma_rdata(dma_rdata),
        .pic_rdata(pic_rdata),
        .pit_rdata(pit_rdata),
        .ppi_rdata(ppi_rdata),
        .cga_rdata(cga_rdata),
        .fdc_rdata(fdc_rdata),
        .inta_rdata(inta_rdata),
        .inta(inta),
        .pit_tick(pit_tick),
        .slow_tick(slow_tick),
        .pit_out_next(pit_out_next[1:0]),
        .irq0_mid(irq0_mid),
        .irq0(irq0),
        .dma_dreq0(dma_dreq0),
        .dma_hold_query(dma_hold_query),
        .dma_hrq(dma_hrq),
        .dma_service(dma_service),
        .dma_complete(dma_complete),
        .dma_channel(dma_channel),
        .dma_addr(dma_addr),
        .dma_mem_read(dma_mem_read),
        .dma_mem_write(dma_mem_write),
        .dma_tc(dma_tc),
        .fdc_dma_wr(fdc_dma_wr),
        .fdc_dma_wdata(fdc_dma_wdata),
        .fdc_dma_rd(fdc_dma_rd),
        .fdc_dma_rdata(fdc_dma_rdata),
        .fdc_eop(fdc_eop),
        .io_trace(io_trace)
    );

    // DREQ0 is the refresh request, DREQ2 the floppy controller
    dma8237 u_dma (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .cs(io_dev == DEV_DMA),
        .io(io),
        .rdata(dma_rdata),
        .dreq({1'b0, fdc_drq, 1'b0, dma_dreq0}),
        .hold_query(dma_hold_query),
        .hrq(dma_hrq),
        .service(dma_service),
        .complete(dma_complete),
        .channel(dma_channel),
        .addr(dma_addr),
        .mem_read(dma_mem_read),
        .mem_write(dma_mem_write),
        .tc(dma_tc)
    );

    pic8259 u_pic (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .cs(io_dev == DEV_PIC),
        .io(io),
        .rdata(pic_rdata),
        .inta(inta),
        .inta_rdata(inta_rdata),
        .irq_mid(irq_mid),
        .irq(irq),
        .intr(intr)
    );

    // Gates 0 and 1 are tied high, gate 2 is PPI port B bit 0
    pit8253 u_pit (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .tick(pit_tick),
        .cs(io_dev == DEV_PIT),
        .io(io),
        .rdata(pit_rdata),
        .gate({timer2_gate, 2'b11}),
        .out(pit_out),
        .out_next(pit_out_next)
    );

    ppi8255 u_ppi (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .slow_tick(slow_tick),
        .cs(io_dev == DEV_PPI),
        .io(io),
        .rdata(ppi_rdata),
        .switches(switches),
        .timer2_out(pit_out[2]),
        .timer2_next(pit_out_next[2]),
        .timer2_gate(timer2_gate),
        .speaker(speaker),
        .irq1_mid(irq1_mid),
        .irq1(irq1),
        .kbd_valid(kbd_valid),
        .kbd_data(kbd_data),
        .kbd_pop(kbd_pop)
    );

    fdc765 u_fdc (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .slow_tick(slow_tick),
        .cs(io_dev == DEV_FDC),
        .io(io),
        .rdata(fdc_rdata),
        .irq_mid(fdc_irq_mid),
        .irq(fdc_irq),
        .drq_mid(fdc_drq),
        .dma_wr(fdc_dma_wr),
        .dma_wdata(fdc_dma_wdata),
        .dma_rd(fdc_dma_rd),
        .dma_rdata(fdc_dma_rdata),
        .dma_eop(fdc_eop),
        .disk_present(disk_present),
        .disk_wp(disk_wp),
        .disk_cyls(disk_cyls),
        .disk_heads(disk_heads),
        .disk_sectors(disk_sectors),
        .disk_drive(disk_drive),
        .disk_offset(disk_offset),
        .disk_rd(disk_rd),
        .disk_rdata(disk_rdata),
        .disk_wr(disk_wr),
        .disk_wdata(disk_wdata)
    );

    // Interrupt requests: IRQ0 = timer 0, IRQ1 = keyboard, IRQ6 = floppy. Device selects: the CGA
    // strobes are true only when the CGA is addressed.
    always_comb begin
        irq_mid = {1'b0, fdc_irq_mid, 4'b0000, irq1_mid, irq0_mid};
        irq = {1'b0, fdc_irq, 4'b0000, irq1, irq0};
        cga_io = io;
        cga_io.rd = io.rd && io_dev == DEV_CGA;
        cga_io.wr = io.wr && io_dev == DEV_CGA;
        cpu_bus = bus;
    end

endmodule
