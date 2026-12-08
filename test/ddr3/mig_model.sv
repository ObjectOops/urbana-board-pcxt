`timescale 1ps/1ps
// Simulation only: a behavioral stand-in for the MIG (mig_7series_0, native interface,
// 2:1, 16-bit DDR3, bursts of 8 in two 64-bit beats). It models the application
// interface handshakes, not the memory timing: app_rdy and app_wdf_rdy drop at random,
// and read data returns in order after a random latency, sometimes a long one (as when a
// read meets a refresh). The memory is 1 MB, addressed by burst (app_addr[22:3]).
module mig_7series_0 #(
    parameter int LAT_MIN = 16,     // Read latency in controller clocks
    parameter int LAT_MAX = 40,
    parameter int LAT_LONG = 70,    // Occasional latency of a read that meets a refresh
    parameter real UI_PERIOD = 6154.0 // ps, about 162.5 MHz, the board's controller clock
) (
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
    output logic        init_calib_complete,
    output logic [11:0] device_temp,
    input  logic [26:0] app_addr,
    input  logic [2:0]  app_cmd,
    input  logic        app_en,
    input  logic [63:0] app_wdf_data,
    input  logic        app_wdf_end,
    input  logic [7:0]  app_wdf_mask,
    input  logic        app_wdf_wren,
    output logic [63:0] app_rd_data,
    output logic        app_rd_data_end,
    output logic        app_rd_data_valid,
    output logic        app_rdy,
    output logic        app_wdf_rdy,
    input  logic        app_sr_req,
    input  logic        app_ref_req,
    input  logic        app_zq_req,
    output logic        app_sr_active,
    output logic        app_ref_ack,
    output logic        app_zq_ack,
    output logic        ui_clk,
    output logic        ui_clk_sync_rst,
    input  logic        sys_clk_p,
    input  logic        sys_clk_n,
    input  logic        clk_ref_i,
    input  logic        sys_rst
);
    logic [7:0]   mem [1 << 20];
    logic [71:0]  wdf_q [$];          // {mask, data} beats
    logic [19:0]  rd_q [$];           // Burst numbers of reads in flight
    longint       rd_due [$];         // Clock count at which each read returns
    longint       now;
    int           beat;

    assign ddr3_addr = '0;
    assign ddr3_ba = '0;
    assign ddr3_ras_n = 1'b1;
    assign ddr3_cas_n = 1'b1;
    assign ddr3_we_n = 1'b1;
    assign ddr3_reset_n = 1'b1;
    assign ddr3_ck_p = '0;
    assign ddr3_ck_n = '1;
    assign ddr3_cke = '0;
    assign ddr3_dm = '0;
    assign ddr3_odt = '0;
    assign app_sr_active = 1'b0;
    assign app_ref_ack = 1'b0;
    assign app_zq_ack = 1'b0;
    assign device_temp = '0;

    initial begin
        ui_clk = 1'b0;
        forever begin
            #(UI_PERIOD / 2.0) ui_clk = !ui_clk;
        end
    end

    initial begin
        for (int i = 0; i < (1 << 20); i++) begin
            mem[i] = 8'($urandom);
        end
        now = 0;
        beat = 0;
        ui_clk_sync_rst = 1'b1;
        init_calib_complete = 1'b0;
        app_rdy = 1'b0;
        app_wdf_rdy = 1'b0;
        app_rd_data_valid = 1'b0;
        app_rd_data_end = 1'b0;
        app_rd_data = '0;
        repeat (20) @(posedge ui_clk);
        ui_clk_sync_rst <= 1'b0;
        repeat (200) @(posedge ui_clk);
        init_calib_complete <= 1'b1;
    end

    always @(posedge ui_clk) begin
        logic [71:0] b0, b1;
        logic [19:0] burst;
        now++;
        if (!ui_clk_sync_rst && init_calib_complete) begin
            // Accepted handshakes of this clock
            if (app_wdf_wren && app_wdf_rdy) begin
                wdf_q.push_back({app_wdf_mask, app_wdf_data});
            end
            if (app_en && app_rdy) begin
                burst = app_addr[22:3];
                if (app_cmd == 3'b000) begin
                    if (wdf_q.size() < 2) begin
                        $fatal(1, "mig_model: write command without its two data beats");
                    end
                    b0 = wdf_q.pop_front();
                    b1 = wdf_q.pop_front();
                    for (int k = 0; k < 8; k++) begin
                        if (!b0[64 + k]) begin
                            mem[{burst, 4'(k)}] = b0[8 * k +: 8];
                        end
                        if (!b1[64 + k]) begin
                            mem[{burst, 4'(8 + k)}] = b1[8 * k +: 8];
                        end
                    end
                end
                else begin
                    rd_q.push_back(burst);
                    rd_due.push_back(now + (($urandom % 20 == 0) ? LAT_LONG
                                            : LAT_MIN + $urandom % (LAT_MAX - LAT_MIN + 1)));
                end
            end

            // Read data, in order, two beats
            app_rd_data_valid <= 1'b0;
            app_rd_data_end <= 1'b0;
            if (rd_q.size() > 0 && now >= rd_due[0]) begin
                for (int k = 0; k < 8; k++) begin
                    app_rd_data[8 * k +: 8] <= mem[{rd_q[0], 4'(8 * beat + k)}];
                end
                app_rd_data_valid <= 1'b1;
                app_rd_data_end <= beat == 1;
                if (beat == 1) begin
                    beat = 0;
                    void'(rd_q.pop_front());
                    void'(rd_due.pop_front());
                end
                else begin
                    beat = 1;
                end
            end

            // Ready lines for the next clock: busy one clock in six
            app_rdy <= ($urandom % 6) != 0;
            app_wdf_rdy <= ($urandom % 6) != 0;
        end
    end

endmodule
