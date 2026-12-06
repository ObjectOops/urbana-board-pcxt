// SingleStepTests 8088 runner for the RTL. It loads MOO tests one at a time into
// tb_cpu8088 through XSI, starts each test, and reports pass and fail counts per file.
// With several files and --jobs above 1 it runs one worker process per file.
// A file X.MOO.gz with a companion X.pins holds program tests: each runs a fixed
// number of cycles with an INTR and NMI schedule (format in the header of X.pins).
//
// Usage (from the build directory):
//   run_moo [options] (FILE.MOO.gz | OPCODE)...
//   run_moo [options] --suite DIR            all files of DIR
// Options:
//   --suite DIR   directory of the MOO files, OPCODE means DIR/OPCODE.MOO.gz
//   --limit N     first N tests per file (0 = all)
//   --test I      only the test with index I, printed in full
//   --jobs N      parallel worker processes (default: half the logical CPUs)
//   --vcd         dump cpu8088.vcd for --test (uses the debug snapshot)
//   --wdb FILE    write a Vivado waveform database for --test (debug snapshot)
//   -v            print the cycle table of passing tests too (with --test)
//   --log FILE    write the output to FILE (used by the worker processes)

#include "mooreader.h"
#include "xsi_loader.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#else
#include <dirent.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

namespace {

// Command port of tb_cpu8088.sv, keep in step
enum Op : uint32_t {
    OP_NOP, OP_CLEAR, OP_MEM, OP_REG, OP_QUEUE, OP_FETCHES, OP_NBYTES,
    OP_EXPCYC, OP_EXPREG, OP_EXPMEM, OP_RUN, OP_READ, OP_PROGRAM, OP_EVENT
};

enum Fail : uint32_t {
    F_NONE, F_TSTATE, F_ALE, F_STATUS, F_SEG, F_MEM, F_IO, F_ADDR, F_DATA,
    F_QS, F_QBYTE, F_COUNT, F_REG, F_RAM, F_TIMEOUT
};

const char* const FAIL_NAME[] = {
    "none", "T-state", "ALE", "bus status", "S4:S3", "memory strobes", "I/O strobes",
    "address", "data", "queue status", "queue byte", "cycle count", "register", "memory",
    "timeout"
};

const int MAX_CYC = 8192;
const int MAX_MEM = 4096;
const char* const REG_NAME[14] = {"ax", "bx", "cx", "dx", "cs", "ss", "ds", "es", "sp", "bp", "si", "di", "ip", "flags"};
const char* const TNAME[8] = {"Ti", "T1", "T2", "T3", "T4", "Tw", "?6", "?7"};
const char* const QNAME[4] = {"-", "F", "E", "S"};
const char* const ENAME[16] = {
    "RUN", "BUBBLE", "SUSP_WAIT", "CORR_WAIT", "IO_DLY2", "IO_DLY1", "IO_START", "IO_1ST",
    "IO_2ND", "HLT_START", "HLT_3", "HLT_2", "HLT_1", "HALTED", "?14", "?15"
};
const char* const BNAME[8] = {"INTA", "IOR", "IOW", "HALT", "CODE", "MEMR", "MEMW", "PASV"};

// One bus cycle in MOO encoding, packed as cyc_t in tb_cpu8088.sv
struct Cyc {
    uint32_t addr, ale, seg, mem, io, data, status, tstate, qop, qbyte;

    static Cyc unpack(uint64_t v) {
        Cyc c;
        c.addr = v & 0xFFFFF;
        c.ale = (v >> 20) & 1;
        c.seg = (v >> 21) & 7;
        c.mem = (v >> 24) & 7;
        c.io = (v >> 27) & 7;
        c.data = (v >> 30) & 0xFF;
        c.status = (v >> 38) & 7;
        c.tstate = (v >> 41) & 7;
        c.qop = (v >> 44) & 3;
        c.qbyte = (v >> 46) & 0xFF;
        return c;
    }

