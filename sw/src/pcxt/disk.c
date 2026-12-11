/* Disk images in flash: the floppy drives and the hard disk.
 *
 * Flash layout (scripts/disk/mkflash.py writes it): a directory at FLASH_IMAGE_BASE, then
 * the images. Directory (little endian): "PCXTDISK", u32 version (1), u32 entry count, then
 * entries of 32 bytes: u32 flash address, u32 size, u16 cylinders, u8 heads, u8 sectors per
 * track, u8 kind (1 = floppy, 2 = hard disk), 3 reserved bytes, 16-byte name. Floppy
 * entries are slots 0 to 3 in order; the first hard disk entry is the hard disk.
 *
 * Switches: SW0/SW4 floppy A/B inserted, SW1/SW5 write protected, SW3-2/SW7-6 slot,
 * SW8 hard disk present (read at reset of the PC by the BIOS, so change it before a reset).
 *
 * Floppy: the bridge asks for one 512-byte sector of a drive's image (by offset / 512).
 * Hard disk: the XT-IDE controller passes each command and each finished data buffer; this
 * file answers as an ATA disk (IDENTIFY, READ/WRITE SECTORS, and the no-data commands).
 */
#include <string.h>
#include "disk.h"
#include "flash.h"
#include "pcxt_hw.h"
#include "xil_printf.h"

#define MAX_ENTRIES 8
#define SECTOR 512u

/* ATA status and error bits */
#define ST_DRDY 0x40u
#define ST_DSC  0x10u
#define ST_DRQ  0x08u
#define ST_ERR  0x01u
#define ER_ABRT 0x04u
#define ER_IDNF 0x10u
#define ST_READY (ST_DRDY | ST_DSC)

typedef struct {
    uint32_t addr, size;
    uint16_t cyls;
    uint8_t heads, sectors, kind;
    char name[17];
} entry_t;

static entry_t entries[MAX_ENTRIES];
static int n_floppy;
static const entry_t *floppy_slot[4];
static const entry_t *hdd;

static uint32_t last_sw = 0xFFFFFFFFu;
static const entry_t *drive_image[2];

static uint8_t sector[SECTOR];

/* Hard disk command in progress */
enum { IDE_NONE, IDE_READ, IDE_WRITE, IDE_IDENTIFY };
static int ide_op;
static uint32_t ide_lba, ide_left;
static uint8_t log_heads, log_sectors; /* Logical CHS geometry (INITIALIZE DEVICE PARAMETERS) */
static uint8_t ide_cmd, ide_dh;        /* Last command, for the trace */
static uint32_t ide_tf0;
static int old_tf0;                    /* Register block version 2: task file register shifted */

static uint32_t rd32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

/* Serial trace: SW15 traces hard disk commands and sectors, SW14 floppy sectors. Errors
   print always. Each traced sector costs a few milliseconds of serial output. */
#define SW_TRACE_IDE 0x8000u
#define SW_TRACE_FDC 0x4000u
static uint32_t trace_sw;

static void dump16(const char *tag, const uint8_t *p)
{
    xil_printf("  %s", tag);
    for (unsigned i = 0; i < 16; i++) {
        xil_printf(" %02x", p[i]);
    }
    xil_printf("\r\n");
}

/* Prints a sector's first and last 16 bytes, then checks that the PC-side buffer holds
   the same bytes (it is what the PC will read) */
static void trace_sector(uint32_t buf_base)
{
    uint8_t back[4];
    dump16("head", sector);
    dump16("tail", sector + SECTOR - 16);
    back[0] = (uint8_t)pcxt_rd(buf_base);
    back[1] = (uint8_t)pcxt_rd(buf_base + 4);
    back[2] = (uint8_t)pcxt_rd(buf_base + 4 * 510);
    back[3] = (uint8_t)pcxt_rd(buf_base + 4 * 511);
    if (back[0] != sector[0] || back[1] != sector[1] || back[2] != sector[510] || back[3] != sector[511]) {
        xil_printf("  BUFFER MISMATCH: read back %02x %02x .. %02x %02x\r\n", back[0], back[1], back[2], back[3]);
    }
}

