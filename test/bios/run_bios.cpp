// Interactive BIOS simulation of the PC/XT system. It loads a BIOS ROM into tb_pcxt
// through XSI, resets the system, and then runs it in batches of CPU cycles. After
// every batch it redraws the CGA text screen in the console with ANSI colors and sends
// the keys typed on the host to the keyboard as XT scancodes.
//
// Usage (from the build directory):
//   run_bios [options]
// Options:
//   --bios FILE      BIOS image, at most 8 KB, placed at the top of FE000h to FFFFFh
//                    (default: roms/GLABIOS_0.4.0_8X.ROM of the repository)
//   --skip-ram-test  write the warm-boot flag 1234h at 0040:0072 before reset
//   --ram KB         conventional RAM in KB, a multiple of 16, at most 736 (default 640)
//   --switches HEX   configuration switches SW1, bit 0 = switch 1, 1 = off (default 6D:
//                    no 8087, all memory banks, CGA 80x25, two floppy drives)
//   --cycles N       stop after N CPU cycles (default: run until quit)
//   --batch N        CPU cycles per batch between screen updates (default 20000)
//   --headless       no live screen; print the final screen at exit
//   --io-log FILE    write I/O accesses to unmapped ports to FILE
//   --io-log-all     with --io-log: write every I/O access
//   --vcd FROM N     dump pcxt.vcd for the batches that overlap cycles FROM to FROM+N
//                    (uses the debug snapshot)
//   --wdb FILE       write a Vivado waveform database of the whole run, every signal
//                    (uses the debug snapshot; limit the run with --cycles)
// Keys: Ctrl+] quits. Everything else goes to the keyboard.

#include "xsi_loader.h"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#ifdef _WIN32
#include <conio.h>
#include <windows.h>
#ifndef ENABLE_VIRTUAL_TERMINAL_PROCESSING // Missing from older MinGW headers
#define ENABLE_VIRTUAL_TERMINAL_PROCESSING 0x0004
#endif
#else
#include <fcntl.h>
#include <termios.h>
#include <unistd.h>
#endif

namespace {

// Command port of tb_pcxt.sv, keep in step
enum Op : uint32_t { OP_NOP, OP_ROM, OP_MEM, OP_CONFIG, OP_RESET, OP_RUN, OP_READ, OP_KEY, OP_FLOPPY, OP_DISK, OP_HDISK, OP_HDGEOM, OP_OPTROM };

enum Item : uint32_t {
    RD_VRAM = 0x0000, RD_CYCLES = 0x1000, RD_CGA = 0x1001, RD_VWRITES = 0x1002,
    RD_LOGLEN = 0x1003, RD_LOGPOP = 0x1004, RD_CPU = 0x1005, RD_FB = 0x10000
};

const double CPU_HZ = 14318180.0 / 3.0;

struct Options {
    std::string bios = "../../../roms/GLABIOS_0.4.0_8X.ROM";
    bool skip_ram_test = false;
    unsigned ram_kb = 640;
    unsigned switches = 0x6D;
    uint64_t cycles = 0;
    uint64_t batch = 20000;
    bool headless = false;
    std::string io_log;
    bool io_log_all = false;
    bool vcd = false;
    uint64_t vcd_from = 0, vcd_len = 0;
    std::string wdb;
    bool cga_waits = true;
    std::string frame;
    std::string floppy[2];
    std::string xub;
    std::string hd;
    unsigned hd_c = 0, hd_h = 0, hd_s = 0;
};

// The testbench through its top-level ports
class Bench {
public:
    // The simulator kernel writes a WDB even when nothing is traced
    Bench(bool debug, const std::string& wdb)
        : design_(design_lib(debug), kernel_lib(), wdb.empty() ? "xsim_bios.wdb" : wdb, "xsim_bios.log") {
        if (!wdb.empty()) {
            design_.trace_all();
        }
        stb_ = design_.port("cmd_stb");
        op_ = design_.port("cmd_op");
        addr_ = design_.port("cmd_addr");
        data_ = design_.port("cmd_data");
        vcd_en_ = design_.port("vcd_en");
        done_ = design_.port("done");
        rd_data_ = design_.port("rd_data");
        put(vcd_en_, 0);
        put(op_, OP_NOP);
        put(addr_, 0);
        put(data_, 0);
        put(stb_, 0);
        design_.run(10);
    }

