/* PC/XT board firmware: USB keyboard (MAX3421E), serial console keyboard, floppy and hard
 * disk images in the configuration flash.
 *
 * Start: hold the PC in reset, read the flash directory, set the floppy drives from the
 * switches, start USB (about 3 s, the USB library checks its timer), then let the PC run.
 * Main loop: USB host tasks and keyboard polling, characters from the serial console as
 * key presses, the scancode queue, disk requests, and the flash write-back.
 */
/* The USB library's headers first: they declare FALSE and TRUE as enumerators, which the
   Xilinx headers would otherwise define as macros first (the starter code's order) */
#include "../lw_usb/GenericMacros.h"
#include "../lw_usb/GenericTypeDefs.h"
#include "../lw_usb/MAX3421E.h"
#include "../lw_usb/USB.h"
#include "../lw_usb/usb_ch9.h"
#include "../lw_usb/transfer.h"
#include "../lw_usb/HID.h"
#include "../platform.h"
#include "xparameters.h"
#include "xil_printf.h"
#include "xtmrctr.h"
#include "xuartlite_l.h"
#include "pcxt_hw.h"
#include "kbd.h"
#include "flash.h"
#include "disk.h"

#define VOLUME 8u
#define KBD_POLL (4u * TICKS_PER_MS)

extern XTmrCtr Usb_timer; /* Started by MAX3421E_init at 100 MHz */

static int timer_ready;

/* MAX3421E_init starts the timer without auto reload, so it stops at its terminal count
   after 42.9 s and time stands still (keyboard polling, typematic and the flash write-back
   all wait on it). Restart it to wrap around instead. */
static void usb_init(void)
{
    MAX3421E_init();
    XTmrCtr_Stop(&Usb_timer, 0);
    XTmrCtr_SetOptions(&Usb_timer, 0, XTC_AUTO_RELOAD_OPTION);
    XTmrCtr_SetResetValue(&Usb_timer, 0, 0);
    XTmrCtr_Start(&Usb_timer, 0);
    timer_ready = 1;
    USB_init();
}

uint32_t pcxt_ticks(void)
{
    return timer_ready ? XTmrCtr_GetValue(&Usb_timer, 0) : 0;
}

/* USB keyboard: find it when the device is configured, then poll it */
static void usb_keyboard(void)
{
    static int running, keyboard;
    static uint32_t next_poll;
    BYTE state = GetUsbTaskState();

    if (state == USB_STATE_RUNNING) {
        if (!running) {
            running = 1;
            keyboard = 0;
            next_poll = pcxt_ticks(); /* usb_init restarted the timer */
            for (BYTE i = 1; i < USB_NUMDEVICES; i++) {
                DEV_RECORD *d = GetDevtable(i);
                if (d->epinfo != NULL && d->devclass == HID_K) {
                    keyboard = 1;
                }
            }
            xil_printf(keyboard ? "USB keyboard ready\r\n" : "USB device is not a keyboard\r\n");
        }
        else if (keyboard && (int32_t)(pcxt_ticks() - next_poll) >= 0) {
            BOOT_KBD_REPORT r;
            next_poll = pcxt_ticks() + KBD_POLL;
            if (kbdPoll(&r) == 0) {
                kbd_usb_report((const uint8_t *)&r);
            }
        }
    }
    else if (running && state != USB_STATE_ERROR) {
        /* The device went away: release its keys and restart the host controller */
        running = 0;
        keyboard = 0;
        kbd_release_all();
        usb_init();
    }
}

int main(void)
{
    uint32_t control;

    init_platform();
    xil_printf("\r\nPC/XT board firmware\r\n");
    if (pcxt_rd(PCXT_ID) != PCXT_ID_VALUE) {
        xil_printf("PC/XT registers not found at %x\r\n", PCXT_BASE);
    }
    pcxt_wr(PCXT_CONTROL, CTL_PC_HOLD | CTL_VOLUME(VOLUME));

    kbd_init();
    flash_init();
    disk_init();
    disk_task();

    xil_printf("starting USB\r\n");
    usb_init();

    control = CTL_VOLUME(VOLUME) | disk_control();
    pcxt_wr(PCXT_CONTROL, control);
    xil_printf("PC running\r\n");

    while (1) {
        uint32_t c;
        MAX3421E_Task();
        USB_Task();
        usb_keyboard();
        while (!XUartLite_IsReceiveEmpty(STDIN_BASEADDRESS)) {
            kbd_uart_char(XUartLite_RecvByte(STDIN_BASEADDRESS));
        }
        kbd_task();
        disk_task();
        flash_task();
        /* The hard disk switch takes effect at the next PC reset (the BIOS looks once) */
        c = CTL_VOLUME(VOLUME) | disk_control();
        if (c != control) {
            control = c;
            pcxt_wr(PCXT_CONTROL, control);
        }
    }
    cleanup_platform();
    return 0;
}