void disk_init(void)
{
    const uint8_t *dir = sector; /* The directory fits one sector */
    unsigned count;
    n_floppy = 0;
    hdd = NULL;
    /* A MicroBlaze reset (BTN3) clears the PC-side registers but keeps this program's
       variables (they live in the BRAM): forget the cached switch state so the first
       disk_task rewrites the floppy registers */
    last_sw = 0xFFFFFFFFu;
    drive_image[0] = NULL;
    drive_image[1] = NULL;
    ide_op = IDE_NONE;
    old_tf0 = pcxt_rd(PCXT_VERSION) < 3;
    if (old_tf0) {
        xil_printf("disk: register block version 2, task file workaround on\r\n");
    }
    if (flash_read(FLASH_IMAGE_BASE, sector, SECTOR) != 0 || memcmp(dir, "PCXTDISK", 8) != 0) {
        xil_printf("disk: no image directory at %x\r\n", FLASH_IMAGE_BASE);
        return;
    }
    count = rd32(dir + 12);
    if (count > MAX_ENTRIES) {
        count = MAX_ENTRIES;
    }
    for (unsigned i = 0; i < count; i++) {
        const uint8_t *e = dir + 16 + 32 * i;
        entry_t *x = &entries[i];
        x->addr = rd32(e);
        x->size = rd32(e + 4);
        x->cyls = (uint16_t)(e[8] | e[9] << 8);
        x->heads = e[10];
        x->sectors = e[11];
        x->kind = e[12];
        memcpy(x->name, e + 16, 16);
        x->name[16] = 0;
        if (x->kind == 1 && n_floppy < 4) {
            floppy_slot[n_floppy++] = x;
        }
        else if (x->kind == 2 && hdd == NULL) {
            hdd = x;
            log_heads = x->heads;
            log_sectors = x->sectors;
        }
        xil_printf("disk: %s %s, %d KB, %d/%d/%d\r\n", x->kind == 1 ? "floppy" : "hard disk",
                   x->name, (int)(x->size / 1024), x->cyls, x->heads, x->sectors);
    }
}

uint32_t disk_control(void)
{
    uint32_t sw = pcxt_rd(PCXT_INPUTS) & 0xFFFFu;
    return (hdd != NULL && (sw & SW_HDD)) ? CTL_IDE_ENABLE : 0;
}

/* Floppy drive registers from the switches */
static void update_floppies(uint32_t sw)
{
    for (unsigned d = 0; d < 2; d++) {
        uint32_t in = d ? (sw & SW_FDB_IN) : (sw & SW_FDA_IN);
        uint32_t wp = d ? (sw & SW_FDB_WP) : (sw & SW_FDA_WP);
        unsigned slot = d ? SW_FDB_SLOT(sw) : SW_FDA_SLOT(sw);
        const entry_t *e = (in && (int)slot < n_floppy) ? floppy_slot[slot] : NULL;
        uint32_t reg = 0;
        if (e != NULL) {
            reg = 1u | (wp ? 2u : 0u) | ((uint32_t)e->cyls << 8) | ((uint32_t)e->heads << 16)
                | ((uint32_t)e->sectors << 24);
        }
        if (e != drive_image[d]) {
            xil_printf("floppy %c: %s\r\n", 'A' + d, e ? e->name : "empty");
        }
        drive_image[d] = e;
        pcxt_wr(d ? PCXT_FLOPPY_B : PCXT_FLOPPY_A, reg);
    }
}

static void buf_put(uint32_t base, const uint8_t *data)
{
    for (unsigned i = 0; i < SECTOR; i++) {
        pcxt_wr(base + 4 * i, data[i]);
    }
}

static void buf_get(uint32_t base, uint8_t *data)
{
    for (unsigned i = 0; i < SECTOR; i++) {
        data[i] = (uint8_t)pcxt_rd(base + 4 * i);
    }
}

/* Reads sector lba of an image into sector[]; FFh past its end */
static void image_read(const entry_t *e, uint32_t lba)
{
    if (e != NULL && (lba + 1) * SECTOR <= e->size && flash_read(e->addr + lba * SECTOR, sector, SECTOR) == 0) {
        return;
    }
    xil_printf("disk: read of %s sector %d failed (%s), FFh returned\r\n", e ? e->name : "no image",
               (int)lba, e == NULL ? "no image" : (lba + 1) * SECTOR > e->size ? "past end" : "flash");
    memset(sector, 0xFF, SECTOR);
}

static void image_write(const entry_t *e, uint32_t lba)
{
    if (e != NULL && (lba + 1) * SECTOR <= e->size) {
        flash_write(e->addr + lba * SECTOR, sector, SECTOR);
    }
}

static void serve_floppy(uint32_t req)
{
    unsigned drive = (req >> 12) & 3u;
    uint32_t lba = req & 0xFFFu;
    const entry_t *e = drive < 2 ? drive_image[drive] : NULL;
    int trace = (trace_sw & SW_TRACE_FDC) != 0;
    if (req & FDC_REQ_WRITE) {
        buf_get(PCXT_FDC_BUF, sector);
        image_write(e, lba);
        if (trace) {
            xil_printf("fd%c W lba %d\r\n", 'A' + drive, (int)lba);
        }
    }
    else {
        image_read(e, lba);
        buf_put(PCXT_FDC_BUF, sector);
        if (trace) {
            xil_printf("fd%c R lba %d\r\n", 'A' + drive, (int)lba);
            trace_sector(PCXT_FDC_BUF);
        }
    }
    pcxt_wr(PCXT_FDC_ACK, 1);
}

