/* Configuration flash (MT25QL128, 16 MB) through the AXI Quad SPI controller */
#ifndef FLASH_H
#define FLASH_H

#include <stdint.h>

#define FLASH_SIZE      0x1000000u
#define FLASH_IMAGE_BASE 0x2F0000u /* Disk directory and images; below is the bitstream */

int flash_init(void);
/* Reads len bytes (within one 4 KB block); sees data written but not yet flushed */
int flash_read(uint32_t addr, uint8_t *buf, uint32_t len);
/* Writes len bytes (within one 4 KB block, at or above FLASH_IMAGE_BASE) into the block
   cache; the block reaches the flash when another block is written, at flash_flush, or
   after a second without writes (flash_task) */
int flash_write(uint32_t addr, const uint8_t *buf, uint32_t len);
void flash_flush(void);
void flash_task(void);

#endif
