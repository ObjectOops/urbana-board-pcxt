/* Configuration flash (MT25QL128, 16 MB) through the AXI Quad SPI controller.
 *
 * Single-line SPI commands with 3-byte addresses: READ (03h), PAGE PROGRAM (02h, 256 bytes),
 * 4 KB SUBSECTOR ERASE (20h), WRITE ENABLE (06h), READ STATUS (05h), READ ID (9Fh). Writes
 * go through a one-block cache: the 4 KB block is read, changed in memory, and written back
 * (erase, then 16 pages) when another block is written, on request, or after a second
 * without writes. Erase and program are refused below FLASH_IMAGE_BASE (the bitstream).
 */
#include <string.h>
#include "flash.h"
#include "pcxt_hw.h"
#include "xspi.h"
#include "xil_printf.h"

#define CMD_READ    0x03u
#define CMD_PROGRAM 0x02u
#define CMD_ERASE4K 0x20u
#define CMD_WREN    0x06u
#define CMD_STATUS  0x05u
#define CMD_ID      0x9Fu

#define BLOCK 4096u
#define PAGE 256u
#define CHUNK 512u
#define FLUSH_IDLE (1000u * TICKS_PER_MS)

static XSpi spi;
static uint8_t tx[4 + CHUNK];
static uint8_t rx[4 + CHUNK];

static uint8_t cache[BLOCK];
static uint32_t cache_addr;
static int cache_valid, cache_dirty;
static uint32_t last_write;

static int xfer(unsigned n)
{
    return XSpi_Transfer(&spi, tx, rx, n) == XST_SUCCESS ? 0 : -1;
}

static void cmd_addr(uint8_t cmd, uint32_t addr)
{
    tx[0] = cmd;
    tx[1] = (uint8_t)(addr >> 16);
    tx[2] = (uint8_t)(addr >> 8);
    tx[3] = (uint8_t)addr;
}

static int wait_ready(void)
{
    do {
        tx[0] = CMD_STATUS;
        tx[1] = 0;
        if (xfer(2) != 0) {
            return -1;
        }
    } while (rx[1] & 1u);
    return 0;
}

static int write_enable(void)
{
    tx[0] = CMD_WREN;
    return xfer(1);
}

/* Reads from the flash itself, in chunks */
static int raw_read(uint32_t addr, uint8_t *buf, uint32_t len)
{
    while (len > 0) {
        uint32_t n = len < CHUNK ? len : CHUNK;
        cmd_addr(CMD_READ, addr);
        memset(tx + 4, 0, n);
        if (xfer(4 + n) != 0) {
            return -1;
        }
        memcpy(buf, rx + 4, n);
        addr += n;
        buf += n;
        len -= n;
    }
    return 0;
}

static int write_block(uint32_t addr, const uint8_t *data)
{
    if (addr < FLASH_IMAGE_BASE || addr >= FLASH_SIZE) {
        xil_printf("flash: refused write at %x\r\n", addr);
        return -1;
    }
    if (write_enable() != 0) {
        return -1;
    }
    cmd_addr(CMD_ERASE4K, addr);
    if (xfer(4) != 0 || wait_ready() != 0) {
        return -1;
    }
    for (uint32_t p = 0; p < BLOCK; p += PAGE) {
        if (write_enable() != 0) {
            return -1;
        }
        cmd_addr(CMD_PROGRAM, addr + p);
        memcpy(tx + 4, data + p, PAGE);
        if (xfer(4 + PAGE) != 0 || wait_ready() != 0) {
            return -1;
        }
    }
    return 0;
}

int flash_init(void)
{
    XSpi_Config *cfg = XSpi_LookupConfig(XPAR_AXI_QUAD_SPI_FLASH_DEVICE_ID);
    if (cfg == NULL || XSpi_CfgInitialize(&spi, cfg, cfg->BaseAddress) != XST_SUCCESS) {
        xil_printf("flash: no SPI controller\r\n");
        return -1;
    }
    XSpi_SetOptions(&spi, XSP_MASTER_OPTION | XSP_MANUAL_SSELECT_OPTION);
    XSpi_Start(&spi);
    XSpi_IntrGlobalDisable(&spi);
    XSpi_SetSlaveSelect(&spi, 1);
    tx[0] = CMD_ID;
    tx[1] = tx[2] = tx[3] = 0;
    if (xfer(4) != 0) {
        return -1;
    }
    xil_printf("flash: ID %02x %02x %02x\r\n", rx[1], rx[2], rx[3]);
    cache_valid = 0;
    cache_dirty = 0;
    return 0;
}

int flash_read(uint32_t addr, uint8_t *buf, uint32_t len)
{
    if (cache_valid && (addr & ~(BLOCK - 1)) == cache_addr) {
        memcpy(buf, cache + (addr - cache_addr), len);
        return 0;
    }
    return raw_read(addr, buf, len);
}

void flash_flush(void)
{
    if (cache_valid && cache_dirty) {
        if (write_block(cache_addr, cache) != 0) {
            xil_printf("flash: write failed at %x\r\n", cache_addr);
        }
        cache_dirty = 0;
    }
}

int flash_write(uint32_t addr, const uint8_t *buf, uint32_t len)
{
    uint32_t block = addr & ~(BLOCK - 1);
    if (block < FLASH_IMAGE_BASE || addr + len > block + BLOCK) {
        return -1;
    }
    if (!cache_valid || cache_addr != block) {
        flash_flush();
        if (raw_read(block, cache, BLOCK) != 0) {
            cache_valid = 0;
            return -1;
        }
        cache_addr = block;
        cache_valid = 1;
    }
    memcpy(cache + (addr - block), buf, len);
    cache_dirty = 1;
    last_write = pcxt_ticks();
    return 0;
}

void flash_task(void)
{
    if (cache_dirty && (uint32_t)(pcxt_ticks() - last_write) > FLUSH_IDLE) {
        flash_flush();
    }
}
