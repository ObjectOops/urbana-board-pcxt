# URBANA BOARD CONSTRAINTS V2I1 1/3/2023, adapted to pcxt_top.
# Unused signals are commented out. DDR3 pins are in urbana_ddr3.xdc.

# 100 MHz oscillator
create_clock -period 10.000 -name clk_100MHz [get_ports clk_100MHz]
set_property -dict {PACKAGE_PIN N15 IOSTANDARD LVCMOS33} [get_ports clk_100MHz]

# Configuration: bank 0 voltage, quad SPI flash
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLUP [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

# Slide switches
set_property -dict {PACKAGE_PIN G1 IOSTANDARD LVCMOS25} [get_ports {SW[0]}]
set_property -dict {PACKAGE_PIN F2 IOSTANDARD LVCMOS25} [get_ports {SW[1]}]
set_property -dict {PACKAGE_PIN F1 IOSTANDARD LVCMOS25} [get_ports {SW[2]}]
set_property -dict {PACKAGE_PIN E2 IOSTANDARD LVCMOS25} [get_ports {SW[3]}]
set_property -dict {PACKAGE_PIN E1 IOSTANDARD LVCMOS25} [get_ports {SW[4]}]
set_property -dict {PACKAGE_PIN D2 IOSTANDARD LVCMOS25} [get_ports {SW[5]}]
set_property -dict {PACKAGE_PIN D1 IOSTANDARD LVCMOS25} [get_ports {SW[6]}]
set_property -dict {PACKAGE_PIN C2 IOSTANDARD LVCMOS25} [get_ports {SW[7]}]
set_property -dict {PACKAGE_PIN B2 IOSTANDARD LVCMOS25} [get_ports {SW[8]}]
set_property -dict {PACKAGE_PIN A4 IOSTANDARD LVCMOS25} [get_ports {SW[9]}]
set_property -dict {PACKAGE_PIN A5 IOSTANDARD LVCMOS25} [get_ports {SW[10]}]
set_property -dict {PACKAGE_PIN A6 IOSTANDARD LVCMOS25} [get_ports {SW[11]}]
set_property -dict {PACKAGE_PIN C7 IOSTANDARD LVCMOS25} [get_ports {SW[12]}]
set_property -dict {PACKAGE_PIN A7 IOSTANDARD LVCMOS25} [get_ports {SW[13]}]
set_property -dict {PACKAGE_PIN B7 IOSTANDARD LVCMOS25} [get_ports {SW[14]}]
set_property -dict {PACKAGE_PIN A8 IOSTANDARD LVCMOS25} [get_ports {SW[15]}]

# LEDs
set_property -dict {PACKAGE_PIN C13 IOSTANDARD LVCMOS33} [get_ports {LED[0]}]
set_property -dict {PACKAGE_PIN C14 IOSTANDARD LVCMOS33} [get_ports {LED[1]}]
set_property -dict {PACKAGE_PIN D14 IOSTANDARD LVCMOS33} [get_ports {LED[2]}]
set_property -dict {PACKAGE_PIN D15 IOSTANDARD LVCMOS33} [get_ports {LED[3]}]
set_property -dict {PACKAGE_PIN D16 IOSTANDARD LVCMOS33} [get_ports {LED[4]}]
set_property -dict {PACKAGE_PIN F18 IOSTANDARD LVCMOS33} [get_ports {LED[5]}]
set_property -dict {PACKAGE_PIN E17 IOSTANDARD LVCMOS33} [get_ports {LED[6]}]
set_property -dict {PACKAGE_PIN D17 IOSTANDARD LVCMOS33} [get_ports {LED[7]}]
set_property -dict {PACKAGE_PIN C17 IOSTANDARD LVCMOS33} [get_ports {LED[8]}]
set_property -dict {PACKAGE_PIN B18 IOSTANDARD LVCMOS33} [get_ports {LED[9]}]
set_property -dict {PACKAGE_PIN A17 IOSTANDARD LVCMOS33} [get_ports {LED[10]}]
set_property -dict {PACKAGE_PIN B17 IOSTANDARD LVCMOS33} [get_ports {LED[11]}]
set_property -dict {PACKAGE_PIN C18 IOSTANDARD LVCMOS33} [get_ports {LED[12]}]
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS33} [get_ports {LED[13]}]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVCMOS33} [get_ports {LED[14]}]
set_property -dict {PACKAGE_PIN G17 IOSTANDARD LVCMOS33} [get_ports {LED[15]}]

# Buttons
set_property -dict {PACKAGE_PIN J2 IOSTANDARD LVCMOS25} [get_ports {BTN[0]}]
set_property -dict {PACKAGE_PIN J1 IOSTANDARD LVCMOS25} [get_ports {BTN[1]}]
set_property -dict {PACKAGE_PIN G2 IOSTANDARD LVCMOS25} [get_ports {BTN[2]}]
set_property -dict {PACKAGE_PIN H2 IOSTANDARD LVCMOS25} [get_ports {BTN[3]}]

