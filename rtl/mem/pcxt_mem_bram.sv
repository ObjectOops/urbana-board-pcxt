// Conventional RAM in block RAM (ram_bram IP, 96 KB). The address is read at the end of
// each CPU cycle and the data follows in the next one, so a read is always ready in its
// transfer cycle; a write takes place at the end of its cycle.
module pcxt_mem_bram (
    input  logic        clk,
    input  logic        ce,
    input  logic [19:0] mem_addr,
    input  logic [7:0]  mem_wdata,
    input  logic        ram_wr,
    output logic [7:0]  ram_rdata,
    output logic        ram_ready
);
    // Pure wiring: block RAM answers every read in time
    assign ram_ready = 1'b1;

    // Addresses beyond 96 KB never come here: the bus decodes RAM up to the configured size
    ram_bram u_ram (
        .clka(clk),
        .ena(ce),
        .wea(ram_wr),
        .addra(mem_addr[16:0]),
        .dina(mem_wdata),
        .douta(ram_rdata)
    );

endmodule
