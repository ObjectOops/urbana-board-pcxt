module cpu8088_biu import cpu8088_pkg::*; (
    input  logic        clk, ce, rst,
    input  logic [15:0] cs,          // CS, for code-fetch addresses
    input  logic [7:0]  bus_rdata,
    input  logic        bus_ready,
    output biu_early_t  e,           // state after P1-P3 (chapter 4 S4.5 lists the fields)
    input  biu_cmd_t    cmd,         // commands from P4-P5 (chapter 4 S4.5)
    output cpu_bus_t    bus,         // P2 outputs (chapter 8)
    input logic eu_io_1st // eu_state == IO_1ST
    input logic eu_halt, // eu_state == HLT_2
    input logic lock,
    input logic flag_if,
    input biu_cmd_t c,
);
    typedef struct {
        tstate_t tstate;
        bus_type_t bus_type;
        bus_type_t last_type;
        bus_seg_t bus_seg;
        qs_t qs_out; // register: drives the QS pins
        logic [1:0] s43;
        logic inta_lock;
        logic [2:0] qlen;
        logic popped;
        logic q_pfull;
        logic [7:0] rdata_q;
        logic [7:0] wdata;
        logic t4_d1;
    } regs_t;
    
    // Registers
    regs_t regs;
    
    // Combinational
    regs_t regs_n;
    qs_t        qs_rec; // this cycle's queue op (combinational)
    logic [7:0] qbyte_rec;
    logic pop_now;
    logic flush_now;
    logic is_write;
    logic xfer;
    
    // ---s
    
    logic [7:0] qbyte_out;
    
    // ---e
    
    function automatic logic [1:0] S43(bus_seg_t seg);
        unique case (seg)
            ES: return 2'b00;
            SS: return 2'b01;
            CS, ZERO: return 2'b10;
            DS: return 2'b11;
            default:;
        endcase
    endfunction
    
    assign xfer = (regs.tstate inside { T3, TW }) && bus_ready;

    // Early Block
    always_comb begin
        
        // Defaults
        regs_n = regs;

        // Cycle Start
        qs_rec    = QS_NONE; // P0 default
        qbyte_rec = 8'h00;
        pop_now = 1'b0;
        flush_now = 1'b0;
        is_write = regs.bus_type inside { MEMW, IOW };
        // Combinational T-state set by defaults.
        
        // T-state Actions
        unique case (regs.tstate)
            T1: begin
                regs_n.tstate = T2;
            end
            T2: begin
                regs_n.s43 = S43(regs.bus_seg);
                if (regs.bus_type == INTA) begin
                    regs_n.inta_lock = eu_io_1st;
                end
                regs_n.tstate = T3;
            end
            T3, TW: begin
                if (
                    regs.tstate == T3 
                    && regs.bus_type == CODE 
                    && regs.qlen == 3'd3 
                    && !regs.popped
                ) begin
                    regs_n.q_pfull = 1'b1;
                end
                
                if (!bus_ready) begin
                    regs_n.tstate = TW;
                end
                else begin
                    regs_n.rdata_q = is_write ? regs.wdata : bus_rdata;
                    regs_n.last_type = regs.bus_type;
                    regs_n.bus_type = PASV;
                    regs_n.tstate = T4;
                end
            end
            T4: begin
                // The fetched byte pushed in the queue push below.
                regs_n.tstate = TI;
            end
            TI: begin
                regs_n.tstate = TI;
            end
            default:;
        endcase
        
        // Outputs
        bus.tstate = regs.tstate; // T-state of this cycle
        const static bus_type_t bus_ctype_lut [6] = '{
            T1: regs.bus_type, T2: regs.bus_type, T3: regs.bus_type, TW: bus_type,
            T4: regs.last_type, TI: PASV
        };
        bus.ctype = bus_ctype_lut[regs.tstate];  // type of the cycle in progress: T1..T3/Tw: bus_type; T4: last_type; Ti: PASV
        bus.ale = (regs.tstate == T1);    // tstate == T1
        bus.addr = bus_addr;   // bus_addr, valid T1 .. transfer cycle (not T4, see below) --> it's a don't care for T4
        bus.s43 = (regs.tstate == T2 ? S43(regs.bus_seg) : regs.s43);    // S4:S3: in T2 S43(bus_seg), in T3/Tw/T4 the s43 register
        bus.s5_if = flag_if;  // S5 = flags.IF
        bus.wdata = regs.wdata;  // write data of MEMW/IOW, valid T1 .. transfer cycle, otherwise don't care
        bus.halt = eu_halt;   // 1 in the HLT_2 cycle (one HALT status, chapter 7.5)
        
        // Queue-policy Release
        if (regs.tstate == TI 
            && regs.qlen < 4 
            && (regs.qlen < 3 || regs.last_type != CODE || !t4_d1)
        ) begin
            // Block new code fetches.
            regs_n.q_pfull = 0;
        end
        
        // ---s
        
        if (cmd.flush)    qs_rec = QS_FLUSH;
        else if (cmd.pop) begin
            qs_rec    = cmd.pop_qs;         // QS_FIRST or QS_SUBS
            qbyte_rec = q_front;
        end
        
        // ... rest of P6-P9 ...
    end
    
    always_ff @(posedge clk) begin
        regs <= regs_n;
    end
    
    // ---s

    // always_ff @(posedge clk)
    // if (rst)     begin qs_out <= QS_NONE; qbyte_out <= '0; end
    // else if (ce) begin qs_out <= qs_rec;  qbyte_out <= qbyte_rec; end

    // always_ff @(posedge clk) if (rst) s <= RESET_VALUE; else if (ce) s <= s_n;
    
    // ---e
endmodule
