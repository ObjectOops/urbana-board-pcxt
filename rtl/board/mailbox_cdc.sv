// One request at a time from the PC clock domain to the MicroBlaze, with a toggle
// handshake in each direction. The PC side raises req (at a clock enable, only while not
// busy) and stays busy until the MicroBlaze acknowledges; the MicroBlaze sees pending and
// acknowledges with a one-clock ack. Data that goes with the request or the answer must
// be held stable by its owner while the request is pending.
module mailbox_cdc (
    // PC side
    input  logic clk_pc,
    input  logic ce,
    input  logic req,
    output logic busy,

    // MicroBlaze side
    input  logic clk_sys,
    output logic pending,
    input  logic ack
);
    // Toggles: each side flips its own; no reset, both start at 0 from configuration
    logic pc_toggle = 1'b0;
    logic sys_toggle = 1'b0;
    logic pc_toggle_s, sys_toggle_p;

    xpm_cdc_single #(
        .DEST_SYNC_FF(3),
        .SRC_INPUT_REG(0)
    ) u_to_sys (
        .src_clk(clk_pc),
        .src_in(pc_toggle),
        .dest_clk(clk_sys),
        .dest_out(pc_toggle_s)
    );

    xpm_cdc_single #(
        .DEST_SYNC_FF(3),
        .SRC_INPUT_REG(0)
    ) u_to_pc (
        .src_clk(clk_sys),
        .src_in(sys_toggle),
        .dest_clk(clk_pc),
        .dest_out(sys_toggle_p)
    );

    always_comb begin
        busy = pc_toggle != sys_toggle_p;
        pending = pc_toggle_s != sys_toggle;
    end

    always_ff @(posedge clk_pc) begin
        if (ce && req) begin
            pc_toggle <= !pc_toggle;
        end
    end

    always_ff @(posedge clk_sys) begin
        if (ack) begin
            sys_toggle <= !sys_toggle;
        end
    end

endmodule