# Color LEDs
# set_property -dict {PACKAGE_PIN C9 IOSTANDARD LVCMOS33} [get_ports {RGB0[0]}]
# set_property -dict {PACKAGE_PIN A9 IOSTANDARD LVCMOS33} [get_ports {RGB0[1]}]
# set_property -dict {PACKAGE_PIN A10 IOSTANDARD LVCMOS33} [get_ports {RGB0[2]}]
# set_property -dict {PACKAGE_PIN A11 IOSTANDARD LVCMOS33} [get_ports {RGB1[0]}]
# set_property -dict {PACKAGE_PIN C10 IOSTANDARD LVCMOS33} [get_ports {RGB1[1]}]
# set_property -dict {PACKAGE_PIN B11 IOSTANDARD LVCMOS33} [get_ports {RGB1[2]}]

# Seven-segment display 0 (all active low)
set_property -dict {PACKAGE_PIN G6 IOSTANDARD LVCMOS25} [get_ports {D0_AN[0]}]
set_property -dict {PACKAGE_PIN H6 IOSTANDARD LVCMOS25} [get_ports {D0_AN[1]}]
set_property -dict {PACKAGE_PIN C3 IOSTANDARD LVCMOS25} [get_ports {D0_AN[2]}]
set_property -dict {PACKAGE_PIN B3 IOSTANDARD LVCMOS25} [get_ports {D0_AN[3]}]
set_property -dict {PACKAGE_PIN E6 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[0]}]
set_property -dict {PACKAGE_PIN B4 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[1]}]
set_property -dict {PACKAGE_PIN D5 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[2]}]
set_property -dict {PACKAGE_PIN C5 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[3]}]
set_property -dict {PACKAGE_PIN D7 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[4]}]
set_property -dict {PACKAGE_PIN D6 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[5]}]
set_property -dict {PACKAGE_PIN C4 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[6]}]
set_property -dict {PACKAGE_PIN B5 IOSTANDARD LVCMOS25} [get_ports {D0_SEG[7]}]

# Seven-segment display 1 (all active low)
set_property -dict {PACKAGE_PIN E4 IOSTANDARD LVCMOS25} [get_ports {D1_AN[0]}]
set_property -dict {PACKAGE_PIN E3 IOSTANDARD LVCMOS25} [get_ports {D1_AN[1]}]
set_property -dict {PACKAGE_PIN F5 IOSTANDARD LVCMOS25} [get_ports {D1_AN[2]}]
set_property -dict {PACKAGE_PIN H5 IOSTANDARD LVCMOS25} [get_ports {D1_AN[3]}]
set_property -dict {PACKAGE_PIN F3 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[0]}]
set_property -dict {PACKAGE_PIN G5 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[1]}]
set_property -dict {PACKAGE_PIN J3 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[2]}]
set_property -dict {PACKAGE_PIN H4 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[3]}]
set_property -dict {PACKAGE_PIN F4 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[4]}]
set_property -dict {PACKAGE_PIN H3 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[5]}]
set_property -dict {PACKAGE_PIN E5 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[6]}]
set_property -dict {PACKAGE_PIN J4 IOSTANDARD LVCMOS25} [get_ports {D1_SEG[7]}]

# HDMI (TMDS)
set_property -dict {PACKAGE_PIN U17 IOSTANDARD TMDS_33} [get_ports {hdmi_tmds_data_p[0]}]
set_property -dict {PACKAGE_PIN U18 IOSTANDARD TMDS_33} [get_ports {hdmi_tmds_data_n[0]}]
set_property -dict {PACKAGE_PIN R16 IOSTANDARD TMDS_33} [get_ports {hdmi_tmds_data_p[1]}]
set_property -dict {PACKAGE_PIN R17 IOSTANDARD TMDS_33} [get_ports {hdmi_tmds_data_n[1]}]
set_property -dict {PACKAGE_PIN R14 IOSTANDARD TMDS_33} [get_ports {hdmi_tmds_data_p[2]}]
set_property -dict {PACKAGE_PIN T14 IOSTANDARD TMDS_33} [get_ports {hdmi_tmds_data_n[2]}]
set_property -dict {PACKAGE_PIN U16 IOSTANDARD TMDS_33} [get_ports hdmi_tmds_clk_p]
set_property -dict {PACKAGE_PIN V17 IOSTANDARD TMDS_33} [get_ports hdmi_tmds_clk_n]
# set_property -dict {PACKAGE_PIN R15 IOSTANDARD LVCMOS33} [get_ports HDMI_CEC_IN]
# set_property -dict {PACKAGE_PIN T15 IOSTANDARD LVCMOS33} [get_ports HDMI_HPD]
# set_property -dict {PACKAGE_PIN U15 IOSTANDARD LVCMOS33} [get_ports HDMI_I2C_SCL]
# set_property -dict {PACKAGE_PIN V16 IOSTANDARD LVCMOS33} [get_ports HDMI_I2C_SDA]