    static Cyc from_moo(const Moo::Reader::Cycle& m) {
        Cyc c;
        c.addr = m.address_latch & 0xFFFFF;
        c.ale = m.pin_bitfield0.ale;
        c.seg = m.segment_status & 7;
        c.mem = m.memory_status & 7;
        c.io = m.io_status & 7;
        c.data = m.data_bus & 0xFF;
        c.status = m.bus_status & 7;
        c.tstate = m.t_state & 7;
        c.qop = m.queue_op_status & 3;
        c.qbyte = m.queue_byte_read;
        return c;
    }

    uint64_t pack() const {
        return uint64_t(addr) | uint64_t(ale) << 20 | uint64_t(seg) << 21 | uint64_t(mem) << 24
             | uint64_t(io) << 27 | uint64_t(data) << 30 | uint64_t(status) << 38
             | uint64_t(tstate) << 41 | uint64_t(qop) << 44 | uint64_t(qbyte) << 46;
    }
};

// One line of a .pins file: INDEX CYCLES VECTOR(hex) FLAGS WAIT_IO WAIT_MEM [CYCLE:INTR:NMI ...]
struct Pins {
    uint32_t cycles = 0, vector = 0xFF, opts = 0, wait_io = 0, wait_mem = 0;
    std::vector<std::array<uint32_t, 3>> events; // Cycle, INTR, NMI

    // OP_PROGRAM data, packed as prog_t in tb_cpu8088.sv. Only option bit 0 reaches the testbench.
    uint64_t pack() const {
        return uint64_t(cycles & 0xFFFF) | uint64_t(vector & 0xFF) << 16 | uint64_t(opts & 1) << 24
             | uint64_t(wait_io & 0xFF) << 32 | uint64_t(wait_mem & 0xFF) << 40;
    }
};

// Pins of the tests of path, by test index. Empty when path has no .pins file.
std::map<uint32_t, Pins> read_pins(const std::string& path) {
    std::map<uint32_t, Pins> all;
    std::ifstream f(path.substr(0, path.rfind(".MOO")) + ".pins");
    std::string line;
    while (std::getline(f, line)) {
        if (line.empty() || line[0] == '#') {
            continue;
        }
        std::istringstream s(line);
        uint32_t idx = 0;
        Pins p;
        s >> idx >> p.cycles >> std::hex >> p.vector >> std::dec >> p.opts >> p.wait_io >> p.wait_mem;
        std::string ev;
        while (s >> ev) {
            unsigned c, i, n;
            if (std::sscanf(ev.c_str(), "%u:%u:%u", &c, &i, &n) == 3) {
                p.events.push_back({c, i, n});
            }
        }
        all[idx] = p;
    }
    return all;
}

struct Options {
    std::string self;
    std::string suite;
    std::vector<std::string> items;
    long limit = 0;
    long test = -1;
    int jobs = 0;
    bool vcd = false;
    std::string wdb;
    bool verbose = false;
    std::string log;
};

struct Result {
    bool pass = false;
    uint32_t field = F_NONE;
    uint32_t index = 0;
    uint32_t ncycles = 0;
};

// The testbench through its top-level ports
class Bench {
public:
    Bench(const Options& o, const std::string& wdb, const std::string& xsim_log)
        : design_(design_lib(o.vcd || !o.wdb.empty()), kernel_lib(), wdb, xsim_log) {
        if (!o.wdb.empty()) {
            design_.trace_all();
        }
        stb_ = design_.port("cmd_stb");
        op_ = design_.port("cmd_op");
        addr_ = design_.port("cmd_addr");
        data_ = design_.port("cmd_data");
        vcd_en_ = design_.port("vcd_en");
        done_ = design_.port("done");
        pass_ = design_.port("pass");
        fail_field_ = design_.port("fail_field");
        fail_index_ = design_.port("fail_index");
        ncycles_ = design_.port("ncycles");
        rd_data_ = design_.port("rd_data");
        put(vcd_en_, o.vcd ? 1 : 0);
        put(op_, OP_NOP);
        put(addr_, 0);
        put(data_, 0);
        put(stb_, 0);
        design_.run(10);
    }

