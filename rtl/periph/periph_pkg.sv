// Types shared by the PC/XT system bus and its peripherals.
package periph_pkg;

    // I/O devices on the system bus, selected by port address
    typedef enum logic [3:0] {
        DEV_NONE, // Unmapped, reads FFh
        DEV_DMA,  // 8237 DMA controller, 000h to 01Fh
        DEV_PIC,  // 8259 interrupt controller, 020h to 03Fh
        DEV_PIT,  // 8253 timer, 040h to 05Fh
        DEV_PPI,  // 8255 peripheral interface, 060h to 07Fh
        DEV_PAGE, // DMA page registers, 081h, 082h, 083h, and 087h
        DEV_NMI,  // NMI mask register, 0A0h to 0BFh, write only
        DEV_CGA,  // CGA, 3D0h to 3DFh
        DEV_FDC,  // Floppy disk controller, 3F0h to 3F7h
        DEV_IDE   // XT-IDE hard disk controller, 300h to 30Fh
    } io_dev_t;

    // Memory regions of the CPU address space
    typedef enum logic [2:0] {
        MEM_NONE,  // Open bus, reads FFh
        MEM_RAM,   // Conventional RAM from 0 to the configured size
        MEM_VRAM,  // CGA video RAM, B8000h to BFFFFh
        MEM_OPTROM, // Hard disk option ROM, C8000h to CAFFFh (12 KB)
        MEM_ROM    // BIOS ROM, FE000h to FFFFFh
    } mem_region_t;

    // I/O access as a peripheral sees it. The strobes are true for one CPU cycle, the
    // transfer cycle. A read returns the data the device drives in that cycle, and its
    // side effects take place at the end of the cycle.
    typedef struct packed {
        logic [3:0] addr;  // Port address bits 3 to 0, the device uses what it needs
        logic       rd;
        logic       wr;
        logic [7:0] wdata;
    } io_req_t;

    // A completed I/O transfer, for logging in simulation
    typedef struct packed {
        logic        valid;
        logic        write;
        logic        mapped; // False when no device decodes the port
        logic [15:0] port;
        logic [7:0]  data;   // Write data, or the data the CPU read
    } io_trace_t;

endpackage