# USB host controller (MAX3421E)
set_property -dict {PACKAGE_PIN U12 IOSTANDARD LVCMOS33} [get_ports USB_SPI_MISO]
set_property -dict {PACKAGE_PIN V15 IOSTANDARD LVCMOS33} [get_ports USB_SPI_MOSI]
set_property -dict {PACKAGE_PIN V14 IOSTANDARD LVCMOS33} [get_ports USB_SPI_CCLK]
set_property -dict {PACKAGE_PIN T12 IOSTANDARD LVCMOS33} [get_ports USB_SS_B]
set_property -dict {PACKAGE_PIN V13 IOSTANDARD LVCMOS33} [get_ports USB_RESET_B]
set_property -dict {PACKAGE_PIN T13 IOSTANDARD LVCMOS33} [get_ports USB_INT]

# microSD socket
# set_property -dict {PACKAGE_PIN M16 IOSTANDARD LVCMOS33} [get_ports SD_DQ0]
# set_property -dict {PACKAGE_PIN M17 IOSTANDARD LVCMOS33} [get_ports SD_DQ1]
# set_property -dict {PACKAGE_PIN M18 IOSTANDARD LVCMOS33} [get_ports SD_DQ2]
# set_property -dict {PACKAGE_PIN N18 IOSTANDARD LVCMOS33} [get_ports SD_DQ3]
# set_property -dict {PACKAGE_PIN P17 IOSTANDARD LVCMOS33} [get_ports SD_CMD]
# set_property -dict {PACKAGE_PIN P18 IOSTANDARD LVCMOS33} [get_ports SD_CLK]
# set_property -dict {PACKAGE_PIN R18 IOSTANDARD LVCMOS33} [get_ports SD_CD_N]

# Audio out (PWM)
set_property -dict {PACKAGE_PIN B13 IOSTANDARD LVCMOS33} [get_ports SPKL]
set_property -dict {PACKAGE_PIN B14 IOSTANDARD LVCMOS33} [get_ports SPKR]

# Microphone (PDM)
# set_property -dict {PACKAGE_PIN E12 IOSTANDARD LVCMOS33} [get_ports MIC_CLK]
# set_property -dict {PACKAGE_PIN D12 IOSTANDARD LVCMOS33} [get_ports MIC_DATA]

# Analog and joystick inputs
# set_property -dict {PACKAGE_PIN B15 IOSTANDARD LVCMOS33} [get_ports AD1_P]
# set_property -dict {PACKAGE_PIN A15 IOSTANDARD LVCMOS33} [get_ports AD1_N]
# set_property -dict {PACKAGE_PIN A3 IOSTANDARD LVCMOS33} [get_ports AD15_P]
# set_property -dict {PACKAGE_PIN A2 IOSTANDARD LVCMOS33} [get_ports AD15_N]
# set_property -dict {PACKAGE_PIN F6 IOSTANDARD LVCMOS25} [get_ports SEL_JOYSTICK]

# UARTs
# set_property -dict {PACKAGE_PIN G15 IOSTANDARD LVCMOS33} [get_ports BLE_UART_TXD]
# set_property -dict {PACKAGE_PIN E13 IOSTANDARD LVCMOS33} [get_ports BLE_UART_RXD]
# set_property -dict {PACKAGE_PIN H15 IOSTANDARD LVCMOS33} [get_ports BLE_UART_RTS]
# set_property -dict {PACKAGE_PIN F13 IOSTANDARD LVCMOS33} [get_ports BLE_UART_CTS]
# The board file names these pins from the USB bridge's side: B16 carries the bridge's
# output, which is the FPGA's receive input.
set_property -dict {PACKAGE_PIN A16 IOSTANDARD LVCMOS33} [get_ports UART_TXD]
set_property -dict {PACKAGE_PIN B16 IOSTANDARD LVCMOS33} [get_ports UART_RXD]

# Quad SPI flash; the clock pin is dedicated and is driven through STARTUPE2
set_property -dict {PACKAGE_PIN K17 IOSTANDARD LVCMOS33} [get_ports {QSPI_DQ[0]}]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports {QSPI_DQ[1]}]
set_property -dict {PACKAGE_PIN L14 IOSTANDARD LVCMOS33} [get_ports {QSPI_DQ[2]}]
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS33} [get_ports {QSPI_DQ[3]}]
set_property -dict {PACKAGE_PIN M13 IOSTANDARD LVCMOS33} [get_ports QSPI_CS_B]
# set_property -dict {PACKAGE_PIN N13 IOSTANDARD LVCMOS33} [get_ports QSPI_RESET_B]

