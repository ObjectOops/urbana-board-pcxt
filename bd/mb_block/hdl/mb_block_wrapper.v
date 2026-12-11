//Copyright 1986-2022 Xilinx, Inc. All Rights Reserved.
//--------------------------------------------------------------------------------
//Tool Version: Vivado v.2022.2 (win64) Build 3671981 Fri Oct 14 05:00:03 MDT 2022
//Date        : Thu Dec 10 00:44:26 2026
//Host        : Flamingo- running 64-bit major release  (build 9200)
//Command     : generate_target mb_block_wrapper.bd
//Design      : mb_block_wrapper
//Purpose     : IP block netlist
//--------------------------------------------------------------------------------
`timescale 1 ps / 1 ps

module mb_block_wrapper
   (M_AXI_PC_araddr,
    M_AXI_PC_arprot,
    M_AXI_PC_arready,
    M_AXI_PC_arvalid,
    M_AXI_PC_awaddr,
    M_AXI_PC_awprot,
    M_AXI_PC_awready,
    M_AXI_PC_awvalid,
    M_AXI_PC_bready,
    M_AXI_PC_bresp,
    M_AXI_PC_bvalid,
    M_AXI_PC_rdata,
    M_AXI_PC_rready,
    M_AXI_PC_rresp,
    M_AXI_PC_rvalid,
    M_AXI_PC_wdata,
    M_AXI_PC_wready,
    M_AXI_PC_wstrb,
    M_AXI_PC_wvalid,
    clk_100MHz,
    clk_locked,
    clk_ref_200,
    clk_sys,
    gpio_usb_int_tri_i,
    gpio_usb_keycode_0_tri_o,
    gpio_usb_keycode_1_tri_o,
    gpio_usb_rst_tri_o,
    qspi_flash_io0_io,
    qspi_flash_io1_io,
    qspi_flash_io2_io,
    qspi_flash_io3_io,
    qspi_flash_ss_io,
    reset_rtl_0,
    sys_aresetn,
    uart_rtl_0_rxd,
    uart_rtl_0_txd,
    usb_spi_miso,
    usb_spi_mosi,
    usb_spi_sclk,
    usb_spi_ss);
  output [31:0]M_AXI_PC_araddr;
  output [2:0]M_AXI_PC_arprot;
  input [0:0]M_AXI_PC_arready;
  output [0:0]M_AXI_PC_arvalid;
  output [31:0]M_AXI_PC_awaddr;
  output [2:0]M_AXI_PC_awprot;
  input [0:0]M_AXI_PC_awready;
  output [0:0]M_AXI_PC_awvalid;
  output [0:0]M_AXI_PC_bready;
  input [1:0]M_AXI_PC_bresp;
  input [0:0]M_AXI_PC_bvalid;
  input [31:0]M_AXI_PC_rdata;
  output [0:0]M_AXI_PC_rready;
  input [1:0]M_AXI_PC_rresp;
  input [0:0]M_AXI_PC_rvalid;
  output [31:0]M_AXI_PC_wdata;
  input [0:0]M_AXI_PC_wready;
  output [3:0]M_AXI_PC_wstrb;
  output [0:0]M_AXI_PC_wvalid;
  input clk_100MHz;
  output clk_locked;
  output clk_ref_200;
  output clk_sys;
  input [0:0]gpio_usb_int_tri_i;
  output [31:0]gpio_usb_keycode_0_tri_o;
  output [31:0]gpio_usb_keycode_1_tri_o;
  output [0:0]gpio_usb_rst_tri_o;
  inout qspi_flash_io0_io;
  inout qspi_flash_io1_io;
  inout qspi_flash_io2_io;
  inout qspi_flash_io3_io;
  inout [0:0]qspi_flash_ss_io;
  input reset_rtl_0;
  output [0:0]sys_aresetn;
  input uart_rtl_0_rxd;
  output uart_rtl_0_txd;
  input usb_spi_miso;
  output usb_spi_mosi;
  output usb_spi_sclk;
  output [0:0]usb_spi_ss;

  wire [31:0]M_AXI_PC_araddr;
  wire [2:0]M_AXI_PC_arprot;
  wire [0:0]M_AXI_PC_arready;
  wire [0:0]M_AXI_PC_arvalid;
  wire [31:0]M_AXI_PC_awaddr;
  wire [2:0]M_AXI_PC_awprot;
  wire [0:0]M_AXI_PC_awready;
  wire [0:0]M_AXI_PC_awvalid;
  wire [0:0]M_AXI_PC_bready;
  wire [1:0]M_AXI_PC_bresp;
  wire [0:0]M_AXI_PC_bvalid;
  wire [31:0]M_AXI_PC_rdata;
  wire [0:0]M_AXI_PC_rready;
  wire [1:0]M_AXI_PC_rresp;
  wire [0:0]M_AXI_PC_rvalid;
  wire [31:0]M_AXI_PC_wdata;
  wire [0:0]M_AXI_PC_wready;
  wire [3:0]M_AXI_PC_wstrb;
  wire [0:0]M_AXI_PC_wvalid;
  wire clk_100MHz;
  wire clk_locked;
  wire clk_ref_200;
  wire clk_sys;
  wire [0:0]gpio_usb_int_tri_i;
  wire [31:0]gpio_usb_keycode_0_tri_o;
  wire [31:0]gpio_usb_keycode_1_tri_o;
  wire [0:0]gpio_usb_rst_tri_o;
  wire qspi_flash_io0_i;
  wire qspi_flash_io0_io;
  wire qspi_flash_io0_o;
  wire qspi_flash_io0_t;
  wire qspi_flash_io1_i;
  wire qspi_flash_io1_io;
  wire qspi_flash_io1_o;
  wire qspi_flash_io1_t;
  wire qspi_flash_io2_i;
  wire qspi_flash_io2_io;
  wire qspi_flash_io2_o;
  wire qspi_flash_io2_t;
  wire qspi_flash_io3_i;
  wire qspi_flash_io3_io;
  wire qspi_flash_io3_o;
  wire qspi_flash_io3_t;
  wire [0:0]qspi_flash_ss_i_0;
  wire [0:0]qspi_flash_ss_io_0;
  wire [0:0]qspi_flash_ss_o_0;
  wire qspi_flash_ss_t;
  wire reset_rtl_0;
  wire [0:0]sys_aresetn;
  wire uart_rtl_0_rxd;
  wire uart_rtl_0_txd;
  wire usb_spi_miso;
  wire usb_spi_mosi;
  wire usb_spi_sclk;
  wire [0:0]usb_spi_ss;

  mb_block mb_block_i
       (.M_AXI_PC_araddr(M_AXI_PC_araddr),
        .M_AXI_PC_arprot(M_AXI_PC_arprot),
        .M_AXI_PC_arready(M_AXI_PC_arready),
        .M_AXI_PC_arvalid(M_AXI_PC_arvalid),
        .M_AXI_PC_awaddr(M_AXI_PC_awaddr),
        .M_AXI_PC_awprot(M_AXI_PC_awprot),
        .M_AXI_PC_awready(M_AXI_PC_awready),
        .M_AXI_PC_awvalid(M_AXI_PC_awvalid),
        .M_AXI_PC_bready(M_AXI_PC_bready),
        .M_AXI_PC_bresp(M_AXI_PC_bresp),
        .M_AXI_PC_bvalid(M_AXI_PC_bvalid),
        .M_AXI_PC_rdata(M_AXI_PC_rdata),
        .M_AXI_PC_rready(M_AXI_PC_rready),
        .M_AXI_PC_rresp(M_AXI_PC_rresp),
        .M_AXI_PC_rvalid(M_AXI_PC_rvalid),
        .M_AXI_PC_wdata(M_AXI_PC_wdata),
        .M_AXI_PC_wready(M_AXI_PC_wready),
        .M_AXI_PC_wstrb(M_AXI_PC_wstrb),
        .M_AXI_PC_wvalid(M_AXI_PC_wvalid),
        .clk_100MHz(clk_100MHz),
        .clk_locked(clk_locked),
        .clk_ref_200(clk_ref_200),
        .clk_sys(clk_sys),
        .gpio_usb_int_tri_i(gpio_usb_int_tri_i),
        .gpio_usb_keycode_0_tri_o(gpio_usb_keycode_0_tri_o),
        .gpio_usb_keycode_1_tri_o(gpio_usb_keycode_1_tri_o),
        .gpio_usb_rst_tri_o(gpio_usb_rst_tri_o),
        .qspi_flash_io0_i(qspi_flash_io0_i),
        .qspi_flash_io0_o(qspi_flash_io0_o),
        .qspi_flash_io0_t(qspi_flash_io0_t),
        .qspi_flash_io1_i(qspi_flash_io1_i),
        .qspi_flash_io1_o(qspi_flash_io1_o),
        .qspi_flash_io1_t(qspi_flash_io1_t),
        .qspi_flash_io2_i(qspi_flash_io2_i),
        .qspi_flash_io2_o(qspi_flash_io2_o),
        .qspi_flash_io2_t(qspi_flash_io2_t),
        .qspi_flash_io3_i(qspi_flash_io3_i),
        .qspi_flash_io3_o(qspi_flash_io3_o),
        .qspi_flash_io3_t(qspi_flash_io3_t),
        .qspi_flash_ss_i(qspi_flash_ss_i_0),
        .qspi_flash_ss_o(qspi_flash_ss_o_0),
        .qspi_flash_ss_t(qspi_flash_ss_t),
        .reset_rtl_0(reset_rtl_0),
        .sys_aresetn(sys_aresetn),
        .uart_rtl_0_rxd(uart_rtl_0_rxd),
        .uart_rtl_0_txd(uart_rtl_0_txd),
        .usb_spi_miso(usb_spi_miso),
        .usb_spi_mosi(usb_spi_mosi),
        .usb_spi_sclk(usb_spi_sclk),
        .usb_spi_ss(usb_spi_ss));
  IOBUF qspi_flash_io0_iobuf
       (.I(qspi_flash_io0_o),
        .IO(qspi_flash_io0_io),
        .O(qspi_flash_io0_i),
        .T(qspi_flash_io0_t));
  IOBUF qspi_flash_io1_iobuf
       (.I(qspi_flash_io1_o),
        .IO(qspi_flash_io1_io),
        .O(qspi_flash_io1_i),
        .T(qspi_flash_io1_t));
  IOBUF qspi_flash_io2_iobuf
       (.I(qspi_flash_io2_o),
        .IO(qspi_flash_io2_io),
        .O(qspi_flash_io2_i),
        .T(qspi_flash_io2_t));
  IOBUF qspi_flash_io3_iobuf
       (.I(qspi_flash_io3_o),
        .IO(qspi_flash_io3_io),
        .O(qspi_flash_io3_i),
        .T(qspi_flash_io3_t));
  IOBUF qspi_flash_ss_iobuf_0
       (.I(qspi_flash_ss_o_0),
        .IO(qspi_flash_ss_io[0]),
        .O(qspi_flash_ss_i_0),
        .T(qspi_flash_ss_t));
endmodule
