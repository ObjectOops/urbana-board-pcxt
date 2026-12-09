/* Keyboard: USB HID boot reports and UART characters to XT (set 1) scancodes.
 *
 * The XT keyboard has 83 keys and no E0-prefixed codes: cursor and editing keys use the
 * numeric keypad codes, both Ctrl and both Alt keys share one code each, and keys the XT
 * does not have (F11, F12, Windows, Pause) are ignored. A key held for 500 ms repeats its
 * make code about 10 times a second, as the XT keyboard's typematic does.
 */
#include "kbd.h"
#include "pcxt_hw.h"

#define BREAK 0x80u
#define QUEUE_SIZE 64u
#define REPEAT_DELAY (500u * TICKS_PER_MS)
#define REPEAT_PERIOD (92u * TICKS_PER_MS)

/* XT scancode of each HID usage from 04h (A) to 63h (keypad .); 0 = no XT key */
static const uint8_t HID_TO_XT[0x64] = {
    /* 00 */ 0x00, 0x00, 0x00, 0x00, 0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26,
    /* 10 */ 0x32, 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C, 0x02, 0x03,
    /* 20 */ 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x1C, 0x01, 0x0E, 0x0F, 0x39, 0x0C, 0x0D, 0x1A,
    /* 30 */ 0x1B, 0x2B, 0x2B, 0x27, 0x28, 0x29, 0x33, 0x34, 0x35, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40,
    /* 40 */ 0x41, 0x42, 0x43, 0x44, 0x00, 0x00, 0x37, 0x46, 0x00, 0x52, 0x47, 0x49, 0x53, 0x4F, 0x51, 0x4D,
    /* 50 */ 0x4B, 0x50, 0x48, 0x45, 0x35, 0x37, 0x4A, 0x4E, 0x1C, 0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47,
    /* 60 */ 0x48, 0x49, 0x52, 0x53,
};

/* XT scancode of each modifier bit: LCtrl, LShift, LAlt, LGUI, RCtrl, RShift, RAlt, RGUI */
static const uint8_t MOD_TO_XT[8] = {0x1D, 0x2A, 0x38, 0x00, 0x1D, 0x36, 0x38, 0x00};

#define XT_LSHIFT 0x2A
#define XT_CTRL 0x1D

/* Keys down, by XT code */
static uint32_t down[4];

static uint8_t queue[QUEUE_SIZE];
static unsigned q_head, q_len;

static uint8_t repeat_code;
static uint32_t repeat_at;
static int repeating;

static void put(uint8_t code)
{
    if (q_len < QUEUE_SIZE) {
        queue[(q_head + q_len) % QUEUE_SIZE] = code;
        q_len++;
    }
}

static int is_down(const uint32_t *set, uint8_t c) { return (set[c >> 5] >> (c & 31)) & 1u; }
static void set_down(uint32_t *set, uint8_t c) { set[c >> 5] |= 1u << (c & 31); }

static int is_modifier(uint8_t c)
{
    return c == 0x1D || c == 0x2A || c == 0x36 || c == 0x38;
}

/* Sends the difference between the keys down and the new set: breaks, then makes */
static void update(const uint32_t *now)
{
    for (unsigned c = 1; c < 128; c++) {
        if (is_down(down, (uint8_t)c) && !is_down(now, (uint8_t)c)) {
            put((uint8_t)(c | BREAK));
            if (repeat_code == c) {
                repeat_code = 0;
            }
        }
    }
    for (unsigned c = 1; c < 128; c++) {
        if (!is_down(down, (uint8_t)c) && is_down(now, (uint8_t)c)) {
            put((uint8_t)c);
            if (!is_modifier((uint8_t)c)) {
                repeat_code = (uint8_t)c;
                repeat_at = pcxt_ticks() + REPEAT_DELAY;
                repeating = 1;
            }
        }
    }
    for (unsigned i = 0; i < 4; i++) {
        down[i] = now[i];
    }
}

void kbd_init(void)
{
    for (unsigned i = 0; i < 4; i++) {
        down[i] = 0;
    }
    q_head = 0;
    q_len = 0;
    repeat_code = 0;
    repeating = 0;
}

void kbd_usb_report(const uint8_t report[8])
{
    uint32_t now[4] = {0, 0, 0, 0};
    /* Too many keys: the keyboard reports ErrorRollOver in every slot; keep the old state */
    if (report[2] == 0x01) {
        return;
    }
    for (unsigned b = 0; b < 8; b++) {
        if ((report[0] >> b) & 1u && MOD_TO_XT[b] != 0) {
            set_down(now, MOD_TO_XT[b]);
        }
    }
    for (unsigned i = 2; i < 8; i++) {
        uint8_t u = report[i];
        if (u < sizeof HID_TO_XT && HID_TO_XT[u] != 0) {
            set_down(now, HID_TO_XT[u]);
        }
    }
    update(now);
}