    // A change of cmd_stb executes the command. RESET and RUN take simulation time, so
    // time is advanced until the testbench reports done.
    void command(uint32_t op, uint32_t addr = 0, uint64_t data = 0) {
        put(op_, op);
        put(addr_, addr);
        put(data_, data);
        stb_value_ ^= 1;
        put(stb_, stb_value_);
        design_.run(1);
        while (!get(done_, 1)) {
            design_.run(1000000);
        }
    }

    uint64_t read(uint32_t item) {
        command(OP_READ, item);
        return get(rd_data_, 64);
    }

    void vcd(bool on) { put(vcd_en_, on ? 1 : 0); }

private:
    static std::string design_lib(bool debug) {
#ifdef _WIN32
        const char* ext = ".dll";
#else
        const char* ext = ".so";
#endif
        return std::string("xsim.dir/") + (debug ? "bios_debug" : "bios_fast") + "/xsimk" + ext;
    }

    static std::string kernel_lib() {
#ifdef _WIN32
        return "librdi_simulator_kernel.dll";
#else
        return "librdi_simulator_kernel.so";
#endif
    }

    void put(int port, uint64_t v) {
        s_xsi_vlog_logicval buf[2];
        buf[0].aVal = static_cast<XSI_UINT32>(v);
        buf[0].bVal = 0;
        buf[1].aVal = static_cast<XSI_UINT32>(v >> 32);
        buf[1].bVal = 0;
        design_.put(port, buf);
    }

    uint64_t get(int port, int width) {
        s_xsi_vlog_logicval buf[2];
        std::memset(buf, 0, sizeof(buf));
        design_.get(port, buf);
        uint64_t v = buf[0].aVal | (uint64_t(buf[1].aVal) << 32);
        return width >= 64 ? v : v & ((uint64_t(1) << width) - 1);
    }