/* Hard Disk */

static void ide_answer(uint32_t status, uint32_t error, int host_writes)
{
    if (status & ST_ERR) {
        xil_printf("ide: cmd %02x tf %08x dh %02x -> ERROR status %02x error %02x\r\n", ide_cmd, (unsigned)ide_tf0,
                   ide_dh, (int)status, (int)error);
    }
    else if (trace_sw & SW_TRACE_IDE) {
        xil_printf("  -> status %02x%s\r\n", (int)status, host_writes ? " (host writes)" : "");
    }
    pcxt_wr(PCXT_IDE_ACK, status | error << 8 | (host_writes ? 0x10000u : 0u));
}

static void put_word(unsigned w, uint16_t v)
{
    sector[2 * w] = (uint8_t)v;
    sector[2 * w + 1] = (uint8_t)(v >> 8);
}

/* ATA string: two characters per word, the first in the high byte, padded with spaces */
static void put_string(unsigned w, unsigned words, const char *s)
{
    for (unsigned i = 0; i < 2 * words; i++) {
        char c = *s ? *s++ : ' ';
        sector[2 * (w + i / 2) + (i % 2 ? 0 : 1)] = (uint8_t)c;
    }
}

static uint32_t hdd_sectors(void)
{
    uint32_t chs = (uint32_t)hdd->cyls * hdd->heads * hdd->sectors;
    uint32_t sz = hdd->size / SECTOR;
    return chs < sz ? chs : sz;
}

static void identify(void)
{
    uint32_t total = hdd_sectors();
    memset(sector, 0, SECTOR);
    put_word(0, 0x0040);          /* Fixed disk */
    put_word(1, hdd->cyls);
    put_word(3, hdd->heads);
    put_word(6, hdd->sectors);
    put_string(10, 10, "PCXT0001");
    put_word(20, 3);
    put_word(21, 1);
    put_string(23, 4, "1.0");
    put_string(27, 20, "PCXT FLASH DISK");
    put_word(47, 0);              /* No block (multiple) mode */
    put_word(49, 0x0200);         /* LBA */
    put_word(51, 0x0200);
    put_word(53, 0x0001);         /* Words 54 to 58 valid */
    put_word(54, hdd->cyls);
    put_word(55, hdd->heads);
    put_word(56, hdd->sectors);
    put_word(57, (uint16_t)total);
    put_word(58, (uint16_t)(total >> 16));
    put_word(60, (uint16_t)total);
    put_word(61, (uint16_t)(total >> 16));
}

