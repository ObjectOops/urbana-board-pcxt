/* Keyboard: USB HID boot reports and UART characters to XT (set 1) scancodes */
#ifndef KBD_H
#define KBD_H

#include <stdint.h>

void kbd_init(void);
/* A boot keyboard report: modifiers, reserved, six key usages */
void kbd_usb_report(const uint8_t report[8]);
/* The keyboard went away: release every key */
void kbd_release_all(void);
/* A character from the serial console, typed as one key press (with Shift or Ctrl) */
void kbd_uart_char(uint8_t c);
/* Typematic repeat and the queue to the PC; call often */
void kbd_task(void);

#endif
