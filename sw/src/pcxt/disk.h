/* Disk images in flash: the floppy drives (switch-selected slots) and the hard disk */
#ifndef DISK_H
#define DISK_H

#include <stdint.h>

/* Reads the image directory from flash */
void disk_init(void);
/* Follows the switches and answers the floppy and hard disk requests; call often */
void disk_task(void);
/* Control register bits the disks need (hard disk present) */
uint32_t disk_control(void);

#endif
