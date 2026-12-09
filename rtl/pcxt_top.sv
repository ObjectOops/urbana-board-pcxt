// Top level for the Urbana Board: the PC/XT (8088, motherboard, CGA) with its memory, the
// CGA picture on HDMI, the PC speaker on the audio jack, and the MicroBlaze with its USB
// host and flash peripherals and the PC register block.
//
// Buttons: BTN0 = PC reset, BTN3 = MicroBlaze (and DDR3) reset.
// Seven-segment: display 1 = CPU bus address bits 19 to 4, display 0 = count of RAM reads
// that missed their deadline (DDR3; always 0 with block RAM).
// LEDs: 0 to 2 = clocks locked (system, PC, HDMI), 3 = memory ready (DDR3 calibrated),
// 4 = PC in reset, 5 = speaker, 15 to 6 = MicroBlaze LED register.
// The MicroBlaze sets the speaker volume, the video window, the disks, and the keyboard
// (pcxt_mmio).
`include "pcxt_config.svh"
module pcxt_top import cpu8088_pkg::*, periph_pkg::*; (
    input  logic        clk_100MHz,
    input  logic [3:0]  BTN,
    input  logic [15:0] SW,
    output logic [15:0] LED,
    output logic [3:0]  D0_AN,
    output logic [7:0]  D0_SEG,
    output logic [3:0]  D1_AN,
    output logic [7:0]  D1_SEG,

    // HDMI (TMDS)
    output logic        hdmi_tmds_clk_p,
    output logic        hdmi_tmds_clk_n,
    output logic [2:0]  hdmi_tmds_data_p,
    output logic [2:0]  hdmi_tmds_data_n,

    // Audio jack
    output logic        SPKL,
    output logic        SPKR,

    // USB host controller (MAX3421E)
    input  logic        USB_SPI_MISO,
    output logic        USB_SPI_MOSI,
    output logic        USB_SPI_CCLK,
    output logic        USB_SS_B,
    output logic        USB_RESET_B,
    input  logic        USB_INT,

    // Configuration flash; its clock goes through STARTUPE2 inside the SPI controller
    inout  wire  [3:0]  QSPI_DQ,
    inout  wire         QSPI_CS_B,

`ifdef PCXT_MEM_DDR3
    // DDR3 and its 100 MHz differential clock
    input  logic        sys_clk_p,
    input  logic        sys_clk_n,
    inout  wire  [15:0] ddr3_dq,
    inout  wire  [1:0]  ddr3_dqs_n,
    inout  wire  [1:0]  ddr3_dqs_p,
    output logic [12:0] ddr3_addr,
    output logic [2:0]  ddr3_ba,
    output logic        ddr3_ras_n,
    output logic        ddr3_cas_n,
    output logic        ddr3_we_n,
    output logic        ddr3_reset_n,
    output logic [0:0]  ddr3_ck_p,
    output logic [0:0]  ddr3_ck_n,
    output logic [0:0]  ddr3_cke,
    output logic [1:0]  ddr3_dm,
    output logic [0:0]  ddr3_odt,