    // Load one test, run it, and return the first failure. p is null for a SingleStepTests test.
    Result run(const Moo::Reader::Test& t, const Pins* p) {
        command(OP_CLEAR);
        for (const auto& r : t.init_state.ram) {
            command(OP_MEM, r.address & 0xFFFFF, r.value);
        }
        for (int r = 0; r < 14; r++) {
            command(OP_REG, r, t.GetInitialRegister(static_cast<Moo::REG16>(r)));
        }
        const size_t nq = t.init_state.has_queue ? t.init_state.queue.bytes.size() : 0;
        for (size_t i = 0; i < nq; i++) {
            command(OP_QUEUE, 0, t.init_state.queue.bytes[i]);
        }
        const size_t nb = t.bytes.size();
        command(OP_FETCHES, 0, p ? 0xFFFF : nb - std::min(nb, nq)); // A program fetches only from memory
        command(OP_NBYTES, 0, nb);
        if (p) {
            command(OP_PROGRAM, 0, p->pack());
            for (const auto& ev : p->events) {
                command(OP_EVENT, ev[0], (ev[2] ? 2 : 0) | (ev[1] ? 1 : 0));
            }
        }
        for (size_t k = 0; k < t.cycles.size(); k++) {
            command(OP_EXPCYC, static_cast<uint32_t>(k), Cyc::from_moo(t.cycles[k]).pack());
        }
        for (int r = 0; r < 14; r++) {
            command(OP_EXPREG, r, t.GetFinalRegister(static_cast<Moo::REG16>(r), false));
        }
        for (const auto& r : t.final_state.ram) {
            command(OP_EXPMEM, r.address & 0xFFFFF, r.value);
        }
        command(OP_RUN);
        for (long i = 0; !get(done_, 1); i++) {
            if (i > 100000) {
                throw std::runtime_error("the testbench never reported done");
            }
            design_.run(100000);
        }
        Result res;
        res.pass = get(pass_, 1) != 0;
        res.field = static_cast<uint32_t>(get(fail_field_, 8));
        res.index = static_cast<uint32_t>(get(fail_index_, 16));
        res.ncycles = static_cast<uint32_t>(get(ncycles_, 16));
        return res;
    }