void kbd_release_all(void)
{
    uint32_t none[4] = {0, 0, 0, 0};
    update(none);
}

/* XT code and Shift of the printable ASCII characters from 20h to 7Eh */
static const uint8_t ASCII_TO_XT[95][2] = {
    {0x39, 0}, {0x02, 1}, {0x28, 1}, {0x04, 1}, {0x05, 1}, {0x06, 1}, {0x08, 1}, {0x28, 0}, /*  !"#$%&' */
    {0x0A, 1}, {0x0B, 1}, {0x09, 1}, {0x0D, 1}, {0x33, 0}, {0x0C, 0}, {0x34, 0}, {0x35, 0}, /* ()*+,-./ */
    {0x0B, 0}, {0x02, 0}, {0x03, 0}, {0x04, 0}, {0x05, 0}, {0x06, 0}, {0x07, 0}, {0x08, 0}, /* 01234567 */
    {0x09, 0}, {0x0A, 0}, {0x27, 1}, {0x27, 0}, {0x33, 1}, {0x0D, 0}, {0x34, 1}, {0x35, 1}, /* 89:;<=>? */
    {0x03, 1}, {0x1E, 1}, {0x30, 1}, {0x2E, 1}, {0x20, 1}, {0x12, 1}, {0x21, 1}, {0x22, 1}, /* @ABCDEFG */
    {0x23, 1}, {0x17, 1}, {0x24, 1}, {0x25, 1}, {0x26, 1}, {0x32, 1}, {0x31, 1}, {0x18, 1}, /* HIJKLMNO */
    {0x19, 1}, {0x10, 1}, {0x13, 1}, {0x1F, 1}, {0x14, 1}, {0x16, 1}, {0x2F, 1}, {0x11, 1}, /* PQRSTUVW */
    {0x2D, 1}, {0x15, 1}, {0x2C, 1}, {0x1A, 0}, {0x2B, 0}, {0x1B, 0}, {0x07, 1}, {0x0C, 1}, /* XYZ[\]^_ */
    {0x29, 0}, {0x1E, 0}, {0x30, 0}, {0x2E, 0}, {0x20, 0}, {0x12, 0}, {0x21, 0}, {0x22, 0}, /* `abcdefg */
    {0x23, 0}, {0x17, 0}, {0x24, 0}, {0x25, 0}, {0x26, 0}, {0x32, 0}, {0x31, 0}, {0x18, 0}, /* hijklmno */
    {0x19, 0}, {0x10, 0}, {0x13, 0}, {0x1F, 0}, {0x14, 0}, {0x16, 0}, {0x2F, 0}, {0x11, 0}, /* pqrstuvw */
    {0x2D, 0}, {0x15, 0}, {0x2C, 0}, {0x1A, 1}, {0x2B, 1}, {0x1B, 1}, {0x29, 1},            /* xyz{|}~ */
};

static void tap(uint8_t code, uint8_t mod)
{
    if (mod != 0) {
        put(mod);
    }
    put(code);
    put((uint8_t)(code | BREAK));
    if (mod != 0) {
        put((uint8_t)(mod | BREAK));
    }
}

void kbd_uart_char(uint8_t c)
{
    if (c == '\r' || c == '\n') {
        tap(0x1C, 0);
    }
    else if (c == 0x1B) {
        tap(0x01, 0);
    }
    else if (c == 0x08 || c == 0x7F) {
        tap(0x0E, 0);
    }
    else if (c == '\t') {
        tap(0x0F, 0);
    }
    else if (c >= 1 && c <= 26) {
        tap(ASCII_TO_XT['a' - 0x20 + c - 1][0], XT_CTRL); /* Ctrl+letter */
    }
    else if (c >= 0x20 && c <= 0x7E) {
        tap(ASCII_TO_XT[c - 0x20][0], ASCII_TO_XT[c - 0x20][1] ? XT_LSHIFT : 0);
    }
}

void kbd_task(void)
{
    if (repeat_code != 0 && repeating && (int32_t)(pcxt_ticks() - repeat_at) >= 0) {
        put(repeat_code);
        repeat_at += REPEAT_PERIOD;
    }
    while (q_len > 0 && (pcxt_rd(PCXT_KBD) & 1u) == 0) {
        pcxt_wr(PCXT_KBD, queue[q_head]);
        q_head = (q_head + 1) % QUEUE_SIZE;
        q_len--;
    }
}
