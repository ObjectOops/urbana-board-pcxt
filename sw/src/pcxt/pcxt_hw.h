/* PC/XT register block (rtl/board/pcxt_mmio.sv) and board helpers */
#ifndef PCXT_HW_H
#define PCXT_HW_H

#include <stdint.h>
#include "xil_io.h"
#include "xparameters.h"

/* Base of the M_AXI_PC port in the block design's address map */
#ifndef XPAR_M_AXI_PC_BASEADDR
#error "XPAR_M_AXI_PC_BASEADDR missing: regenerate the platform from the current XSA"
#endif
#define PCXT_BASE XPAR_M_AXI_PC_BASEADDR

#define PCXT_ID_VALUE 0x50435854u

/* Registers (byte offsets) */
#define PCXT_ID         0x0000u
#define PCXT_VERSION    0x0004u
#define PCXT_INPUTS     0x0008u /* 15..0 slide switches, 19..16 buttons */
#define PCXT_HEX        0x000Cu
#define PCXT_LED        0x0010u /* 15..6 shown */
#define PCXT_CONTROL    0x0014u
#define PCXT_KBD        0x0018u /* W: scancode; R: bit 0 = queue full */
#define PCXT_VIDEO      0x001Cu
#define PCXT_FLOPPY_A   0x0020u
#define PCXT_FLOPPY_B   0x0024u
#define PCXT_FDC_REQ    0x0028u
#define PCXT_FDC_ACK    0x002Cu
#define PCXT_IDE_REQ    0x0030u
#define PCXT_IDE_TF0    0x0034u
#define PCXT_IDE_TF1    0x0038u
#define PCXT_IDE_ACK    0x003Cu
#define PCXT_FDC_BUF    0x1000u /* Byte i at word i */
#define PCXT_IDE_BUF    0x1800u

/* Control register */
#define CTL_PC_HOLD     0x01u
#define CTL_NO_CGA_WAIT 0x02u
#define CTL_IDE_ENABLE  0x04u
#define CTL_VOLUME(v)   (((uint32_t)(v) & 0xFu) << 4)

/* Request registers */
#define REQ_PENDING     0x80000000u
#define FDC_REQ_WRITE   0x00010000u

/* Switch assignments */
#define SW_FDA_IN       0x0001u /* Floppy A inserted */
#define SW_FDA_WP       0x0002u /* Floppy A write protected */
#define SW_FDA_SLOT(s)  (((s) >> 2) & 3u)
#define SW_FDB_IN       0x0010u
#define SW_FDB_WP       0x0020u
#define SW_FDB_SLOT(s)  (((s) >> 6) & 3u)
#define SW_HDD          0x0100u /* Hard disk present */

static inline uint32_t pcxt_rd(uint32_t off) { return Xil_In32(PCXT_BASE + off); }
static inline void pcxt_wr(uint32_t off, uint32_t v) { Xil_Out32(PCXT_BASE + off, v); }

/* Time in ticks of the free-running 100 MHz USB timer (wraps after 42 s; compare
   differences only) */
#define TICKS_PER_MS 100000u
uint32_t pcxt_ticks(void);

#endif