    uint64_t read(uint32_t item) {
        command(OP_READ, item);
        return get(rd_data_, 64);
    }

private:
    static std::string design_lib(bool debug) {
#ifdef _WIN32
        const char* ext = ".dll";
#else
        const char* ext = ".so";
#endif
        return std::string("xsim.dir/") + (debug ? "cpu_debug" : "cpu_fast") + "/xsimk" + ext;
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

    // A change of cmd_stb executes the command in zero simulation time.
    void command(uint32_t op, uint32_t addr = 0, uint64_t data = 0) {
        put(op_, op);
        put(addr_, addr);
        put(data_, data);
        stb_value_ ^= 1;
        put(stb_, stb_value_);
        design_.run(1);
    }

    xsi::Design design_;
    int stb_, op_, addr_, data_, vcd_en_, done_, pass_, fail_field_, fail_index_, ncycles_, rd_data_;
    uint32_t stb_value_ = 0;
};

std::string hex(uint32_t v, int digits) {
    char buf[16];
    std::snprintf(buf, sizeof(buf), "%0*x", digits, v);
    return buf;
}

std::string base_name(const std::string& path) {
    const size_t p = path.find_last_of("/\\");
    return p == std::string::npos ? path : path.substr(p + 1);
}

// Cycle table with the RTL's internal state, plus a detail line per mismatch
void print_test(std::ostream& out, Bench& b, const Moo::Reader::Test& t, const Pins* p, const Result& r) {
    out << "test " << t.index << ": " << t.name << "  bytes:";
    for (uint8_t x : t.bytes) {
        out << ' ' << hex(x, 2);
    }
    out << "\n";
    if (p) {
        out << "program test: " << p->cycles << " cycles, vector " << hex(p->vector, 2) << ", options " << p->opts
            << ", wait states io " << p->wait_io << " mem " << p->wait_mem << ", events (cycle:intr:nmi)";
        for (const auto& ev : p->events) {
            out << ' ' << ev[0] << ':' << ev[1] << ':' << ev[2];
        }
        out << "\n";
    }
    if (!r.pass) {
        out << "first failure: " << FAIL_NAME[std::min<uint32_t>(r.field, F_TIMEOUT)];
        if (r.field == F_REG) {
            out << " " << REG_NAME[r.index % 14];
        }
        else {
            out << " at index " << r.index;
        }
        out << "\n";
    }
    out << "status/S43/QS use MOO numbering. '*' marks a mismatch. row = microinstruction run in this cycle;\n"
           "the other internal fields are the values at the END of the cycle (after the clock edge).\n"
           "cyc | expected: T  ALE status S43 QS | rtl: T  ALE status S43 QS | internal state\n";
    const size_t got = std::min<size_t>(r.ncycles, MAX_CYC);
    const size_t n = std::max(t.cycles.size(), got);
    char line[256];
    for (size_t i = 0; i < n; i++) {
        const bool has_e = i < t.cycles.size();
        const bool has_a = i < got;
        Cyc e{}, a{};
        std::string es(30, ' '), as(27, ' '), info;
        if (has_e) {
            e = Cyc::from_moo(t.cycles[i]);
            std::snprintf(line, sizeof(line), "%-2s %u   %u      %u   %s", TNAME[e.tstate], e.ale, e.status, e.seg, QNAME[e.qop]);
            es = line;
            es.resize(30, ' ');
        }
        if (has_a) {
            a = Cyc::unpack(b.read(static_cast<uint32_t>(i)));
            std::snprintf(line, sizeof(line), "%-2s %u   %u      %u   %s", TNAME[a.tstate], a.ale, a.status, a.seg, QNAME[a.qop]);
            as = line;
            as.resize(27, ' ');
            const uint64_t d = b.read(0x10000u | static_cast<uint32_t>(i));
            const uint32_t bus_type = d & 7, eu_req = (d >> 3) & 1, pf_en = (d >> 4) & 1, q_pfull = (d >> 5) & 1;
            const uint32_t qlen = (d >> 6) & 7, row = (d >> 9) & 0x1FF, row_run = (d >> 18) & 1;
            const uint32_t ld = (d >> 19) & 3, eu = (d >> 21) & 15;
            std::snprintf(line, sizeof(line), "%-9s ld=%u row=%s qlen=%u pfull=%u pf_en=%u eu_req=%u req=%s",
                          ENAME[eu], ld, row_run ? hex(row, 3).c_str() : "---", qlen, q_pfull, pf_en, eu_req, BNAME[bus_type]);
            info = line;
        }
        const bool same = has_e && has_a && e.tstate == a.tstate && e.status == a.status && e.qop == a.qop;
        std::snprintf(line, sizeof(line), "%3zu%c| %s| %s| ", i, same ? ' ' : '*', es.c_str(), as.c_str());
        out << line << info << "\n";
        if (has_e && has_a && (e.ale != a.ale || e.seg != a.seg || e.mem != a.mem || e.io != a.io
                               || (e.ale && a.ale && e.addr != a.addr)
                               || ((e.tstate == 3 || e.tstate == 5) && ((e.mem | e.io) & 6) && e.data != a.data)
                               || ((e.qop == 1 || e.qop == 3) && e.qbyte != a.qbyte))) {
            std::snprintf(line, sizeof(line),
                          "    expected addr=%05x data=%02x mem=%u io=%u qbyte=%02x | rtl addr=%05x data=%02x mem=%u io=%u qbyte=%02x\n",
                          e.addr, e.data, e.mem, e.io, e.qbyte, a.addr, a.data, a.mem, a.io, a.qbyte);
            out << line;
        }
    }
    out << "registers (expected / rtl):";
    for (int i = 0; i < 14; i++) {
        const uint32_t want = t.GetFinalRegister(static_cast<Moo::REG16>(i), false);
        const uint32_t have = static_cast<uint32_t>(b.read(0x20000u | i));
        out << (i % 7 == 0 ? "\n  " : "  ") << REG_NAME[i] << "=" << hex(want, 4) << "/" << hex(have, 4) << (want != have ? "*" : " ");
    }
    out << "\n";
    for (size_t i = 0; i < t.final_state.ram.size() && i < MAX_MEM; i++) {
        const auto& m = t.final_state.ram[i];
        const uint32_t have = static_cast<uint32_t>(b.read(0x30000u | static_cast<uint32_t>(i)));
        if (have != m.value) {
            out << "  mem[" << hex(m.address & 0xFFFFF, 5) << "]: expected " << hex(m.value, 2) << ", rtl " << hex(have, 2) << "\n";
        }
    }
}

// Run the tests of one file. Returns true when every test passed.
bool run_file(std::ostream& out, Bench& b, const Options& o, const std::string& path) {
    Moo::Reader reader;
    reader.AddFromFile(path);
    const std::map<uint32_t, Pins> pins = read_pins(path);
    long total = 0, passed = 0;
    bool shown = false;
    long first_fail = -1;
    std::string first_field;
    const auto t0 = std::chrono::steady_clock::now();
    for (const auto& t : reader) {
        if (o.test >= 0 && static_cast<long>(t.index) != o.test) {
            continue;
        }
        if (o.limit > 0 && total >= o.limit) {
            break;
        }
        total++;
        const auto pit = pins.find(t.index);
        const Pins* p = pit == pins.end() ? nullptr : &pit->second;
        Result r;
        if (t.cycles.size() >= static_cast<size_t>(MAX_CYC)) {
            r.field = F_COUNT;
            out << "test " << t.index << ": " << t.cycles.size() << " cycles exceed the testbench buffer\n";
        }
        else {
            r = b.run(t, p);
        }
        if (r.pass) {
            passed++;
        }
        else if (first_fail < 0) {
            first_fail = t.index;
            first_field = FAIL_NAME[std::min<uint32_t>(r.field, F_TIMEOUT)];
        }
        if ((!r.pass && !shown) || (o.test >= 0 && o.verbose)) {
            print_test(out, b, t, p, r);
            shown = true;
        }
    }
    const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    char line[256];
    std::snprintf(line, sizeof(line), "%-14s %6ld/%-6ld pass  %8.1f s  %6.2f ms/test", base_name(path).c_str(),
                  passed, total, secs, total ? 1000.0 * secs / total : 0.0);
    out << line;
    if (first_fail >= 0) {
        out << "  FAIL first: test " << first_fail << " (" << first_field << ")";
    }
    out << "\n";
    out.flush();
    return passed == total;
}

std::vector<std::string> list_suite(const std::string& dir) {
    std::vector<std::string> names;
#ifdef _WIN32
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA((dir + "\\*.MOO.gz").c_str(), &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            names.push_back(fd.cFileName);
        } while (FindNextFileA(h, &fd));
        FindClose(h);
    }
#else
    if (DIR* d = opendir(dir.c_str())) {
        while (dirent* e = readdir(d)) {
            const std::string n = e->d_name;
            if (n.size() > 7 && n.compare(n.size() - 7, 7, ".MOO.gz") == 0) {
                names.push_back(n);
            }
        }
        closedir(d);
    }
#endif
    std::sort(names.begin(), names.end());
    for (auto& n : names) {
        n = dir + "/" + n;
    }
    return names;
}

std::vector<std::string> resolve_files(const Options& o) {
    if (o.items.empty()) {
        return list_suite(o.suite);
    }
    std::vector<std::string> files;
    for (const auto& it : o.items) {
        const bool is_path = it.find_first_of("/\\") != std::string::npos || it.find(".MOO") != std::string::npos;
        files.push_back(is_path || o.suite.empty() ? it : o.suite + "/" + it + ".MOO.gz");
    }
    return files;
}

int default_jobs() {
#ifdef _WIN32
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    const int n = static_cast<int>(si.dwNumberOfProcessors);
#else
    const int n = static_cast<int>(sysconf(_SC_NPROCESSORS_ONLN));
#endif
    return std::max(1, n / 2);
}

std::string last_line(const std::string& path) {
    std::ifstream f(path);
    std::string line, last;
    while (std::getline(f, line)) {
        if (!line.empty()) {
            last = line;
        }
    }
    return last;
}

// Worker processes, one per file, each writing logs/<file>.log
int dispatch(const Options& o, const std::vector<std::string>& files) {
#ifdef _WIN32
    CreateDirectoryA("logs", nullptr);
#else
    mkdir("logs", 0755);
#endif
    std::cout << files.size() << " files, " << o.jobs << " parallel jobs, logs in logs/\n";
    std::vector<std::string> logs(files.size());
    int failed = 0;
    long tests = 0, passed = 0;
    auto finish = [&](size_t i, int code) {
        const std::string s = last_line(logs[i]);
        std::cout << (s.empty() ? base_name(files[i]) + ": no result" : s) << "\n";
        std::cout.flush();
        long p = 0, n = 0;
        const size_t pos = s.find('/');
        if (pos != std::string::npos) {
            const size_t start = s.find_last_of(' ', pos);
            p = std::atol(s.c_str() + (start == std::string::npos ? 0 : start + 1));
            n = std::atol(s.c_str() + pos + 1);
        }
        passed += p;
        tests += n;
        if (code != 0) {
            failed++;
        }
    };
    auto args_for = [&](size_t i) {
        std::vector<std::string> a = {o.self, files[i], "--log", logs[i]};
        if (o.limit > 0) {
            a.push_back("--limit");
            a.push_back(std::to_string(o.limit));
        }
        return a;
    };
    for (size_t i = 0; i < files.size(); i++) {
        logs[i] = "logs/" + base_name(files[i]) + ".log";
    }
    size_t next = 0;
#ifdef _WIN32
    std::vector<HANDLE> running;
    std::vector<size_t> index;
    while (next < files.size() || !running.empty()) {
        while (next < files.size() && static_cast<int>(running.size()) < o.jobs) {
            std::string cmd;
            for (const auto& s : args_for(next)) {
                cmd += "\"" + s + "\" ";
            }
            STARTUPINFOA si;
            PROCESS_INFORMATION pi;
            std::memset(&si, 0, sizeof(si));
            si.cb = sizeof(si);
            std::vector<char> buf(cmd.begin(), cmd.end());
            buf.push_back('\0');
            if (!CreateProcessA(nullptr, buf.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
                std::cerr << "cannot start worker for " << files[next] << "\n";
                failed++;
                next++;
                continue;
            }
            CloseHandle(pi.hThread);
            running.push_back(pi.hProcess);
            index.push_back(next);
            next++;
        }
        if (running.empty()) {
            break;
        }
        const DWORD w = WaitForMultipleObjects(static_cast<DWORD>(running.size()), running.data(), FALSE, INFINITE);
        const size_t k = w - WAIT_OBJECT_0;
        DWORD code = 1;
        GetExitCodeProcess(running[k], &code);
        CloseHandle(running[k]);
        finish(index[k], static_cast<int>(code));
        running.erase(running.begin() + k);
        index.erase(index.begin() + k);
    }
#else
    std::map<pid_t, size_t> running;
    while (next < files.size() || !running.empty()) {
        while (next < files.size() && static_cast<int>(running.size()) < o.jobs) {
            const std::vector<std::string> a = args_for(next);
            const pid_t pid = fork();
            if (pid == 0) {
                std::vector<char*> argv;
                for (const auto& s : a) {
                    argv.push_back(const_cast<char*>(s.c_str()));
                }
                argv.push_back(nullptr);
                execv(o.self.c_str(), argv.data());
                _exit(127);
            }
            running[pid] = next;
            next++;
        }
        int status = 0;
        const pid_t pid = waitpid(-1, &status, 0);
        if (pid < 0) {
            break;
        }
        const auto it = running.find(pid);
        if (it != running.end()) {
            finish(it->second, WIFEXITED(status) ? WEXITSTATUS(status) : 1);
            running.erase(it);
        }
    }
#endif
    std::cout << "TOTAL " << passed << "/" << tests << " pass, " << failed << " of " << files.size() << " files failed\n";
    return failed ? 1 : 0;
}

void usage() {
    std::cerr << "usage: run_moo [--suite DIR] [--limit N] [--test I] [--jobs N] [--vcd] [--wdb FILE] [-v] (FILE | OPCODE)...\n";
}

} // namespace

int main(int argc, char** argv) {
    Options o;
    o.self = argv[0];
    for (int i = 1; i < argc; i++) {
        const std::string a = argv[i];
        auto value = [&]() -> std::string {
            if (i + 1 >= argc) {
                usage();
                std::exit(2);
            }
            return argv[++i];
        };
        if (a == "--suite") {
            o.suite = value();
        }
        else if (a == "--limit") {
            o.limit = std::atol(value().c_str());
        }
        else if (a == "--test") {
            o.test = std::atol(value().c_str());
        }
        else if (a == "--jobs") {
            o.jobs = std::atoi(value().c_str());
        }
        else if (a == "--vcd") {
            o.vcd = true;
        }
        else if (a == "--wdb") {
            o.wdb = value();
        }
        else if (a == "--log") {
            o.log = value();
        }
        else if (a == "-v") {
            o.verbose = true;
        }
        else if (!a.empty() && a[0] == '-') {
            usage();
            return 2;
        }
        else {
            o.items.push_back(a);
        }
    }
    try {
        const std::vector<std::string> files = resolve_files(o);
        if (files.empty()) {
            usage();
            return 2;
        }
        if ((o.vcd || !o.wdb.empty()) && (o.test < 0 || files.size() != 1)) {
            std::cerr << "--vcd and --wdb need --test and one file\n";
            return 2;
        }
        if (o.jobs <= 0) {
            o.jobs = default_jobs();
        }
        if (files.size() > 1 && o.jobs > 1 && o.log.empty() && o.test < 0) {
            return dispatch(o, files);
        }

        std::ofstream log_file;
        if (!o.log.empty()) {
            log_file.open(o.log);
        }
        std::ostream& out = o.log.empty() ? std::cout : log_file;

        // Per-process simulator files: workers run in the same folder.
        const std::string base = o.log.empty() ? std::string("xsim_run") : o.log;
        const std::string wdb = o.wdb.empty() ? base + ".wdb" : o.wdb;
        bool ok = true;
        {
            Bench bench(o, wdb, base + ".xsim.log");
            for (const auto& f : files) {
                ok = run_file(out, bench, o, f) && ok;
            }
        }
        if (o.wdb.empty()) {
            std::remove(wdb.c_str()); // nothing was traced
        }
        if (o.vcd) {
            out << "waveform: cpu8088.vcd\n";
        }
        return ok ? 0 : 1;
    }
    catch (const std::exception& e) {
        std::cerr << "error: " << e.what() << "\n";
        return 3;
    }
}
