// Minimal loader for a simulation library built with xelab -dll. It uses the types of
// Vivado's xsi.h ($XILINX_VIVADO/data/xsim/include). The design library provides
// xsi_open, the simulator kernel library provides the other calls.
#pragma once

#include "xsi.h"

#include <cstring>
#include <stdexcept>
#include <string>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace xsi {

class Library {
public:
    explicit Library(const std::string& path) {
#ifdef _WIN32
        handle_ = reinterpret_cast<void*>(LoadLibraryA(path.c_str()));
        if (!handle_) {
            throw std::runtime_error("cannot load " + path + " (error " + std::to_string(GetLastError()) + ")");
        }
#else
        handle_ = dlopen(path.c_str(), RTLD_LAZY | RTLD_GLOBAL);
        if (!handle_) {
            throw std::runtime_error("cannot load " + path + ": " + dlerror());
        }
#endif
    }

    ~Library() {
        // Left loaded: the kernel does not support unloading while the process runs.
    }

    Library(const Library&) = delete;
    Library& operator=(const Library&) = delete;

    template <typename F>
    F symbol(const char* name) const {
#ifdef _WIN32
        void* p = reinterpret_cast<void*>(GetProcAddress(static_cast<HMODULE>(handle_), name));
#else
        void* p = dlsym(handle_, name);
#endif
        if (!p) {
            throw std::runtime_error(std::string("missing XSI symbol ") + name);
        }
        return reinterpret_cast<F>(p);
    }

private:
    void* handle_ = nullptr;
};

class Design {
public:
    // wdb: waveform database file, also written when nothing is traced. log: simulator log.
    // Give each process its own names: processes that share them crash the kernel.
    Design(const std::string& design_lib, const std::string& kernel_lib, const std::string& wdb, const std::string& log)
        : design_(design_lib), kernel_(kernel_lib), wdb_(wdb), log_(log) {
        open_ = design_.symbol<t_fp_xsi_open>("xsi_open");
        close_ = kernel_.symbol<t_fp_xsi_close>("xsi_close");
        run_ = kernel_.symbol<t_fp_xsi_run>("xsi_run");
        get_value_ = kernel_.symbol<t_fp_xsi_get_value>("xsi_get_value");
        put_value_ = kernel_.symbol<t_fp_xsi_put_value>("xsi_put_value");
        get_port_number_ = kernel_.symbol<t_fp_xsi_get_port_number>("xsi_get_port_number");
        get_status_ = kernel_.symbol<t_fp_xsi_get_status>("xsi_get_status");
        get_error_info_ = kernel_.symbol<t_fp_xsi_get_error_info>("xsi_get_error_info");
        trace_all_ = kernel_.symbol<t_fp_xsi_trace_all>("xsi_trace_all");

        s_xsi_setup_info info;
        std::memset(&info, 0, sizeof(info));
        info.wdbFileName = wdb_.empty() ? nullptr : &wdb_[0];
        info.logFileName = log_.empty() ? nullptr : &log_[0];
        handle_ = open_(&info);
        if (!handle_) {
            throw std::runtime_error("xsi_open failed for " + design_lib);
        }
    }

    ~Design() {
        if (handle_) {
            close_(handle_);
        }
    }

    Design(const Design&) = delete;
    Design& operator=(const Design&) = delete;

    int port(const char* name) {
        int p = get_port_number_(handle_, name);
        if (p < 0) {
            throw std::runtime_error(std::string("no top-level port ") + name);
        }
        return p;
    }

    void put(int port, const s_xsi_vlog_logicval* v) { put_value_(handle_, port, const_cast<s_xsi_vlog_logicval*>(v)); }
    void get(int port, s_xsi_vlog_logicval* v) { get_value_(handle_, port, v); }
    void run(XSI_INT64 t) { run_(handle_, t); }
    void trace_all() { trace_all_(handle_); }

    int status() { return get_status_(handle_); }
    const char* error_info() { return get_error_info_(handle_); }

private:
    Library design_;
    Library kernel_;
    std::string wdb_;
    std::string log_;
    xsiHandle handle_ = nullptr;
    t_fp_xsi_open open_;
    t_fp_xsi_close close_;
    t_fp_xsi_run run_;
    t_fp_xsi_get_value get_value_;
    t_fp_xsi_put_value put_value_;
    t_fp_xsi_get_port_number get_port_number_;
    t_fp_xsi_get_status get_status_;
    t_fp_xsi_get_error_info get_error_info_;
    t_fp_xsi_trace_all trace_all_;
};

} // namespace xsi