    xsi::Design design_;
    int stb_, op_, addr_, data_, vcd_en_, done_, rd_data_;
    uint32_t stb_value_ = 0;
};

// Code page 437 to Unicode
const uint16_t CP437[256] = {
    0x0020, 0x263A, 0x263B, 0x2665, 0x2666, 0x2663, 0x2660, 0x2022, 0x25D8, 0x25CB, 0x25D9, 0x2642, 0x2640, 0x266A, 0x266B, 0x263C,
    0x25BA, 0x25C4, 0x2195, 0x203C, 0x00B6, 0x00A7, 0x25AC, 0x21A8, 0x2191, 0x2193, 0x2192, 0x2190, 0x221F, 0x2194, 0x25B2, 0x25BC,
    0x0020, 0x0021, 0x0022, 0x0023, 0x0024, 0x0025, 0x0026, 0x0027, 0x0028, 0x0029, 0x002A, 0x002B, 0x002C, 0x002D, 0x002E, 0x002F,
    0x0030, 0x0031, 0x0032, 0x0033, 0x0034, 0x0035, 0x0036, 0x0037, 0x0038, 0x0039, 0x003A, 0x003B, 0x003C, 0x003D, 0x003E, 0x003F,
    0x0040, 0x0041, 0x0042, 0x0043, 0x0044, 0x0045, 0x0046, 0x0047, 0x0048, 0x0049, 0x004A, 0x004B, 0x004C, 0x004D, 0x004E, 0x004F,
    0x0050, 0x0051, 0x0052, 0x0053, 0x0054, 0x0055, 0x0056, 0x0057, 0x0058, 0x0059, 0x005A, 0x005B, 0x005C, 0x005D, 0x005E, 0x005F,
    0x0060, 0x0061, 0x0062, 0x0063, 0x0064, 0x0065, 0x0066, 0x0067, 0x0068, 0x0069, 0x006A, 0x006B, 0x006C, 0x006D, 0x006E, 0x006F,
    0x0070, 0x0071, 0x0072, 0x0073, 0x0074, 0x0075, 0x0076, 0x0077, 0x0078, 0x0079, 0x007A, 0x007B, 0x007C, 0x007D, 0x007E, 0x2302,
    0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7, 0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
    0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9, 0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
    0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA, 0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
    0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
    0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
    0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
    0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4, 0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
    0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248, 0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0
};

void utf8(std::string& out, uint16_t c) {
    if (c < 0x80) {
        out += static_cast<char>(c);
    }
    else if (c < 0x800) {
        out += static_cast<char>(0xC0 | (c >> 6));
        out += static_cast<char>(0x80 | (c & 0x3F));
    }
    else {
        out += static_cast<char>(0xE0 | (c >> 12));
        out += static_cast<char>(0x80 | ((c >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (c & 0x3F));
    }
}

// ANSI color numbers in CGA order (black, blue, green, cyan, red, magenta, brown, white)
const int ANSI[8] = {0, 4, 2, 6, 1, 5, 3, 7};

// CGA registers as returned by RD_CGA
struct CgaState {
    uint8_t mode = 0, color = 0;
    uint8_t r10 = 0, r11 = 0, r12 = 0, r13 = 0, r14 = 0, r15 = 0;

    static CgaState unpack(uint64_t v) {
        CgaState s;
        s.mode = v & 0xFF;
        s.color = (v >> 8) & 0xFF;
        s.r10 = (v >> 16) & 0xFF;
        s.r11 = (v >> 24) & 0xFF;
        s.r12 = (v >> 32) & 0xFF;
        s.r13 = (v >> 40) & 0xFF;
        s.r14 = (v >> 48) & 0xFF;
        s.r15 = (v >> 56) & 0xFF;
        return s;
    }

    int cols() const { return (mode & 0x01) ? 80 : 40; }
    bool graphics() const { return (mode & 0x02) != 0; }
    unsigned start() const { return (unsigned(r12) << 8 | r13) & 0x3FFF; } // In characters
    unsigned cursor() const { return (unsigned(r14) << 8 | r15) & 0x3FFF; }
    bool cursor_on() const { return (r10 & 0x60) != 0x20; }
};

// Text screen: reads the video RAM and draws the cells that changed
class Screen {
public:
    static const int ROWS = 25;

    void update(Bench& b, bool draw) {
        const CgaState s = CgaState::unpack(b.read(RD_CGA));
        const uint64_t writes = b.read(RD_VWRITES);
        const bool reg_change = std::memcmp(&s, &cga_, sizeof(s)) != 0;
        if (!first_ && writes == writes_ && !reg_change) {
            return;
        }
        writes_ = writes;
        cga_ = s;
        read_vram(b);
        if (draw) {
            redraw(first_ || reg_change);
        }
        first_ = false;
    }

    // Plain text of the screen, for the end of the run
    std::string text() const {
        std::string out;
        const int cols = cga_.cols();
        for (int r = 0; r < ROWS; r++) {
            std::string line;
            for (int c = 0; c < cols; c++) {
                utf8(line, CP437[cell(r, c) & 0xFF]);
            }
            while (!line.empty() && line.back() == ' ') {
                line.pop_back();
            }
            out += line + "\n";
        }
        return out;
    }

    const CgaState& cga() const { return cga_; }

private:
    void read_vram(Bench& b) {
        for (uint32_t i = 0; i < 2048; i++) {
            const uint64_t v = b.read(RD_VRAM + i);
            for (int k = 0; k < 8; k++) {
                vram_[i * 8 + k] = static_cast<uint8_t>(v >> (8 * k));
            }
        }
    }

    uint16_t cell(int r, int c) const {
        const unsigned a = ((cga_.start() + r * cga_.cols() + c) * 2) & 0x3FFF;
        return uint16_t(vram_[a]) | uint16_t(vram_[a + 1]) << 8;
    }

    void redraw(bool all) {
        std::string out;
        const int cols = cga_.cols();
        out += "\x1b[?25l";
        if (all) {
            out += "\x1b[0m\x1b[2J";
            shown_.assign(ROWS * 80, 0xFFFFFFFF);
        }
        int last_attr = -1;
        for (int r = 0; r < ROWS; r++) {
            int next_col = -1;
            for (int c = 0; c < cols; c++) {
                const uint16_t v = cga_.graphics() ? 0x0720 : cell(r, c);
                if (shown_[r * 80 + c] == v) {
                    continue;
                }
                shown_[r * 80 + c] = v;
                if (next_col != c) {
                    out += "\x1b[" + std::to_string(r + 1) + ";" + std::to_string(c + 1) + "H";
                }
                const int attr = v >> 8;
                if (attr != last_attr) {
                    out += sgr(attr);
                    last_attr = attr;
                }
                utf8(out, CP437[v & 0xFF]);
                next_col = c + 1;
            }
        }
        out += "\x1b[0m";
        if (cga_.graphics()) {
            out += "\x1b[1;1H[graphics mode, not shown]";
        }
        if (cga_.cursor_on() && !cga_.graphics()) {
            const unsigned pos = (cga_.cursor() - cga_.start()) & 0x3FFF;
            if (pos < unsigned(ROWS * cols)) {
                out += "\x1b[" + std::to_string(pos / cols + 1) + ";" + std::to_string(pos % cols + 1) + "H\x1b[?25h";
            }
        }
        std::fwrite(out.data(), 1, out.size(), stdout);
        std::fflush(stdout);
    }

    // Foreground: bits 3 to 0. Background: bits 6 to 4, bit 7 blinks (shown bright when
    // blinking is off in the mode register).
    std::string sgr(int attr) const {
        const int fg = attr & 7, bg = (attr >> 4) & 7;
        const bool fg_bright = (attr & 0x08) != 0;
        const bool bg_bright = (attr & 0x80) != 0 && !(cga_.mode & 0x20);
        return "\x1b[" + std::to_string((fg_bright ? 90 : 30) + ANSI[fg]) + ";"
             + std::to_string((bg_bright ? 100 : 40) + ANSI[bg]) + "m";
    }

    uint8_t vram_[16384] = {};
    std::vector<uint32_t> shown_ = std::vector<uint32_t>(ROWS * 80, 0xFFFFFFFF);
    CgaState cga_;
    uint64_t writes_ = 0;
    bool first_ = true;
};

// Host Keyboard

// Set 1 make codes of ASCII characters, 0 if none. Shifted characters set bit 8.
uint16_t ascii_scancode(int ch) {
    static const char* const rows[] = {
        "1234567890-=",  "qwertyuiop[]", "asdfghjkl;'`", "\\zxcvbnm,./",
        "!@#$%^&*()_+",  "QWERTYUIOP{}", "ASDFGHJKL:\"~", "|ZXCVBNM<>?"
    };
    static const uint8_t first[] = {0x02, 0x10, 0x1E, 0x2B};
    for (int i = 0; i < 8; i++) {
        const char* p = std::strchr(rows[i], ch);
        if (p && ch != 0) {
            return uint16_t(first[i % 4] + (p - rows[i])) | (i >= 4 ? 0x100 : 0);
        }
    }
    switch (ch) {
        case ' ': return 0x39;
        case '\r': case '\n': return 0x1C;
        case 8: case 127: return 0x0E;
        case 9: return 0x0F;
        case 27: return 0x01;
        default: return 0;
    }
}

// Make and break codes for one host key
void press(std::vector<uint8_t>& codes, uint8_t make, bool shift, bool ctrl) {
    if (ctrl) {
        codes.push_back(0x1D);
    }
    if (shift) {
        codes.push_back(0x2A);
    }
    codes.push_back(make);
    codes.push_back(make | 0x80);
    if (shift) {
        codes.push_back(0xAA);
    }
    if (ctrl) {
        codes.push_back(0x9D);
    }
}

void press_ascii(std::vector<uint8_t>& codes, int ch) {
    if (ch >= 1 && ch <= 26 && ch != 8 && ch != 9 && ch != 10 && ch != 13) { // Ctrl+letter
        press(codes, static_cast<uint8_t>(ascii_scancode('a' + ch - 1)), false, true);
        return;
    }
    const uint16_t s = ascii_scancode(ch);
    if (s != 0) {
        press(codes, static_cast<uint8_t>(s & 0xFF), (s & 0x100) != 0, false);
    }
}

#ifdef _WIN32
class HostKeys {
public:
    HostKeys() {
        HANDLE h = GetStdHandle(STD_OUTPUT_HANDLE);
        DWORD mode = 0;
        if (GetConsoleMode(h, &mode)) {
            SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        }
        SetConsoleOutputCP(CP_UTF8);
    }

    // Scancodes of the keys typed since the last call. Returns false on Ctrl+].
    bool poll(std::vector<uint8_t>& codes) {
        while (_kbhit()) {
            const int ch = _getch();
            if (ch == 0x1D) {
                return false;
            }
            if (ch == 0 || ch == 0xE0) {
                const int x = _getch();
                const uint8_t s = extended(x);
                if (s != 0) {
                    press(codes, s, false, false);
                }
            }
            else {
                press_ascii(codes, ch);
            }
        }
        return true;
    }

private:
    // _getch codes after 0 or E0h. F1 to F10 and the cursor block have the same
    // numbers as their XT scancodes.
    static uint8_t extended(int x) {
        if ((x >= 0x3B && x <= 0x44) || (x >= 0x47 && x <= 0x53)) {
            return static_cast<uint8_t>(x);
        }
        return 0;
    }
};
#else
class HostKeys {
public:
    HostKeys() {
        if (tcgetattr(0, &saved_) == 0) {
            termios raw = saved_;
            raw.c_lflag &= ~(ICANON | ECHO | ISIG);
            raw.c_iflag &= ~(IXON | ICRNL);
            raw.c_cc[VMIN] = 0;
            raw.c_cc[VTIME] = 0;
            tcsetattr(0, TCSANOW, &raw);
            active_ = true;
        }
    }

    ~HostKeys() {
        if (active_) {
            tcsetattr(0, TCSANOW, &saved_);
        }
    }

    bool poll(std::vector<uint8_t>& codes) {
        unsigned char buf[64];
        const ssize_t n = active_ ? ::read(0, buf, sizeof(buf)) : 0;
        for (ssize_t i = 0; i < n; i++) {
            const int ch = buf[i];
            if (ch == 0x1D) {
                return false;
            }
            if (ch == 27 && i + 2 < n && buf[i + 1] == '[') { // Cursor keys
                static const char seq[] = "ABCD";
                static const uint8_t code[] = {0x48, 0x50, 0x4D, 0x4B};
                const char* p = std::strchr(seq, buf[i + 2]);
                if (p && buf[i + 2]) {
                    press(codes, code[p - seq], false, false);
                    i += 2;
                    continue;
                }
            }
            press_ascii(codes, ch);
        }
        return true;
    }

private:
    termios saved_{};
    bool active_ = false;
};
#endif

bool parse(int argc, char** argv, Options& o) {
    for (int i = 1; i < argc; i++) {
        const std::string a = argv[i];
        auto next = [&]() -> std::string {
            if (i + 1 >= argc) {
                throw std::runtime_error("missing value after " + a);
            }
            return argv[++i];
        };
        if (a == "--bios") {
            o.bios = next();
        }
        else if (a == "--skip-ram-test") {
            o.skip_ram_test = true;
        }
        else if (a == "--ram") {
            o.ram_kb = static_cast<unsigned>(std::stoul(next()));
        }
        else if (a == "--switches") {
            o.switches = static_cast<unsigned>(std::stoul(next(), nullptr, 16)) & 0xFF;
        }
        else if (a == "--cycles") {
            o.cycles = std::stoull(next());
        }
        else if (a == "--batch") {
            o.batch = std::stoull(next());
        }
        else if (a == "--headless") {
            o.headless = true;
        }
        else if (a == "--io-log") {
            o.io_log = next();
        }
        else if (a == "--io-log-all") {
            o.io_log_all = true;
        }
        else if (a == "--wdb") {
            o.wdb = next();
        }
        else if (a == "--no-cga-waits") {
            o.cga_waits = false;
        }
        else if (a == "--frame") {
            o.frame = next();
        }
        else if (a == "--fda") {
            o.floppy[0] = next();
        }
        else if (a == "--fdb") {
            o.floppy[1] = next();
        }
        else if (a == "--xub") {
            o.xub = next();
        }
        else if (a == "--hd") {
            o.hd = next();
        }
        else if (a == "--hd-geometry") {
            if (std::sscanf(next().c_str(), "%u,%u,%u", &o.hd_c, &o.hd_h, &o.hd_s) != 3) {
                std::cerr << "--hd-geometry needs C,H,S\n";
                return false;
            }
        }
        else if (a == "--vcd") {
            o.vcd = true;
            o.vcd_from = std::stoull(next());
            o.vcd_len = std::stoull(next());
        }
        else {
            std::cerr << "unknown option " << a << "\n";
            return false;
        }
    }
    if (o.ram_kb % 16 != 0 || o.ram_kb == 0 || o.ram_kb > 736) {
        std::cerr << "--ram must be a multiple of 16 from 16 to 736\n";
        return false;
    }
    if (o.batch == 0) {
        o.batch = 20000;
    }
    return true;
}

std::vector<uint8_t> load_file(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    if (!f) {
        throw std::runtime_error("cannot open " + path);
    }
    return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}

// Writes the captured 640x240 CGA window as a 640x480 binary PPM, each line twice, as the
// board's HDMI output shows it. Frame buffer: 240 lines of 80 words of 8 dots (4-bit RGBI,
// leftmost dot in the low bits); RD_FB item i holds words 2i and 2i + 1 of a line-major order.
void write_frame(Bench& b, const std::string& path) {
    static const uint8_t RGB[16][3] = {
        {0x00, 0x00, 0x00}, {0x00, 0x00, 0xAA}, {0x00, 0xAA, 0x00}, {0x00, 0xAA, 0xAA},
        {0xAA, 0x00, 0x00}, {0xAA, 0x00, 0xAA}, {0xAA, 0x55, 0x00}, {0xAA, 0xAA, 0xAA},
        {0x55, 0x55, 0x55}, {0x55, 0x55, 0xFF}, {0x55, 0xFF, 0x55}, {0x55, 0xFF, 0xFF},
        {0xFF, 0x55, 0x55}, {0xFF, 0x55, 0xFF}, {0xFF, 0xFF, 0x55}, {0xFF, 0xFF, 0xFF}};
    std::ofstream f(path, std::ios::binary);
    if (!f) {
        throw std::runtime_error("cannot write " + path);
    }
    f << "P6\n640 480\n255\n";
    std::vector<uint8_t> line(640 * 3);
    for (uint32_t y = 0; y < 240; y++) {
        for (uint32_t k = 0; k < 40; k++) {
            const uint64_t v = b.read(RD_FB + y * 40 + k);
            for (int d = 0; d < 16; d++) {
                const unsigned c = (v >> (4 * d)) & 0xF;
                std::memcpy(&line[((k * 16) + d) * 3], RGB[c], 3);
            }
        }
        f.write(reinterpret_cast<const char*>(line.data()), line.size());
        f.write(reinterpret_cast<const char*>(line.data()), line.size());
    }
}

// Loads a raw floppy image into drive d; the geometry follows from the size
void load_floppy(Bench& b, unsigned d, const std::string& path) {
    struct Geometry {
        size_t size;
        unsigned cyls, heads, sectors;
    };
    static const Geometry G[] = {{163840, 40, 1, 8}, {184320, 40, 1, 9}, {327680, 40, 2, 8},
                                 {368640, 40, 2, 9}, {737280, 80, 2, 9}, {1228800, 80, 2, 15},
                                 {1474560, 80, 2, 18}};
    const std::vector<uint8_t> img = load_file(path);
    const Geometry* g = nullptr;
    for (const Geometry& x : G) {
        if (x.size == img.size()) {
            g = &x;
        }
    }
    if (g == nullptr) {
        throw std::runtime_error(path + ": not a 160K, 180K, 320K, 360K, 720K, 1.2M, or 1.44M image");
    }
    for (size_t i = 0; i < img.size(); i += 8) {
        uint64_t v = 0;
        for (size_t k = 0; k < 8 && i + k < img.size(); k++) {
            v |= uint64_t(img[i + k]) << (8 * k);
        }
        b.command(OP_DISK, static_cast<uint32_t>(i) | (d << 24), v);
    }
    b.command(OP_FLOPPY, d, 1u | (g->cyls << 8) | (g->heads << 16) | (g->sectors << 24));
}

// Loads the option ROM at C8000h (at most 12 KB)
void load_optrom(Bench& b, const std::string& path) {
    const std::vector<uint8_t> rom = load_file(path);
    if (rom.empty() || rom.size() > 12288) {
        throw std::runtime_error(path + ": the option ROM must be 1 to 12288 bytes");
    }
    for (size_t i = 0; i < rom.size(); i++) {
        b.command(OP_OPTROM, static_cast<uint32_t>(i), rom[i]);
    }
}

// Loads a raw hard disk image; geometry from the options, else 16 heads and 63 sectors
// per track (as scripts/disk/mkflash.py)
void load_hd(Bench& b, const Options& o) {
    const std::vector<uint8_t> img = load_file(o.hd);
    unsigned c = o.hd_c, h = o.hd_h, s = o.hd_s;
    if (img.size() > (1u << 24) || img.size() % 512 != 0) {
        throw std::runtime_error(o.hd + ": the hard disk image must be a multiple of 512 bytes, at most 16 MB");
    }
    if (c == 0) {
        h = 16;
        s = 63;
        c = static_cast<unsigned>(img.size() / (h * s * 512));
    }
    if (c == 0 || uint64_t(c) * h * s * 512 > img.size()) {
        throw std::runtime_error(o.hd + ": the geometry does not fit the image");
    }
    for (size_t i = 0; i < img.size(); i += 8) {
        uint64_t v = 0;
        for (size_t k = 0; k < 8; k++) {
            v |= uint64_t(img[i + k]) << (8 * k);
        }
        b.command(OP_HDISK, static_cast<uint32_t>(i), v);
    }
    b.command(OP_HDGEOM, 0, c | (h << 16) | (s << 24));
}

// Writes the I/O log entries collected in the last batch
void drain_log(Bench& b, std::ofstream& log) {
    const uint64_t v = b.read(RD_LOGLEN);
    const uint32_t len = static_cast<uint32_t>(v), lost = static_cast<uint32_t>(v >> 32);
    for (uint32_t i = 0; i < len; i++) {
        const uint64_t e = b.read(RD_LOGPOP);
        char line[96];
        std::snprintf(line, sizeof(line), "%12llu %s %04X %02X%s\n",
                      static_cast<unsigned long long>(e >> 26), (e >> 25) & 1 ? "OUT" : "IN ",
                      static_cast<unsigned>((e >> 8) & 0xFFFF), static_cast<unsigned>(e & 0xFF),
                      (e >> 24) & 1 ? "" : "  unmapped");
        log << line;
    }
    if (lost != 0) {
        log << "(" << lost << " entries lost so far)\n";
    }
}

std::string status_line(uint64_t cycles, double wall) {
    char buf[160];
    std::snprintf(buf, sizeof(buf), "cycles %llu  emulated %.3f s  wall %.0f s  %.0f cycles/s  Ctrl+] quits",
                  static_cast<unsigned long long>(cycles), cycles / CPU_HZ, wall, wall > 0 ? cycles / wall : 0.0);
    return buf;
}

} // namespace

int main(int argc, char** argv) {
    Options o;
    try {
        if (!parse(argc, argv, o)) {
            return 2;
        }
        const std::vector<uint8_t> rom = load_file(o.bios);
        if (rom.empty() || rom.size() > 8192) {
            std::cerr << o.bios << ": the image must be 1 to 8192 bytes\n";
            return 2;
        }

        Bench b(o.vcd || !o.wdb.empty(), o.wdb);
        for (size_t i = 0; i < rom.size(); i++) {
            b.command(OP_ROM, static_cast<uint32_t>(8192 - rom.size() + i), rom[i]);
        }
        const uint32_t log_mode = o.io_log.empty() ? 0 : (o.io_log_all ? 2 : 1);
        b.command(OP_CONFIG, 0, (o.ram_kb / 16) | (log_mode << 8) | (o.switches << 16) | ((o.cga_waits ? 0u : 1u) << 24));
        for (unsigned d = 0; d < 2; d++) {
            if (!o.floppy[d].empty()) {
                load_floppy(b, d, o.floppy[d]);
            }
        }
        if (!o.xub.empty()) {
            load_optrom(b, o.xub);
        }
        if (!o.hd.empty()) {
            load_hd(b, o);
        }
        b.command(OP_RESET);
        if (o.skip_ram_test) {
            b.command(OP_MEM, 0x472, 0x34);
            b.command(OP_MEM, 0x473, 0x12);
        }

        std::ofstream log;
        if (!o.io_log.empty()) {
            log.open(o.io_log);
            if (!log) {
                throw std::runtime_error("cannot write " + o.io_log);
            }
        }

        HostKeys keys;
        Screen screen;
        const bool draw = !o.headless;
        if (draw) {
            std::printf("\x1b[2J");
        }
        const auto t0 = std::chrono::steady_clock::now();
        uint64_t total = 0;
        bool quit = false;
        while (!quit && (o.cycles == 0 || total < o.cycles)) {
            uint64_t n = o.batch;
            if (o.cycles != 0 && o.cycles - total < n) {
                n = o.cycles - total;
            }
            if (o.vcd) {
                b.vcd(total + n > o.vcd_from && total < o.vcd_from + o.vcd_len);
            }
            b.command(OP_RUN, 0, n);
            total += n;
            if (log.is_open()) {
                drain_log(b, log);
            }
            screen.update(b, draw);
            const double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            if (draw) {
                std::printf("\x1b" "7\x1b[%d;1H\x1b[0m\x1b[2K%s\x1b" "8", Screen::ROWS + 2, status_line(total, wall).c_str());
                std::fflush(stdout);
            }
            else if ((total / o.batch) % 50 == 0) {
                std::fprintf(stderr, "%s\n", status_line(total, wall).c_str());
            }
            std::vector<uint8_t> codes;
            quit = !keys.poll(codes);
            for (uint8_t c : codes) {
                b.command(OP_KEY, 0, c);
            }
        }

        const double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
        if (draw) {
            std::printf("\x1b[0m\x1b[?25h\x1b[%d;1H\n", Screen::ROWS + 3);
        }
        std::printf("%s", screen.text().c_str());
        std::printf("%s\n", status_line(total, wall).c_str());
        const uint64_t cpu = b.read(RD_CPU);
        std::printf("last bus address %05llX\n", static_cast<unsigned long long>(cpu & 0xFFFFF));
        if (!o.frame.empty()) {
            write_frame(b, o.frame);
            std::printf("frame written to %s\n", o.frame.c_str());
        }
    }
    catch (const std::exception& e) {
        std::printf("\x1b[0m\x1b[?25h\n");
        std::cerr << "error: " << e.what() << "\n";
        return 1;
    }
    return 0;
}
