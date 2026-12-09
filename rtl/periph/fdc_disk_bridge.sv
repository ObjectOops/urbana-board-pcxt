// Disk port of the floppy controller, served by the MicroBlaze one 512-byte sector at a
// time. The bridge holds one sector in a buffer (sector_buf IP: port A for the MicroBlaze,
// port B here). While the controller transfers data from or to a sector that is not in
// the buffer, disk_ready is false (the controller withholds its DMA request) and the
// bridge asks the MicroBlaze, through a mailbox, to fill the buffer with that sector. A
// sector the controller has written is sent back when the transfer moves to another
// sector or ends. Between commands the buffer is dropped, so a changed disk is read anew.
//
// Request fields (valid with req, held while busy): req_write (write the buffer to the image, else read
// the image into it), req_drive, req_sector (offset / 512 in the drive's image).
module fdc_disk_bridge (
    input  logic        clk,
    input  logic        ce,
    input  logic        rst,

    // Floppy controller
    input  logic [1:0]  disk_drive,
    input  logic [20:0] disk_offset,
    input  logic [1:0]  disk_op,    // 0 none, 1 read, 2 write
    input  logic        disk_wr,
    input  logic [7:0]  disk_wdata,
    output logic [7:0]  disk_rdata, // Byte at the disk_offset of the last cycle
    output logic        disk_ready,

    // Mailbox to the MicroBlaze
    output logic        req,
    input  logic        busy,
    output logic        req_write,
    output logic [1:0]  req_drive,
    output logic [11:0] req_sector,

    // MicroBlaze port of the buffer (MicroBlaze clock)
    input  logic        buf_clk,
    input  logic        buf_en,
    input  logic        buf_we,
    input  logic [8:0]  buf_addr,
    input  logic [7:0]  buf_wdata,
    output logic [7:0]  buf_rdata
);
    localparam logic [1:0] OP_READ = 2'd1;
    localparam logic [1:0] OP_WRITE = 2'd2;

    typedef enum logic [1:0] {B_IDLE, B_FILL, B_FLUSH} state_t;

    // Registers
    typedef struct packed {
        state_t      state;
        logic        valid;   // The buffer holds sector {drive, sector}
        logic        dirty;   // The controller wrote into it
        logic [1:0]  drive;
        logic [11:0] sector;
        logic        req_write;
        logic [1:0]  req_drive;
        logic [11:0] req_sector;
    } regs_t;

    function automatic regs_t regs_reset();
        regs_t r;
        r = '0;
        r.state = B_IDLE;
        return r;
    endfunction

    localparam regs_t REGS_RESET = regs_reset();

    regs_t regs, regs_n;

    always_comb begin
        logic hit;
        regs_n = regs;

        hit = regs.valid && regs.drive == disk_drive && regs.sector == disk_offset[20:9];
        disk_ready = regs.state == B_IDLE && hit;
        req = 1'b0;

        unique case (regs.state)
            B_IDLE: begin
                if (!busy) begin
                    if (regs.dirty && (!hit || disk_op != OP_WRITE)) begin
                        // Send the written sector back
                        req = 1'b1;
                        regs_n.req_write = 1'b1;
                        regs_n.req_drive = regs.drive;
                        regs_n.req_sector = regs.sector;
                        regs_n.state = B_FLUSH;
                    end
                    else if (disk_op != 2'd0 && !hit) begin
                        // Load the sector of the transfer (also before a write, so that a
                        // partly written sector keeps the rest of its bytes)
                        req = 1'b1;
                        regs_n.req_write = 1'b0;
                        regs_n.req_drive = disk_drive;
                        regs_n.req_sector = disk_offset[20:9];
                        regs_n.state = B_FILL;
                    end
                    else if (disk_op == 2'd0 && !regs.dirty) begin
                        regs_n.valid = 1'b0;
                    end
                end
            end
            B_FILL: begin
                if (!busy) begin
                    regs_n.valid = 1'b1;
                    regs_n.dirty = 1'b0;
                    regs_n.drive = regs.req_drive;
                    regs_n.sector = regs.req_sector;
                    regs_n.state = B_IDLE;
                end
            end
            default: begin // B_FLUSH
                if (!busy) begin
                    regs_n.dirty = 1'b0;
                    regs_n.state = B_IDLE;
                end
            end
        endcase

        if (disk_wr) begin
            regs_n.dirty = 1'b1;
        end

        // The request fields are valid from the cycle of req on
        req_write = regs_n.req_write;
        req_drive = regs_n.req_drive;
        req_sector = regs_n.req_sector;
    end

    // Port A: MicroBlaze. Port B: the controller, address read at the end of each cycle.
    sector_buf u_buf (
        .clka(buf_clk),
        .ena(buf_en),
        .wea(buf_we),
        .addra(buf_addr),
        .dina(buf_wdata),
        .douta(buf_rdata),
        .clkb(clk),
        .enb(ce),
        .web(disk_wr),
        .addrb(disk_offset[8:0]),
        .dinb(disk_wdata),
        .doutb(disk_rdata)
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            regs <= REGS_RESET;
        end
        else if (ce) begin
            regs <= regs_n;
        end
    end

endmodule