`endif

    // UART through the USB-JTAG bridge
    input  logic        UART_RXD,
    output logic        UART_TXD
);
    // Clocks: clk_sys 100 MHz (MicroBlaze), clk_ref_200 (DDR3 reference), clk_pc 28.636 MHz
    // (the PC/XT), clk_hdmi and clk_hdmi_x5 (pixel clock and five times it)
    logic clk_sys, clk_ref_200, sys_locked, clk_pc, pc_locked, clk_hdmi, clk_hdmi_x5, hdmi_locked;
    logic sys_aresetn;

    // PC clock domain
    logic        pc_por, pc_rst, ce, mem_ready;

    // PC register block (AXI4-Lite)
    logic [31:0] axi_awaddr, axi_wdata, axi_araddr, axi_rdata;
    logic [3:0]  axi_wstrb;
    logic [2:0]  axi_awprot, axi_arprot;
    logic [1:0]  axi_bresp, axi_rresp;
    logic        axi_awvalid, axi_awready, axi_wvalid, axi_wready, axi_bvalid, axi_bready;
    logic        axi_arvalid, axi_arready, axi_rvalid, axi_rready;
    logic [31:0] hex_value;
    logic [15:0] mmio_led;

    // Controls and mailboxes from the MicroBlaze (PC clock domain)
    logic        kbd_valid, pc_hold, cga_wait_en, ide_enable;
    logic [7:0]  kbd_data;
    logic [3:0]  volume;
    logic [6:0]  win_col;
    logic [9:0]  win_line;
    logic [1:0]  fd_present, fd_wp;
    logic [1:0][7:0] fd_cyls, fd_sectors;
    logic [1:0][1:0] fd_heads;
    logic        fdc_req, fdc_busy, fdc_req_write;
    logic [1:0]  fdc_req_drive;
    logic [11:0] fdc_req_sector;
    logic        ide_req, ide_busy, ide_req_kind, ide_resp_host_writes;
    logic [55:0] ide_req_taskfile;
    logic [7:0]  ide_resp_status, ide_resp_error;
    logic        fdc_buf_en, fdc_buf_we, ide_buf_en, ide_buf_we;
    logic [8:0]  buf_addr;
    logic [7:0]  buf_wdata, fdc_buf_rdata, ide_buf_rdata;

    // Flash pins as tristate triples
    logic [3:0]  qspi_i, qspi_o, qspi_t;
    logic        qspi_ss_i, qspi_ss_o, qspi_ss_t;

    // USB
    logic        usb_rst;
    logic [31:0] usb_keycode0, usb_keycode1;

    // PC/XT system and memory
    logic [19:0] mem_addr;
    logic [7:0]  mem_wdata, ram_rdata, vram_rdata, rom_rdata, optrom_rdata, cga_rdata;
    logic        ram_rd, ram_wr, ram_req, ram_ready, ram_late, vram_rd, vram_wr;
    io_req_t     cga_io;
    cpu_bus_t    cpu_bus;
    io_trace_t   io_trace;
    logic        speaker;
    logic        kbd_pop;

    // CGA
    logic [3:0]       cga_phase;
    logic             pix_valid, pix_wide;
    logic [6:0]       pix_col;
    logic [9:0]       pix_line;
    logic [15:0][3:0] pix;
    logic [23:0]      pix_rgb;
    logic             vde, hsync_n, vsync_n;

    // Display of the PC clock domain
    logic [15:0] addr_shown = '0;
    logic [15:0] late_count = '0;

    mb_block u_mb (
        .clk_100MHz(clk_100MHz),
        .reset_rtl_0(!BTN[3]),
        .uart_rtl_0_rxd(UART_RXD),
        .uart_rtl_0_txd(UART_TXD),
        .clk_sys(clk_sys),
        .clk_ref_200(clk_ref_200),
        .clk_locked(sys_locked),
        .sys_aresetn(sys_aresetn),
        .gpio_usb_int_tri_i(USB_INT),
        .gpio_usb_rst_tri_o(usb_rst),
        .gpio_usb_keycode_0_tri_o(usb_keycode0),
        .gpio_usb_keycode_1_tri_o(usb_keycode1),
        .usb_spi_miso(USB_SPI_MISO),
        .usb_spi_mosi(USB_SPI_MOSI),
        .usb_spi_sclk(USB_SPI_CCLK),
        .usb_spi_ss(USB_SS_B),
        .qspi_flash_io0_i(qspi_i[0]),
        .qspi_flash_io0_o(qspi_o[0]),
        .qspi_flash_io0_t(qspi_t[0]),
        .qspi_flash_io1_i(qspi_i[1]),
        .qspi_flash_io1_o(qspi_o[1]),
        .qspi_flash_io1_t(qspi_t[1]),
        .qspi_flash_io2_i(qspi_i[2]),
        .qspi_flash_io2_o(qspi_o[2]),
        .qspi_flash_io2_t(qspi_t[2]),
        .qspi_flash_io3_i(qspi_i[3]),
        .qspi_flash_io3_o(qspi_o[3]),
        .qspi_flash_io3_t(qspi_t[3]),
        .qspi_flash_ss_i(qspi_ss_i),
        .qspi_flash_ss_o(qspi_ss_o),
        .qspi_flash_ss_t(qspi_ss_t),
        .M_AXI_PC_awaddr(axi_awaddr),
        .M_AXI_PC_awprot(axi_awprot),
        .M_AXI_PC_awvalid(axi_awvalid),
        .M_AXI_PC_awready(axi_awready),
        .M_AXI_PC_wdata(axi_wdata),
        .M_AXI_PC_wstrb(axi_wstrb),
        .M_AXI_PC_wvalid(axi_wvalid),
        .M_AXI_PC_wready(axi_wready),
        .M_AXI_PC_bresp(axi_bresp),
        .M_AXI_PC_bvalid(axi_bvalid),
        .M_AXI_PC_bready(axi_bready),
        .M_AXI_PC_araddr(axi_araddr),
        .M_AXI_PC_arprot(axi_arprot),
        .M_AXI_PC_arvalid(axi_arvalid),
        .M_AXI_PC_arready(axi_arready),
        .M_AXI_PC_rdata(axi_rdata),
        .M_AXI_PC_rresp(axi_rresp),
        .M_AXI_PC_rvalid(axi_rvalid),
        .M_AXI_PC_rready(axi_rready)
    );

    // Flash pin buffers
    for (genvar i = 0; i < 4; i++) begin : g_qspi
        IOBUF u_iobuf (.I(qspi_o[i]), .O(qspi_i[i]), .T(qspi_t[i]), .IO(QSPI_DQ[i]));
    end

    IOBUF u_qspi_ss (.I(qspi_ss_o), .O(qspi_ss_i), .T(qspi_ss_t), .IO(QSPI_CS_B));

    clk_wiz_pc u_clk_pc (
        .clk_in1(clk_sys),
        .reset(!sys_locked),
        .clk_out1(clk_pc),
        .locked(pc_locked)
    );

    clk_wiz_hdmi u_clk_hdmi (
        .clk_in1(clk_sys),
        .reset(!sys_locked),
        .clk_out1(clk_hdmi),
        .clk_out2(clk_hdmi_x5),
        .locked(hdmi_locked)
    );

    pcxt_clkrst u_clkrst (
        .clk(clk_pc),
        .locked(pc_locked),
        .btn(BTN[0]),
        .mb_rst(pc_hold),
        .mem_ready(mem_ready),
        .por(pc_por),
        .rst(pc_rst),
        .ce(ce)
    );

    pcxt_mmio u_mmio (
        .aclk(clk_sys),
        .aresetn(sys_aresetn),
        .awaddr(axi_awaddr[15:0]),
        .awvalid(axi_awvalid),
        .awready(axi_awready),
        .wdata(axi_wdata),
        .wvalid(axi_wvalid),
        .wready(axi_wready),
        .bresp(axi_bresp),
        .bvalid(axi_bvalid),
        .bready(axi_bready),
        .araddr(axi_araddr[15:0]),
        .arvalid(axi_arvalid),
        .arready(axi_arready),
        .rdata(axi_rdata),
        .rresp(axi_rresp),
        .rvalid(axi_rvalid),
        .rready(axi_rready),
        .sw(SW),
        .btn(BTN),
        .hex(hex_value),
        .led(mmio_led),
        .clk_pc(clk_pc),
        .ce(ce),
        .kbd_valid(kbd_valid),
        .kbd_data(kbd_data),
        .kbd_pop(kbd_pop),
        .pc_hold(pc_hold),
        .cga_wait_en(cga_wait_en),
        .ide_enable(ide_enable),
        .volume(volume),
        .win_col(win_col),
        .win_line(win_line),
        .fd_present(fd_present),
        .fd_wp(fd_wp),
        .fd_cyls(fd_cyls),
        .fd_heads(fd_heads),
        .fd_sectors(fd_sectors),
        .fdc_req(fdc_req),
        .fdc_busy(fdc_busy),
        .fdc_req_write(fdc_req_write),
        .fdc_req_drive(fdc_req_drive),
        .fdc_req_sector(fdc_req_sector),
        .ide_req(ide_req),
        .ide_busy(ide_busy),
        .ide_req_kind(ide_req_kind),
        .ide_req_taskfile(ide_req_taskfile),
        .ide_resp_status(ide_resp_status),
        .ide_resp_error(ide_resp_error),
        .ide_resp_host_writes(ide_resp_host_writes),
        .fdc_buf_en(fdc_buf_en),
        .fdc_buf_we(fdc_buf_we),
        .ide_buf_en(ide_buf_en),
        .ide_buf_we(ide_buf_we),
        .buf_addr(buf_addr),
        .buf_wdata(buf_wdata),
        .fdc_buf_rdata(fdc_buf_rdata),
        .ide_buf_rdata(ide_buf_rdata)
    );

    pcxt_system u_sys (
        .clk(clk_pc),
        .ce(ce),
        .rst(pc_rst),
        .ram_size(`PCXT_RAM_BLOCKS),
        .switches(`PCXT_SWITCHES),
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
        .cga_io(cga_io),
        .cga_rdata(cga_rdata),
        .cga_phase(cga_phase),
        .cga_wait_en(cga_wait_en),
        .kbd_valid(kbd_valid),
        .kbd_data(kbd_data),
        .kbd_pop(kbd_pop),
        .speaker(speaker),
        .fd_present(fd_present),
        .fd_wp(fd_wp),
        .fd_cyls(fd_cyls),
        .fd_heads(fd_heads),
        .fd_sectors(fd_sectors),
        .fdc_req(fdc_req),
        .fdc_busy(fdc_busy),
        .fdc_req_write(fdc_req_write),
        .fdc_req_drive(fdc_req_drive),
        .fdc_req_sector(fdc_req_sector),
        .ide_enable(ide_enable),
        .ide_req(ide_req),
        .ide_busy(ide_busy),
        .ide_req_kind(ide_req_kind),
        .ide_req_taskfile(ide_req_taskfile),
        .ide_resp_status(ide_resp_status),
        .ide_resp_error(ide_resp_error),
        .ide_resp_host_writes(ide_resp_host_writes),
        .buf_clk(clk_sys),
        .fdc_buf_en(fdc_buf_en),
        .fdc_buf_we(fdc_buf_we),
        .ide_buf_en(ide_buf_en),
        .ide_buf_we(ide_buf_we),
        .buf_addr(buf_addr),
        .buf_wdata(buf_wdata),
        .fdc_buf_rdata(fdc_buf_rdata),
        .ide_buf_rdata(ide_buf_rdata),
        .cpu_bus(cpu_bus),
        .io_trace(io_trace)
    );

`ifdef PCXT_MEM_DDR3
    logic calib_done;

    pcxt_mem_ddr3 u_mem (
        .clk(clk_pc),
        .ce(ce),
        .rst(pc_rst),
        .por(pc_por),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .ram_wr(ram_wr),
        .ram_req(ram_req),
        .ram_rdata(ram_rdata),
        .ram_ready(ram_ready),
        .clk_ref_200(clk_ref_200),
        .mig_rst(!sys_locked || BTN[3]),
        .calib_done(calib_done),
        .sys_clk_p(sys_clk_p),
        .sys_clk_n(sys_clk_n),
        .ddr3_dq(ddr3_dq),
        .ddr3_dqs_n(ddr3_dqs_n),
        .ddr3_dqs_p(ddr3_dqs_p),
        .ddr3_addr(ddr3_addr),
        .ddr3_ba(ddr3_ba),
        .ddr3_ras_n(ddr3_ras_n),
        .ddr3_cas_n(ddr3_cas_n),
        .ddr3_we_n(ddr3_we_n),
        .ddr3_reset_n(ddr3_reset_n),
        .ddr3_ck_p(ddr3_ck_p),
        .ddr3_ck_n(ddr3_ck_n),
        .ddr3_cke(ddr3_cke),
        .ddr3_dm(ddr3_dm),
        .ddr3_odt(ddr3_odt)
    );

    // Pure wiring: the PC waits for DDR3 calibration (synchronized in pcxt_clkrst)
    assign mem_ready = calib_done;
`else
    pcxt_mem_bram u_mem (
        .clk(clk_pc),
        .ce(ce),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .ram_wr(ram_wr),
        .ram_rdata(ram_rdata),
        .ram_ready(ram_ready)
    );

    // Pure wiring: block RAM needs no initialization
    assign mem_ready = 1'b1;
`endif

    // BIOS ROM at FE000h: block memory IP, address read at the end of each CPU cycle
    bios_rom u_bios (
        .clka(clk_pc),
        .ena(ce),
        .addra(mem_addr[12:0]),
        .douta(rom_rdata)
    );

    // Hard disk option ROM at C8000h to CAFFFh (XTIDE Universal BIOS, 12 KB): block memory IP,
    // as the BIOS ROM
    xub_rom u_xub (
        .clka(clk_pc),
        .ena(ce),
        .addra(mem_addr[13:0]),
        .douta(optrom_rdata)
    );

    cga u_cga (
        .clk(clk_pc),
        .ce(ce),
        .rst(pc_rst),
        .vram_addr(mem_addr[13:0]),
        .vram_wr(vram_wr),
        .vram_wdata(mem_wdata),
        .vram_rdata(vram_rdata),
        .io(cga_io),
        .io_rdata(cga_rdata),
        .dot_phase(cga_phase),
        .pix_valid(pix_valid),
        .pix_col(pix_col),
        .pix_line(pix_line),
        .pix_wide(pix_wide),
        .pix(pix)
    );

    cga_scan u_scan (
        .clk(clk_pc),
        .ce(ce),
        .pix_valid(pix_valid),
        .pix_col(pix_col),
        .pix_line(pix_line),
        .pix_wide(pix_wide),
        .pix(pix),
        .win_col(win_col),
        .win_line(win_line),
        .vclk(clk_hdmi),
        .vrst(!hdmi_locked),
        .rgb(pix_rgb),
        .hsync_n(hsync_n),
        .vsync_n(vsync_n),
        .de(vde)
    );

    hdmi_tx_v1_0 #(
        .MODE("DVI"),
        .C_DATA_WIDTH(24)
    ) u_hdmi (
        .pix_clk(clk_hdmi),
        .pix_clkx5(clk_hdmi_x5),
        .pix_clk_locked(hdmi_locked),
        .rst(1'b0),
        .pix_data(pix_rgb),
        .hsync(hsync_n),
        .vsync(vsync_n),
        .vde(vde),
        .aux0_din(4'd0),
        .aux1_din(4'd0),
        .aux2_din(4'd0),
        .ade(1'b0),
        .TMDS_CLK_P(hdmi_tmds_clk_p),
        .TMDS_CLK_N(hdmi_tmds_clk_n),
        .TMDS_DATA_P(hdmi_tmds_data_p),
        .TMDS_DATA_N(hdmi_tmds_data_n)
    );

    speaker_pwm u_spk (
        .clk(clk_pc),
        .rst(pc_rst),
        .speaker(speaker),
        .volume(volume),
        .out(SPKL)
    );

    // Displays of the PC clock domain: the CPU address at each T1, and the late RAM reads
    always_ff @(posedge clk_pc) begin
        if (ce && cpu_bus.tstate == T1) begin
            addr_shown <= cpu_bus.addr[19:4];
        end
        if (pc_por) begin
            late_count <= '0;
        end
        else if (ce && ram_late && late_count != 16'hFFFF) begin
            late_count <= late_count + 16'd1;
        end
    end

    hex_driver u_hex0 (
        .clk(clk_pc),
        .rst(pc_por),
        .value(late_count),
        .dp(4'b0000),
        .seg_n(D0_SEG),
        .an_n(D0_AN)
    );

    hex_driver u_hex1 (
        .clk(clk_pc),
        .rst(pc_por),
        .value(addr_shown),
        .dp(4'b0000),
        .seg_n(D1_SEG),
        .an_n(D1_AN)
    );

    // Pure wiring of board outputs
    always_comb begin
        SPKR = SPKL;
        USB_RESET_B = usb_rst;
        LED = {mmio_led[15:6], speaker, pc_rst, mem_ready, hdmi_locked, pc_locked, sys_locked};
    end

endmodule
