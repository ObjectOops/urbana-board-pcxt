// MicroBlaze access to the PC/XT and the board, an AXI4-Lite slave. Every register is
// 32 bits; byte strobes are ignored.
//
// Offset  Access  Register
// 0000h   R       ID, 50435854h ("PCXT")
// 0004h   R       Version
// 0008h   R       Inputs: bits 15 to 0 = slide switches, bits 19 to 16 = buttons
// 000Ch   RW      Seven-segment value: bits 15 to 0 on display 0, 31 to 16 on display 1
// 0010h   RW      LEDs, bits 15 to 0
module pcxt_mmio (
    input  logic        aclk,
    input  logic        aresetn,

    // AXI4-Lite slave
    input  logic [15:0] awaddr,
    input  logic        awvalid,
    output logic        awready,
    input  logic [31:0] wdata,
    input  logic        wvalid,
    output logic        wready,
    output logic [1:0]  bresp,
    output logic        bvalid,
    input  logic        bready,
    input  logic [15:0] araddr,
    input  logic        arvalid,
    output logic        arready,
    output logic [31:0] rdata,
    output logic [1:0]  rresp,
    output logic        rvalid,
    input  logic        rready,

    // Board, switches and buttons are asynchronous
    input  logic [15:0] sw,
    input  logic [3:0]  btn,
    output logic [31:0] hex,
    output logic [15:0] led
);
    localparam logic [31:0] ID = 32'h50435854;
    localparam logic [31:0] VERSION = 32'd1;

    typedef enum logic [13:0] {
        R_ID = 14'h0000,
        R_VERSION = 14'h0001,
        R_INPUTS = 14'h0002,
        R_HEX = 14'h0003,
        R_LED = 14'h0004
    } reg_t;

    // Registers
    typedef struct packed {
        logic [1:0][19:0] inputs; // Synchronizer, [1] is safe to use
        logic [31:0]      hex;
        logic [15:0]      led;
        logic             bvalid;
        logic             rvalid;
        logic [31:0]      rdata;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.hex = 32'h51608088;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        logic wr, rd;
        regs_n = regs;

        regs_n.inputs[0] = {btn, sw};
        regs_n.inputs[1] = regs.inputs[0];

        // A write takes place when address and data are both valid and no response is
        // waiting; a read when no read data is waiting
        wr = awvalid && wvalid && !regs.bvalid;
        rd = arvalid && !regs.rvalid;
        awready = wr;
        wready = wr;
        arready = rd;

        if (wr) begin
            regs_n.bvalid = 1'b1;
            unique case (awaddr[15:2])
                R_HEX: begin
                    regs_n.hex = wdata;
                end
                R_LED: begin
                    regs_n.led = wdata[15:0];
                end
                default: begin
                end
            endcase
        end
        else if (regs.bvalid && bready) begin
            regs_n.bvalid = 1'b0;
        end

        if (rd) begin
            regs_n.rvalid = 1'b1;
            regs_n.rdata = read_reg(araddr[15:2]);
        end
        else if (regs.rvalid && rready) begin
            regs_n.rvalid = 1'b0;
        end

        bresp = 2'b00;
        bvalid = regs.bvalid;
        rresp = 2'b00;
        rvalid = regs.rvalid;
        rdata = regs.rdata;
        hex = regs.hex;
        led = regs.led;
    end

    function automatic logic [31:0] read_reg(logic [13:0] a);
        unique case (a)
            R_ID: begin
                return ID;
            end
            R_VERSION: begin
                return VERSION;
            end
            R_INPUTS: begin
                return {12'd0, regs.inputs[1]};
            end
            R_HEX: begin
                return regs.hex;
            end
            R_LED: begin
                return {16'd0, regs.led};
            end
            default: begin
                return 32'd0;
            end
        endcase
    endfunction

    always_ff @(posedge aclk) begin
        if (!aresetn) begin
            regs <= REGS_RESET;
        end
        else begin
            regs <= regs_n;
        end
    end

endmodule
