// Top level for the Urbana Board.
//
// Board bring-up version: the MicroBlaze with its USB and flash peripherals and the PC
// register block, the PC clock, an HDMI test pattern (the 16 CGA colors), the seven-
// segment displays, and a speaker test tone. The PC/XT system is not connected yet.
//
// Buttons: BTN0 = PC reset, BTN1 = test tone, BTN3 = MicroBlaze reset.
`include "pcxt_config.svh"
module pcxt_top import video_pkg::*; (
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

    // UART through the USB-JTAG bridge
    input  logic        UART_RXD,
    output logic        UART_TXD
);
    // Clocks: clk_sys 100 MHz (MicroBlaze), clk_ref_200 (DDR3 reference), clk_pc 28.636 MHz
    // (the PC/XT), clk_hdmi and clk_hdmi_x5 (pixel clock and five times it)
    logic clk_sys, clk_ref_200, sys_locked, clk_pc, pc_locked, clk_hdmi, clk_hdmi_x5, hdmi_locked;
    logic sys_aresetn;

    // PC register block (AXI4-Lite)
    logic [31:0] axi_awaddr, axi_wdata, axi_araddr, axi_rdata;
    logic [3:0]  axi_wstrb;
    logic [2:0]  axi_awprot, axi_arprot;
    logic [1:0]  axi_bresp, axi_rresp;
    logic        axi_awvalid, axi_awready, axi_wvalid, axi_wready, axi_bvalid, axi_bready;
    logic        axi_arvalid, axi_arready, axi_rvalid, axi_rready;
    logic [31:0] hex_value;
    logic [15:0] mmio_led;

    // Flash pins as tristate triples
    logic [3:0]  qspi_i, qspi_o, qspi_t;
    logic        qspi_ss_i, qspi_ss_o, qspi_ss_t;

    // USB
    logic        usb_rst;
    logic [31:0] usb_keycode0, usb_keycode1;

    // Video
    logic [9:0]  vx, vy;
    logic        vde, hsync_n, vsync_n;
    logic [23:0] pix_rgb;

    // Test tone
    logic [15:0] tone_cnt = '0;
    logic        tone = 1'b0;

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
        .led(mmio_led)
    );

    vga_timing u_vga (
        .clk(clk_hdmi),
        .rst(!hdmi_locked),
        .x(vx),
        .y(vy),
        .de(vde),
        .hsync_n(hsync_n),
        .vsync_n(vsync_n)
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

    hex_driver u_hex0 (
        .clk(clk_sys),
        .rst(!sys_locked),
        .value(hex_value[15:0]),
        .dp(4'b0000),
        .seg_n(D0_SEG),
        .an_n(D0_AN)
    );

    hex_driver u_hex1 (
        .clk(clk_sys),
        .rst(!sys_locked),
        .value(hex_value[31:16]),
        .dp(4'b0000),
        .seg_n(D1_SEG),
        .an_n(D1_AN)
    );

    // Test tone: about 437 Hz from the PC clock while BTN1 is pressed, volume SW15 to SW12
    speaker_pwm u_spk (
        .clk(clk_pc),
        .rst(!pc_locked),
        .speaker(tone && BTN[1]),
        .volume(SW[15:12]),
        .out(SPKL)
    );

    always_ff @(posedge clk_pc) begin
        tone_cnt <= tone_cnt + 16'd1;
        if (tone_cnt == 16'd32767) begin
            tone <= !tone;
            tone_cnt <= '0;
        end
    end

    // Test pattern: a one-pixel white frame, the 16 CGA colors as bars in the upper half,
    // and a one-pixel checkerboard in the lower half. LEDs: 0 = system clocks locked,
    // 1 = PC clock locked, 2 = HDMI clocks locked, 15 to 3 = the MicroBlaze LED register.
    always_comb begin
        if (vx == 10'd0 || vx == 10'd639 || vy == 10'd0 || vy == 10'd479) begin
            pix_rgb = 24'hFFFFFF;
        end
        else if (vy < 10'd240) begin
            pix_rgb = rgbi_to_rgb(4'((20'(vx) * 20'd1639) >> 16)); // vx / 40
        end
        else begin
            pix_rgb = (vx[0] ^ vy[0]) ? 24'hFFFFFF : 24'h000000;
        end
        SPKR = SPKL;
        USB_RESET_B = usb_rst;
        LED = {mmio_led[15:3], hdmi_locked, pc_locked, sys_locked};
    end

endmodule