static void serve_ide(uint32_t req)
{
    uint32_t tf0 = pcxt_rd(PCXT_IDE_TF0); /* {cyl high, cyl low, sector, count} */
    if (old_tf0) {
        /* Register block version 2 returns {cyl low, sector, count, features} here and
           does not show cylinder high: take it as 0 (true for disks below 64K sectors in
           LBA mode and below 256 cylinders in CHS mode) */
        tf0 >>= 8;
    }
    uint32_t tf1 = pcxt_rd(PCXT_IDE_TF1); /* {drive/head, features} */
    uint8_t cmd = (uint8_t)req;
    uint8_t dh = (uint8_t)(tf1 >> 8);
    int trace = (trace_sw & SW_TRACE_IDE) != 0;

    if (req & 0x100u) {
        /* A data buffer is done */
        if (ide_op == IDE_READ) {
            if (--ide_left != 0) {
                image_read(hdd, ++ide_lba);
                buf_put(PCXT_IDE_BUF, sector);
                if (trace) {
                    xil_printf("ide: next sector, lba %d, %d left\r\n", (int)ide_lba, (int)ide_left);
                    trace_sector(PCXT_IDE_BUF);
                }
                ide_answer(ST_READY | ST_DRQ, 0, 0);
                return;
            }
        }
        else if (ide_op == IDE_WRITE) {
            buf_get(PCXT_IDE_BUF, sector);
            if (trace) {
                xil_printf("ide: write data, lba %d\r\n", (int)ide_lba);
                dump16("head", sector);
                dump16("tail", sector + SECTOR - 16);
            }
            image_write(hdd, ide_lba++);
            if (--ide_left != 0) {
                ide_answer(ST_READY | ST_DRQ, 0, 1);
                return;
            }
        }
        ide_op = IDE_NONE;
        ide_answer(ST_READY, 0, 0);
        return;
    }

    /* A command; only the master drive exists */
    ide_cmd = cmd;
    ide_dh = dh;
    ide_tf0 = tf0;
    if (trace) {
        xil_printf("ide: cmd %02x count %d sector %d cyl %d dh %02x features %02x (logical %d heads %d sectors)\r\n",
                   cmd, (int)(tf0 & 0xFFu), (int)((tf0 >> 8) & 0xFFu), (int)((tf0 >> 16) & 0xFFFFu), dh,
                   (int)(tf1 & 0xFFu), log_heads, log_sectors);
    }
    ide_op = IDE_NONE;
    if (hdd == NULL || (dh & 0x10u)) {
        ide_answer(ST_READY | ST_ERR, ER_ABRT, 0);
        return;
    }
    if (cmd == 0x20 || cmd == 0x21 || cmd == 0x30 || cmd == 0x31 || cmd == 0x40 || cmd == 0x41) {
        uint32_t count = tf0 & 0xFFu;
        uint32_t lba;
        if (count == 0) {
            count = 256;
        }
        if (dh & 0x40u) {
            lba = (dh & 0x0Fu) << 24 | (tf0 >> 24) << 16 | ((tf0 >> 16) & 0xFFu) << 8 | ((tf0 >> 8) & 0xFFu);
        }
        else {
            uint32_t cyl = (tf0 >> 16) & 0xFFFFu;
            uint32_t s = (tf0 >> 8) & 0xFFu;
            lba = (cyl * log_heads + (dh & 0x0Fu)) * log_sectors + s - 1;
        }
        if (lba + count > hdd_sectors()) {
            ide_answer(ST_READY | ST_ERR, ER_IDNF, 0);
            return;
        }
        ide_lba = lba;
        ide_left = count;
        if (trace) {
            xil_printf("  lba %d, %d sectors, flash %x\r\n", (int)lba, (int)count, (unsigned)(hdd->addr + lba * SECTOR));
        }
        if (cmd == 0x20 || cmd == 0x21) {
            ide_op = IDE_READ;
            image_read(hdd, lba);
            buf_put(PCXT_IDE_BUF, sector);
            if (trace) {
                trace_sector(PCXT_IDE_BUF);
            }
            ide_answer(ST_READY | ST_DRQ, 0, 0);
        }
        else if (cmd == 0x30 || cmd == 0x31) {
            ide_op = IDE_WRITE;
            ide_answer(ST_READY | ST_DRQ, 0, 1);
        }
        else {
            ide_answer(ST_READY, 0, 0); /* READ VERIFY: nothing to check */
        }
        return;
    }
    switch (cmd) {
    case 0xEC: /* IDENTIFY DEVICE */
        identify();
        buf_put(PCXT_IDE_BUF, sector);
        ide_op = IDE_IDENTIFY;
        ide_answer(ST_READY | ST_DRQ, 0, 0);
        break;
    case 0x91: /* INITIALIZE DEVICE PARAMETERS: logical heads and sectors per track */
        log_heads = (uint8_t)((dh & 0x0Fu) + 1);
        log_sectors = (uint8_t)tf0;
        ide_answer(ST_READY, 0, 0);
        break;
    case 0xEF: /* SET FEATURES */
        ide_answer(ST_READY, 0, 0);
        break;
    default:
        if ((cmd & 0xF0u) == 0x10u || (cmd & 0xF0u) == 0x70u) { /* RECALIBRATE, SEEK */
            ide_answer(ST_READY, 0, 0);
        }
        else {
            ide_answer(ST_READY | ST_ERR, ER_ABRT, 0);
        }
        break;
    }
}

void disk_task(void)
{
    uint32_t sw = pcxt_rd(PCXT_INPUTS) & 0xFFFFu;
    uint32_t req;
    if (sw != last_sw) {
        update_floppies(sw);
        if ((sw ^ last_sw) & (SW_TRACE_IDE | SW_TRACE_FDC)) {
            xil_printf("trace: hard disk %s, floppy %s\r\n", (sw & SW_TRACE_IDE) ? "on" : "off",
                       (sw & SW_TRACE_FDC) ? "on" : "off");
        }
        trace_sw = sw;
        last_sw = sw;
    }
    req = pcxt_rd(PCXT_FDC_REQ);
    if (req & REQ_PENDING) {
        serve_floppy(req);
    }
    req = pcxt_rd(PCXT_IDE_REQ);
    if (req & REQ_PENDING) {
        serve_ide(req);
    }
}