# Servo outputs
# set_property -dict {PACKAGE_PIN L18 IOSTANDARD LVCMOS33} [get_ports SERVO0]
# set_property -dict {PACKAGE_PIN L17 IOSTANDARD LVCMOS33} [get_ports SERVO1]
# set_property -dict {PACKAGE_PIN N14 IOSTANDARD LVCMOS33} [get_ports SERVO2]
# set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports SERVO3]

# PMOD A
# set_property -dict {PACKAGE_PIN F14 IOSTANDARD LVCMOS33} [get_ports JA1_P]
# set_property -dict {PACKAGE_PIN F15 IOSTANDARD LVCMOS33} [get_ports JA1_N]
# set_property -dict {PACKAGE_PIN H13 IOSTANDARD LVCMOS33} [get_ports JA2_P]
# set_property -dict {PACKAGE_PIN H14 IOSTANDARD LVCMOS33} [get_ports JA2_N]
# set_property -dict {PACKAGE_PIN J13 IOSTANDARD LVCMOS33} [get_ports JA3_P]
# set_property -dict {PACKAGE_PIN J14 IOSTANDARD LVCMOS33} [get_ports JA3_N]
# set_property -dict {PACKAGE_PIN E14 IOSTANDARD LVCMOS33} [get_ports JA4_P]
# set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS33} [get_ports JA4_N]

# PMOD B (the original file repeats H13/H14 for JB2; check the schematic before use)
# set_property -dict {PACKAGE_PIN H18 IOSTANDARD LVCMOS33} [get_ports JB1_P]
# set_property -dict {PACKAGE_PIN G18 IOSTANDARD LVCMOS33} [get_ports JB1_N]
# set_property -dict {PACKAGE_PIN H13 IOSTANDARD LVCMOS33} [get_ports JB2_P]
# set_property -dict {PACKAGE_PIN H14 IOSTANDARD LVCMOS33} [get_ports JB2_N]
# set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33} [get_ports JB3_P]
# set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS33} [get_ports JB3_N]
# set_property -dict {PACKAGE_PIN K16 IOSTANDARD LVCMOS33} [get_ports JB4_P]
# set_property -dict {PACKAGE_PIN J16 IOSTANDARD LVCMOS33} [get_ports JB4_N]

# PMOD AB
# set_property -dict {PACKAGE_PIN D11 IOSTANDARD LVCMOS33} [get_ports JAB_0]
# set_property -dict {PACKAGE_PIN C12 IOSTANDARD LVCMOS33} [get_ports JAB_1]
# set_property -dict {PACKAGE_PIN E16 IOSTANDARD LVCMOS33} [get_ports JAB_2]
# set_property -dict {PACKAGE_PIN G16 IOSTANDARD LVCMOS33} [get_ports JAB_3]
# set_property -dict {PACKAGE_PIN C11 IOSTANDARD LVCMOS33} [get_ports JAB_4]
# set_property -dict {PACKAGE_PIN D10 IOSTANDARD LVCMOS33} [get_ports JAB_5]

# Asynchronous inputs: switches and buttons are synchronized in the fabric
set_false_path -from [get_ports {SW[*] BTN[*]}]

# Clock domains: system (MicroBlaze, 100 MHz), PC (28.636 MHz), HDMI (pixel and 5x). All
# crossings between them go through synchronizers or dual-clock memories.
set_clock_groups -asynchronous \
    -group [get_clocks -of_objects [get_pins {u_mb/clk_sys u_mb/clk_ref_200}]] \
    -group [get_clocks -of_objects [get_pins u_clk_pc/clk_out1]] \
    -group [get_clocks -of_objects [get_pins {u_clk_hdmi/clk_out1 u_clk_hdmi/clk_out2}]]

# The PC system (CPU, motherboard, CGA) and its memories change state only on the clock
# enable, one PC clock in six (pcxt_clkrst; the reset also ends on a clock enable). Paths
# between these registers and memories have six clocks.
set pc_ce_cells [get_cells -quiet -hier -filter {IS_SEQUENTIAL && (NAME =~ u_sys/* || NAME =~ u_cga/* || NAME =~ u_bios/* || NAME =~ u_xub/* || NAME =~ u_mem/u_ram/* || NAME =~ u_scan/u_fb* || NAME =~ addr_shown_reg* || NAME =~ late_count_reg*)}]
set_multicycle_path -setup 6 -from $pc_ce_cells -to $pc_ce_cells
set_multicycle_path -hold 5 -from $pc_ce_cells -to $pc_ce_cells
