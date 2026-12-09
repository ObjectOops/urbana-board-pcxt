// PC/XT 5160 system: the 8088 core, the system bus, the motherboard peripherals, and the
// disk controllers (floppy with its disk bridge, XT-IDE) whose disks the MicroBlaze serves
// through two mailboxes. Memory and the CGA card are outside: RAM, video RAM, and ROMs
// through the memory ports, CGA registers through the CGA I/O port. The keyboard is a
// scancode stream. Memories read mem_addr at the end of each cycle and answer in the next,
// see pcxt_bus.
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
    input  logic [7:0]  optrom_rdata, // Hard disk option ROM, C8000h to CAFFFh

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

    // Floppy drives A and B: disk present, write protected, geometry
    input  logic [1:0]       fd_present,
    input  logic [1:0]       fd_wp,
    input  logic [1:0][7:0]  fd_cyls,
    input  logic [1:0][1:0]  fd_heads,
    input  logic [1:0][7:0]  fd_sectors,

    // Floppy mailbox, see fdc_disk_bridge
    output logic        fdc_req,
    input  logic        fdc_busy,
    output logic        fdc_req_write,
    output logic [1:0]  fdc_req_drive,
    output logic [11:0] fdc_req_sector,

    // Hard disk, see xtide
    input  logic        ide_enable,
    output logic        ide_req,
    input  logic        ide_busy,
    output logic        ide_req_kind,
    output logic [55:0] ide_req_taskfile,
    input  logic [7:0]  ide_resp_status,
    input  logic [7:0]  ide_resp_error,
    input  logic        ide_resp_host_writes,

    // MicroBlaze ports of the two sector buffers
    input  logic        buf_clk,
    input  logic        fdc_buf_en, fdc_buf_we,
    input  logic        ide_buf_en, ide_buf_we,
    input  logic [8:0]  buf_addr,
    input  logic [7:0]  buf_wdata,
    output logic [7:0]  fdc_buf_rdata,
    output logic [7:0]  ide_buf_rdata,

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

    // Floppy disk port and hard disk
    logic [1:0]  disk_drive, disk_op;
    logic [20:0] disk_offset;
    logic        disk_rd, disk_wr, disk_ready;
    logic [7:0]  disk_rdata, disk_wdata, disk_cyls, disk_sectors, ide_rdata;
    logic [1:0]  disk_heads;

    // Settings from the MicroBlaze (synchronized outside, changing rarely), stored at clock
    // enables so that the logic behind them is clock-enabled logic like the rest
    typedef struct packed {
        logic            cga_wait_en;
        logic            ide_enable;
        logic [1:0]      fd_present;
        logic [1:0]      fd_wp;
        logic [1:0][7:0] fd_cyls;
        logic [1:0][1:0] fd_heads;
        logic [1:0][7:0] fd_sectors;
    } cfg_t;

    cfg_t cfg;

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
        .optrom_rdata(optrom_rdata),
        .cga_phase(cga_phase),
        .cga_wait_en(cfg.cga_wait_en),
        .io(io),
        .io_dev(io_dev),
        .dma_rdata(dma_rdata),
        .pic_rdata(pic_rdata),
        .pit_rdata(pit_rdata),
        .ppi_rdata(ppi_rdata),
        .cga_rdata(cga_rdata),
        .fdc_rdata(fdc_rdata),
        .ide_rdata(ide_rdata),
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
        .disk_present({2'b00, cfg.fd_present}),
        .disk_wp({2'b00, cfg.fd_wp}),
        .disk_cyls(disk_cyls),
        .disk_heads(disk_heads),
        .disk_sectors(disk_sectors),
        .disk_drive(disk_drive),
        .disk_offset(disk_offset),
        .disk_op(disk_op),
        .disk_ready(disk_ready),
        .disk_rd(disk_rd),
        .disk_rdata(disk_rdata),
        .disk_wr(disk_wr),
        .disk_wdata(disk_wdata)
    );

    fdc_disk_bridge u_disk (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .disk_drive(disk_drive),
        .disk_offset(disk_offset),
        .disk_op(disk_op),
        .disk_wr(disk_wr),
        .disk_wdata(disk_wdata),
        .disk_rdata(disk_rdata),
        .disk_ready(disk_ready),
        .req(fdc_req),
        .busy(fdc_busy),
        .req_write(fdc_req_write),
        .req_drive(fdc_req_drive),
        .req_sector(fdc_req_sector),
        .buf_clk(buf_clk),
        .buf_en(fdc_buf_en),
        .buf_we(fdc_buf_we),
        .buf_addr(buf_addr),
        .buf_wdata(buf_wdata),
        .buf_rdata(fdc_buf_rdata)
    );

    xtide u_ide (
        .clk(clk),
        .ce(ce),
        .rst(rst),
        .enable(cfg.ide_enable),
        .cs(io_dev == DEV_IDE),
        .io(io),
        .rdata(ide_rdata),
        .req(ide_req),
        .busy(ide_busy),
        .req_kind(ide_req_kind),
        .req_taskfile(ide_req_taskfile),
        .resp_status(ide_resp_status),
        .resp_error(ide_resp_error),
        .resp_host_writes(ide_resp_host_writes),
        .buf_clk(buf_clk),
        .buf_en(ide_buf_en),
        .buf_we(ide_buf_we),
        .buf_addr(buf_addr),
        .buf_wdata(buf_wdata),
        .buf_rdata(ide_buf_rdata)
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
        // The floppy controller sees the geometry of the drive it has selected (drives C
        // and D are absent)
        disk_cyls = cfg.fd_cyls[disk_drive[0]];
        disk_heads = cfg.fd_heads[disk_drive[0]];
        disk_sectors = cfg.fd_sectors[disk_drive[0]];
    end

    always_ff @(posedge clk) begin
        if (ce) begin
            cfg <= '{cga_wait_en: cga_wait_en, ide_enable: ide_enable, fd_present: fd_present, fd_wp: fd_wp,
                     fd_cyls: fd_cyls, fd_heads: fd_heads, fd_sectors: fd_sectors};
        end
    end

endmodule
