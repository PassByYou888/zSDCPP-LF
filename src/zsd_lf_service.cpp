// ============================================================================
//  zsd_lf_service - LingoFuse "Passthrough" front end of stable-diffusion.cpp.
//
//  The service links the stable-diffusion.cpp C ABI (stable-diffusion.dll,
//  upstream commit 9496c7b) and exposes one image-generation backend over a
//  LingoFuse endpoint (default ipc:zsd, App "ZSD"):
//
//      txt2img      {"model":"sd-turbo","prompt":"...","width":512,...}
//      img2img      {"model":"...","prompt":"...","init_image":"in.png","strength":0.75}
//      generate     unified entry: img2img when init_image is present, else txt2img
//      list_models  {}
//      info         {}
//      status       {}   (busy / progress of the running job, GUI friendly)
//      shutdown     {}
//
//  Passthrough: every canonical request field maps to one stable-diffusion.cpp
//  generation option, and the optional "options" object is passed through
//  verbatim to sd_opt_set_* (bool/int/float/string/number arrays). Canonical
//  fields win over "options" when both name the same sd.cpp key.
//
//  Three build variants (CMake ZSDCPP_BACKEND=cpu|vulkan|cuda, gpu = cuda alias)
//  produce the same service with the same LingoFuse API:
//      cpu    - CPU-only runtime folder (no GPU backend DLLs)
//      vulkan - Vulkan runtime folder (ggml-vulkan.dll + vulkan-1.dll), auto-selects
//               Vulkan and falls back to CPU when no Vulkan device is visible
//      cuda   - CUDA runtime folder (ggml-cuda.dll + CUDA runtime DLLs), auto-selects
//               CUDA and falls back to CPU when no CUDA device is visible
//
//  Wire convention (same as ct2_lf_service): request and response are UTF-8
//  JSON bytes followed by a single NUL through LF_ReadStringBytes /
//  LF_WriteStringBytes.
//
//  Envelope:
//      success  {"ok":true,"v":1,"api":"txt2img","data":{...},"meta":{...}}
//      failure  {"ok":false,"v":1,"api":"txt2img",
//                "error":{"code":"...","message":"..."},"meta":{...}}
// ============================================================================

#include "stable-diffusion.h"
#include "LingoFuse.h"
#include "json.hpp"

#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#if defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

#ifdef _WIN32
#include <windows.h>
#include <direct.h>
#endif

namespace {

using json = nlohmann::json;
namespace fs = std::filesystem;

constexpr const char* kServiceName = "ZSD";
constexpr const char* kServiceDesc = "ZSD-LF stable-diffusion.cpp passthrough service";
constexpr const char* kDefaultEndpoint = "ipc:zsd";
constexpr const char* kServiceVersion = "0.3.0";
constexpr int kProtocolVersion = 1;
constexpr const char* kSdRevisionId = "9496c7b";
std::string sd_version_text();  // defined next to the API callbacks

#ifndef ZSDCPP_BACKEND_NAME
#define ZSDCPP_BACKEND_NAME "cpu"
#endif
#ifdef ZSDCPP_BACKEND_CUDA
constexpr bool kCudaBuild = true;
constexpr bool kVulkanBuild = false;
#elif defined(ZSDCPP_BACKEND_VULKAN)
constexpr bool kCudaBuild = false;
constexpr bool kVulkanBuild = true;
#else
constexpr bool kCudaBuild = false;
constexpr bool kVulkanBuild = false;
#endif
constexpr bool kCpuOnlyBuild = !kCudaBuild && !kVulkanBuild;
constexpr const char* kBackendVariant = ZSDCPP_BACKEND_NAME;

constexpr const char* kDefaultModel = "sd-turbo";
constexpr int kDefaultWidth = 512;
constexpr int kDefaultHeight = 512;
constexpr int kDefaultSteps = 20;
constexpr double kDefaultCfg = 7.0;
constexpr int64_t kDefaultSeed = 42;
constexpr int kMaxBatch = 8;

std::atomic<bool> g_running{true};
std::atomic<int64_t> g_request_count{0};
std::atomic<int64_t> g_error_count{0};
std::atomic<bool> g_busy{false};
std::atomic<int> g_progress_stage{0};      // 0 idle, 1 loading, 2 sampling
std::atomic<int64_t> g_progress_step{0};
std::atomic<int64_t> g_progress_total{0};
std::atomic<int64_t> g_job_t0{0};

std::string g_endpoint = kDefaultEndpoint;
std::string g_app_name = kServiceName;
fs::path g_models_root;
fs::path g_output_dir;
std::string g_backend_requested = "auto";
std::string g_backend = "cpu";             // selected runtime backend: "cpu" | "cuda" | "vulkan"
std::string g_backend_note;
std::string g_device_label = "cpu";        // "cpu" | "cuda:<index>" | "vulkan:<index>"
int g_gpu_index = 0;
int g_cuda_device_count = 0;
bool g_cuda_available = false;
int g_vulkan_device_count = 0;
bool g_vulkan_available = false;
int g_threads = 0;                         // 0 -> hardware_concurrency (min 4)
int64_t g_start_ms = 0;
std::string g_last_error;
bool g_auto_fetch = false;
std::string g_auto_fetch_note = "disabled (default; use --auto-download)";
std::string g_model_source = "modelscope";
std::string g_active_model;
std::string g_last_job;                    // last finished job summary
std::mutex g_state_mu;

int64_t now_ms() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

std::string iso_time_local() {
    const std::time_t t = std::time(nullptr);
    std::tm tm{};
#ifdef _WIN32
    localtime_s(&tm, &t);
#else
    localtime_r(&t, &tm);
#endif
    char buf[32];
    std::strftime(buf, sizeof(buf), "%Y%m%d_%H%M%S", &tm);
    return buf;
}

// ---------------------------------------------------------------- errors
struct ApiError : std::runtime_error {
    std::string code;
    ApiError(std::string code_, const std::string& message)
        : std::runtime_error(message), code(std::move(code_)) {}
};

std::string lower_ascii(std::string s) {
    for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

std::string sd_last_error() {
    const char* e = sd_get_last_error();
    return (e && *e) ? std::string(e) : std::string("no diagnostic");
}

// ---------------------------------------------------------------- payload io
std::string read_call(void* hnd) {
    const int64_t size = LF_GetSize(static_cast<TDataHnd>(hnd));
    if (size <= 0) return std::string();
    std::string text(static_cast<size_t>(size) + 1, '\0');
    const int64_t got =
        LF_ReadStringBytes(static_cast<TDataHnd>(hnd), text.data(), static_cast<int64_t>(text.size()));
    if (got <= 0) {
        const int64_t n = size > static_cast<int64_t>(text.size()) ? static_cast<int64_t>(text.size()) : size;
        LF_SetPos(static_cast<TDataHnd>(hnd), 0);
        const int64_t raw = LF_ReadBuffer(static_cast<TDataHnd>(hnd), text.data(), n);
        if (raw <= 0) return std::string();
        text.resize(static_cast<size_t>(raw));
    } else {
        text.resize(static_cast<size_t>(got));
    }
    while (!text.empty() && (text.back() == '\0' || text.back() == '\n' || text.back() == '\r'))
        text.pop_back();
    return text;
}

void write_call(void* hnd, const std::string& text) {
    LF_SetPos(static_cast<TDataHnd>(hnd), 0);
    LF_WriteStringBytes(static_cast<TDataHnd>(hnd), text.data(), static_cast<int64_t>(text.size()));
}

// ---------------------------------------------------------------- envelopes
json meta_for(const std::string& api, double elapsed_ms) {
    json m;
    m["elapsed_ms"] = elapsed_ms;
    m["ts"] = static_cast<int64_t>(std::chrono::system_clock::to_time_t(std::chrono::system_clock::now()));
    m["api"] = api;
    return m;
}

std::string ok_envelope(const std::string& api, const json& data, double elapsed_ms) {
    json out;
    out["ok"] = true;
    out["v"] = kProtocolVersion;
    out["api"] = api;
    out["data"] = data.is_null() ? json::object() : data;
    out["meta"] = meta_for(api, elapsed_ms);
    return out.dump();
}

std::string error_envelope(const std::string& api, const std::string& code, const std::string& message,
                           double elapsed_ms) {
    json out;
    out["ok"] = false;
    out["v"] = kProtocolVersion;
    out["api"] = api;
    out["error"] = {{"code", code}, {"message", message}};
    out["meta"] = meta_for(api, elapsed_ms);
    return out.dump();
}

// ---------------------------------------------------------------- request
struct request {
    json params = json::object();
    bool bad = false;
    std::string bad_message;
};

request parse_request(const std::string& text) {
    request r;
    if (text.empty()) return r;
    json body;
    try {
        body = json::parse(text);
    } catch (const std::exception& e) {
        r.bad = true;
        r.bad_message = std::string("request body is not JSON: ") + e.what();
        return r;
    }
    if (!body.is_object()) {
        r.bad = true;
        r.bad_message = "request body must be a JSON object";
        return r;
    }
    if (body.contains("data") && body["data"].is_object()) {
        r.params = body["data"];
    } else {
        for (auto it = body.begin(); it != body.end(); ++it) {
            if (it.key() != "v" && it.key() != "seq") r.params[it.key()] = it.value();
        }
    }
    return r;
}

// ---------------------------------------------------------------- backend
std::string list_devices_text() {
    const size_t need = sd_list_devices(nullptr, 0);
    if (need == 0) return std::string();
    std::string buf(need + 1, '\0');
    sd_list_devices(buf.data(), buf.size());
    while (!buf.empty() && buf.back() == '\0') buf.pop_back();
    return buf;
}

void probe_devices() {
    g_cuda_device_count = 0;
    g_cuda_available = false;
    g_vulkan_device_count = 0;
    g_vulkan_available = false;
    const std::string text = list_devices_text();
    std::istringstream in(text);
    std::string line;
    while (std::getline(in, line)) {
        std::string l = lower_ascii(line);
        while (!l.empty() && (l.back() == '\r' || l.back() == ' ' || l.back() == '\t')) l.pop_back();
        if (l.rfind("cuda", 0) == 0) ++g_cuda_device_count;
        else if (l.rfind("vulkan", 0) == 0) ++g_vulkan_device_count;
    }
    g_cuda_available = kCudaBuild && g_cuda_device_count > 0;
    g_vulkan_available = kVulkanBuild && g_vulkan_device_count > 0;
}

std::string selected_device_token() {
    if (g_backend == "cuda") return "cuda" + std::to_string(g_gpu_index);
    if (g_backend == "vulkan") return "vulkan" + std::to_string(g_gpu_index);
    return "cpu";
}

const char* variant_description() {
    if (kCudaBuild) return "CUDA build, CPU fallback";
    if (kVulkanBuild) return "Vulkan build, CPU fallback";
    return "CPU-only build";
}

bool select_cuda_backend(const std::string& requested, bool explicit_request, std::string& err) {
    if (!kCudaBuild) {
        err = "CUDA backend requested but this is the " + std::string(kBackendVariant) +
              " build (no ggml-cuda.dll/CUDA runtime in this folder). Use the CUDA setup, --backend auto, or --backend cpu.";
        return false;
    }
    if (g_cuda_device_count <= 0) {
        err = "CUDA backend requested but no CUDA device is visible in this runtime folder. "
              "Make sure ggml-cuda.dll and the CUDA runtime DLLs sit next to the exe, or use --backend cpu.";
        return false;
    }
    if (requested.size() > 4 && std::isdigit(static_cast<unsigned char>(requested[4]))) {
        try { g_gpu_index = std::stoi(requested.substr(4)); } catch (...) {}
    }
    if (g_gpu_index < 0 || g_gpu_index >= g_cuda_device_count) {
        err = "gpu index " + std::to_string(g_gpu_index) + " is out of range (" +
              std::to_string(g_cuda_device_count) + " CUDA device(s) visible)";
        return false;
    }
    g_backend = "cuda";
    g_device_label = "cuda:" + std::to_string(g_gpu_index);
    g_backend_note = explicit_request ? ("forced by --backend " + requested)
                                      : ("CUDA probe: " + std::to_string(g_cuda_device_count) + " device(s) visible");
    return true;
}

bool select_vulkan_backend(const std::string& requested, bool explicit_request, std::string& err) {
    if (!kVulkanBuild) {
        err = "Vulkan backend requested but this is the " + std::string(kBackendVariant) +
              " build (no ggml-vulkan.dll/vulkan-1.dll in this folder). Use the Vulkan setup, --backend auto, or --backend cpu.";
        return false;
    }
    if (g_vulkan_device_count <= 0) {
        err = "Vulkan backend requested but no Vulkan device is visible in this runtime folder. "
              "Make sure ggml-vulkan.dll and vulkan-1.dll sit next to the exe and a Vulkan-capable GPU driver is installed, or use --backend cpu.";
        return false;
    }
    if (requested.size() > 6 && std::isdigit(static_cast<unsigned char>(requested[6]))) {
        try { g_gpu_index = std::stoi(requested.substr(6)); } catch (...) {}
    }
    if (g_gpu_index < 0 || g_gpu_index >= g_vulkan_device_count) {
        err = "gpu index " + std::to_string(g_gpu_index) + " is out of range (" +
              std::to_string(g_vulkan_device_count) + " Vulkan device(s) visible)";
        return false;
    }
    g_backend = "vulkan";
    g_device_label = "vulkan:" + std::to_string(g_gpu_index);
    g_backend_note = explicit_request ? ("forced by --backend " + requested)
                                      : ("Vulkan probe: " + std::to_string(g_vulkan_device_count) + " device(s) visible");
    return true;
}

bool select_backend(const std::string& requested, std::string& err) {
    const std::string req = lower_ascii(requested);
    probe_devices();
    if (req == "auto") {
        if (kCudaBuild) {
            if (g_cuda_available) {
                if (g_gpu_index < 0 || g_gpu_index >= g_cuda_device_count) g_gpu_index = 0;
                return select_cuda_backend("cuda" + std::to_string(g_gpu_index), false, err);
            }
            g_backend = "cpu";
            g_device_label = "cpu";
            g_backend_note = "CUDA probe: 0 CUDA devices visible in this cuda runtime folder; falling back to CPU";
            return true;
        }
        if (kVulkanBuild) {
            if (g_vulkan_available) {
                if (g_gpu_index < 0 || g_gpu_index >= g_vulkan_device_count) g_gpu_index = 0;
                return select_vulkan_backend("vulkan" + std::to_string(g_gpu_index), false, err);
            }
            g_backend = "cpu";
            g_device_label = "cpu";
            g_backend_note = "Vulkan probe: 0 Vulkan devices visible in this vulkan runtime folder; falling back to CPU";
            return true;
        }
        g_backend = "cpu";
        g_device_label = "cpu";
        g_backend_note = "CPU-only build (CPU, Vulkan and CUDA are distributed as separate setups)";
        return true;
    }
    if (req == "cpu") {
        g_backend = "cpu";
        g_device_label = "cpu";
        g_backend_note = "forced by --backend cpu";
        return true;
    }
    if (req == "gpu") {
        if (kCudaBuild) return select_cuda_backend("cuda", true, err);
        if (kVulkanBuild) return select_vulkan_backend("vulkan", true, err);
        err = "GPU backend requested but this is the CPU-only build (CPU, Vulkan and CUDA are distributed as separate setups). "
              "Use the Vulkan or CUDA setup, --backend auto, or --backend cpu.";
        return false;
    }
    if (req == "cuda" || req.rfind("cuda", 0) == 0) {
        if (req.size() > 4 && !std::isdigit(static_cast<unsigned char>(req[4]))) {
            err = "unknown backend: " + requested + " (expected auto, cpu, gpu, cudaN or vulkanN)";
            return false;
        }
        return select_cuda_backend(req, true, err);
    }
    if (req == "vulkan" || req.rfind("vulkan", 0) == 0) {
        if (req.size() > 6 && !std::isdigit(static_cast<unsigned char>(req[6]))) {
            err = "unknown backend: " + requested + " (expected auto, cpu, gpu, cudaN or vulkanN)";
            return false;
        }
        return select_vulkan_backend(req, true, err);
    }
    err = "unknown backend: " + requested + " (expected auto, cpu, gpu, cudaN or vulkanN)";
    return false;
}

// ---------------------------------------------------------------- sd logging
std::mutex g_log_mu;
void sd_log_cb(enum sd_log_level_t level, const char* text, void*) {
    if (!text) return;
    const char* tag = "I";
    switch (level) {
        case SD_LOG_ERROR: tag = "E"; break;
        case SD_LOG_WARN: tag = "W"; break;
        case SD_LOG_INFO: tag = "I"; break;
        default: tag = "D"; break;
    }
    std::lock_guard<std::mutex> lock(g_log_mu);
    std::cerr << "[sd." << tag << "] " << text;
    const size_t n = std::strlen(text);
    if (n == 0 || text[n - 1] != '\n') std::cerr << std::endl;
}

void sd_progress_cb(const sd_generation_progress_t* p, void*) {
    if (!p) return;
    if (p->stage && std::string(p->stage) == "sampling") {
        g_progress_stage.store(2);
        g_progress_step.store(p->completed);
        g_progress_total.store(p->total);
    } else if (p->stage && std::string(p->stage) == "loading") {
        g_progress_stage.store(1);
        g_progress_step.store(p->completed);
        g_progress_total.store(p->total);
    }
    // A failed/unsupported callback registration must never disturb generation.
}

// ---------------------------------------------------------------- models
struct ModelEntry {
    std::string id;
    std::string name;
    std::string family;
    std::string description;
    std::vector<std::string> aliases;
    std::vector<std::string> tags;
    fs::path dir;                 // package directory ("" for bare files)
    fs::path model_path;          // single checkpoint (model_path) if non-empty
    fs::path diffusion_model_path;// standalone diffusion model
    fs::path vae_path;
    fs::path clip_l_path;
    fs::path clip_g_path;
    fs::path t5xxl_path;
    fs::path llm_path;
    fs::path llm_vision_path;
    fs::path clip_vision_path;
    fs::path taesd_path;
    std::string model_args;
    std::string params_backend;
    std::string kind;              // image / video / upscaler / lora / component / taesd
    std::vector<fs::path> required_files;  // catalog "files" list (own weights + shared deps)
    json ctx_options = json::object();     // extra passthrough context options
    json defaults = json::object();        // width/height/steps/cfg_scale/sampler/scheduler/clip_skip/flow_shift
    bool is_default = false;
    int64_t approx_bytes = 0;

    bool has_any_model() const { return !model_path.empty() || !diffusion_model_path.empty(); }
};

std::vector<std::shared_ptr<ModelEntry>> g_models;
std::map<std::string, std::shared_ptr<ModelEntry>> g_by_name;   // id + aliases

fs::path resolve_rel(const fs::path& base, const std::string& p, const fs::path* fallback = nullptr) {
    if (p.empty()) return fs::path();
    fs::path x(p);
    // Accept Windows drive paths or rooted paths as-is even on non-Windows hosts.
    const bool absolute = x.is_absolute() || (p.size() >= 2 && std::isalpha(static_cast<unsigned char>(p[0])) && p[1] == ':');
    if (absolute) return x;
    std::error_code ec;
    if (!base.empty() && fs::exists(base / x, ec)) return base / x;
    if (fallback && !fallback->empty()) return *fallback / x;
    return base / x;
}

int64_t file_size_or_zero(const fs::path& p) {
    std::error_code ec;
    if (p.empty() || !fs::is_regular_file(p, ec)) return 0;
    return static_cast<int64_t>(fs::file_size(p, ec));
}

bool entry_installed(const ModelEntry& e) {
    if (!e.required_files.empty()) {
        for (const auto& p : e.required_files)
            if (!fs::is_regular_file(p)) return false;
        return true;
    }
    if (!e.has_any_model()) return false;
    const fs::path main = e.model_path.empty() ? e.diffusion_model_path : e.model_path;
    if (!fs::is_regular_file(main)) return false;
    for (const fs::path* p : {&e.vae_path, &e.clip_l_path, &e.clip_g_path, &e.t5xxl_path,
                              &e.llm_path, &e.llm_vision_path, &e.clip_vision_path, &e.taesd_path})
        if (!p->empty() && !fs::is_regular_file(*p)) return false;
    return true;
}

int64_t entry_present_bytes(const ModelEntry& e) {
    int64_t n = 0;
    if (!e.required_files.empty()) {
        for (const auto& p : e.required_files) n += file_size_or_zero(p);
        return n;
    }
    n += file_size_or_zero(e.model_path) + file_size_or_zero(e.diffusion_model_path) +
         file_size_or_zero(e.vae_path) + file_size_or_zero(e.clip_l_path) +
         file_size_or_zero(e.clip_g_path) + file_size_or_zero(e.t5xxl_path) +
         file_size_or_zero(e.llm_path) + file_size_or_zero(e.llm_vision_path) +
         file_size_or_zero(e.clip_vision_path) + file_size_or_zero(e.taesd_path);
    return n;
}

std::string str_field(const json& j, const char* key) {
    if (j.contains(key) && j[key].is_string()) return j[key].get<std::string>();
    return std::string();
}

std::shared_ptr<ModelEntry> parse_package(const fs::path& dir, const fs::path& json_path) {
    std::ifstream in(json_path, std::ios::binary);
    if (!in) throw std::runtime_error("cannot open " + json_path.string());
    json j;
    in >> j;
    if (!j.is_object()) throw std::runtime_error("package descriptor must be a JSON object");

    auto e = std::make_shared<ModelEntry>();
    e->dir = dir;
    e->id = str_field(j, "id");
    if (e->id.empty()) e->id = dir.filename().string();
    e->name = str_field(j, "name");
    if (e->name.empty()) e->name = e->id;
    e->family = str_field(j, "family");
    e->description = str_field(j, "description");
    e->model_args = str_field(j, "model_args");
    e->params_backend = str_field(j, "params_backend");
    e->kind = str_field(j, "kind");
    if (j.contains("files") && j["files"].is_array()) {
        for (const auto& f : j["files"]) {
            if (f.is_string() && !f.get<std::string>().empty())
                e->required_files.push_back(resolve_rel(dir, f.get<std::string>(), &g_models_root));
        }
    }
    if (j.contains("aliases") && j["aliases"].is_array())
        for (const auto& a : j["aliases"]) if (a.is_string()) e->aliases.push_back(a.get<std::string>());
    if (j.contains("tags") && j["tags"].is_array())
        for (const auto& a : j["tags"]) if (a.is_string()) e->tags.push_back(a.get<std::string>());
    if (j.contains("default") && j["default"].is_boolean()) e->is_default = j["default"].get<bool>();
    if (j.contains("defaults") && j["defaults"].is_object()) e->defaults = j["defaults"];
    if (j.contains("ctx_options") && j["ctx_options"].is_object()) e->ctx_options = j["ctx_options"];

    auto rel = [&](const char* key) { return resolve_rel(dir, str_field(j, key), &g_models_root); };
    e->model_path = rel("model");
    if (e->model_path.empty()) e->model_path = rel("checkpoint");
    e->diffusion_model_path = rel("diffusion_model");
    e->vae_path = rel("vae");
    e->clip_l_path = rel("clip_l");
    e->clip_g_path = rel("clip_g");
    e->t5xxl_path = rel("t5xxl");
    e->llm_path = rel("llm");
    e->llm_vision_path = rel("llm_vision");
    e->clip_vision_path = rel("clip_vision");
    e->taesd_path = rel("taesd");
    e->approx_bytes = file_size_or_zero(e->model_path) + file_size_or_zero(e->diffusion_model_path) +
                      file_size_or_zero(e->vae_path) + file_size_or_zero(e->clip_l_path) +
                      file_size_or_zero(e->clip_g_path) + file_size_or_zero(e->t5xxl_path) +
                      file_size_or_zero(e->llm_path) + file_size_or_zero(e->llm_vision_path) +
                      file_size_or_zero(e->clip_vision_path) + file_size_or_zero(e->taesd_path);
    // Catalog descriptors are listed even when their weights have not been
    // downloaded yet (installed=false); generation checks existence at call time.
    if (!e->has_any_model() && e->required_files.empty())
        throw std::runtime_error("descriptor has neither model/diffusion_model nor files");
    return e;
}

void add_entry(const std::shared_ptr<ModelEntry>& e) {
    g_models.push_back(e);
    g_by_name[e->id] = e;
    for (const auto& a : e->aliases) g_by_name[a] = e;
}

void scan_models() {
    std::error_code ec;
    if (!fs::exists(g_models_root, ec)) {
        fs::create_directories(g_models_root, ec);
        if (ec) throw std::runtime_error("models root does not exist and cannot be created: " + g_models_root.string());
    }
    if (!fs::is_directory(g_models_root, ec))
        throw std::runtime_error("models root is not a directory: " + g_models_root.string());

    // Package descriptors are looked up in <root>/_zsd_packages/<id>/zsd_model.json
    // (shared-model layout, relative component paths resolve against <root>) and in
    // <root>/<id>/zsd_model.json (self-contained package layout).
    std::vector<fs::path> dirs;
    const fs::path package_base = g_models_root / "_zsd_packages";
    if (fs::is_directory(package_base, ec)) {
        for (const auto& de : fs::directory_iterator(package_base, ec)) {
            if (!de.is_directory()) continue;
            if (fs::is_regular_file(de.path() / "zsd_model.json", ec)) dirs.push_back(de.path());
        }
    }
    for (const auto& de : fs::directory_iterator(g_models_root, ec)) {
        if (!de.is_directory()) continue;
        const fs::path descriptor = de.path() / "zsd_model.json";
        if (fs::is_regular_file(descriptor, ec)) dirs.push_back(de.path());
    }
    std::sort(dirs.begin(), dirs.end());

    for (const auto& dir : dirs) {
        try {
            const int64_t t0 = now_ms();
            auto e = parse_package(dir, dir / "zsd_model.json");
            if (g_by_name.count(e->id)) continue;
            add_entry(e);
            std::cout << "[zsd.service] model " << e->id << " family="
                      << (e->family.empty() ? "unknown" : e->family) << " dir=" << dir.string()
                      << " in " << (now_ms() - t0) << " ms" << std::endl;
        } catch (const std::exception& ex) {
            std::cerr << "[zsd.service] skip package " << dir.filename().string() << ": " << ex.what()
                      << std::endl;
        }
    }

    // Full catalog descriptors (model_packages/*.json) shipped next to the app /
    // service executable or pointed to by ZSDCPP_PACKAGE_DIR. They are listed even
    // when the weights are not downloaded yet so the UI can offer one-click download.
    std::vector<fs::path> catalog_dirs;
    const char* env_catalog = std::getenv("ZSDCPP_PACKAGE_DIR");
    if (env_catalog && env_catalog[0]) catalog_dirs.push_back(fs::path(env_catalog));
    std::vector<fs::path> roots;
    roots.push_back(fs::current_path(ec));
#ifdef _WIN32
    {
        wchar_t buf[4096];
        DWORD n = GetModuleFileNameW(nullptr, buf, 4096);
        if (n > 0 && n < 4096) roots.push_back(fs::path(buf).parent_path());
    }
#endif
    for (const auto& r : roots) {
        if (r.empty()) continue;
        catalog_dirs.push_back(r / "model_packages");
        catalog_dirs.push_back(r.parent_path() / "model_packages");
        catalog_dirs.push_back(r.parent_path().parent_path() / "model_packages");
    }
    std::set<fs::path> seen_catalog;
    for (const auto& cdir : catalog_dirs) {
        std::error_code cec;
        fs::path canon = fs::weakly_canonical(cdir, cec);
        if (canon.empty()) canon = cdir;
        if (!seen_catalog.insert(canon).second) continue;
        if (!fs::is_directory(cdir, cec)) continue;
        std::vector<fs::path> jsons;
        for (const auto& de : fs::directory_iterator(cdir, cec)) {
            if (!de.is_regular_file()) continue;
            std::string ext = de.path().extension().string();
            for (char& c : ext) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            if (ext == ".json") jsons.push_back(de.path());
        }
        std::sort(jsons.begin(), jsons.end());
        for (const auto& jf : jsons) {
            try {
                auto e = parse_package(jf.parent_path(), jf);
                if (g_by_name.count(e->id)) continue;
                add_entry(e);
                std::cout << "[zsd.service] catalog " << e->id << " kind="
                          << (e->kind.empty() ? "image" : e->kind)
                          << " files=" << e->required_files.size()
                          << " installed=" << (entry_installed(*e) ? "yes" : "no") << std::endl;
            } catch (const std::exception& ex) {
                std::cerr << "[zsd.service] skip catalog " << jf.filename().string() << ": "
                          << ex.what() << std::endl;
            }
        }
    }

    // Also accept bare model files dropped directly into the models root.
    static const std::set<std::string> kModelExt = {".safetensors", ".gguf", ".ckpt", ".pt", ".pth"};
    std::vector<fs::path> files;
    for (const auto& de : fs::directory_iterator(g_models_root, ec)) {
        if (!de.is_regular_file()) continue;
        std::string ext = de.path().extension().string();
        for (char& c : ext) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        if (kModelExt.count(ext)) files.push_back(de.path());
    }
    std::sort(files.begin(), files.end());
    for (const auto& f : files) {
        auto e = std::make_shared<ModelEntry>();
        e->id = f.stem().string();
        e->name = e->id;
        e->model_path = f;
        e->approx_bytes = file_size_or_zero(f);
        if (g_by_name.count(e->id)) continue;
        add_entry(e);
        std::cout << "[zsd.service] model " << e->id << " (bare file " << f.filename().string() << ")"
                  << std::endl;
    }

    if (g_models.empty())
        throw std::runtime_error("no usable model package under " + g_models_root.string() +
                                 " (expected <root>\\<package>\\zsd_model.json)");
}

std::shared_ptr<ModelEntry> resolve_model(const std::string& requested) {
    std::string name = requested;
    if (name.empty() || lower_ascii(name) == "auto") {
        for (const auto& e : g_models)
            if (e->is_default) return e;
        auto it = g_by_name.find(kDefaultModel);
        if (it != g_by_name.end()) return it->second;
        return g_models.front();
    }
    auto it = g_by_name.find(name);
    if (it == g_by_name.end()) {
        // case-insensitive fallback
        const std::string low = lower_ascii(name);
        for (const auto& e : g_models) {
            if (lower_ascii(e->id) == low) return e;
            for (const auto& a : e->aliases)
                if (lower_ascii(a) == low) return e;
        }
        throw ApiError("model_not_found", "unknown model: " + requested + " (see list_models)");
    }
    return it->second;
}

int model_default_int(const ModelEntry& e, const char* key, int def) {
    if (e.defaults.contains(key) && e.defaults[key].is_number_integer()) return e.defaults[key].get<int>();
    return def;
}
double model_default_num(const ModelEntry& e, const char* key, double def) {
    if (e.defaults.contains(key) && e.defaults[key].is_number()) return e.defaults[key].get<double>();
    return def;
}
std::string model_default_str(const ModelEntry& e, const char* key) {
    if (e.defaults.contains(key) && e.defaults[key].is_string()) return e.defaults[key].get<std::string>();
    return std::string();
}

// ---------------------------------------------------------------- active ctx
struct ActiveContext {
    std::string id;
    sd_ctx_t* ctx = nullptr;
    int width = 0;
    int height = 0;
};
ActiveContext g_active;
std::mutex g_job_mu;   // one generation job at a time (covers g_active)

void free_active_context() {
    if (g_active.ctx) {
        sd_ctx_free(g_active.ctx);
        g_active.ctx = nullptr;
    }
    g_active.id.clear();
}

std::string opt_status_text(sd_status_t st) {
    switch (st) {
        case SD_STATUS_OK: return "ok";
        case SD_STATUS_INVALID_ARGUMENT: return "invalid_argument";
        case SD_STATUS_UNKNOWN_KEY: return "unknown_key";
        case SD_STATUS_TYPE_MISMATCH: return "type_mismatch";
        case SD_STATUS_OUT_OF_RANGE: return "out_of_range";
        case SD_STATUS_UNSUPPORTED: return "unsupported";
        case SD_STATUS_OUT_OF_MEMORY: return "out_of_memory";
        case SD_STATUS_LOAD_FAILED: return "load_failed";
        case SD_STATUS_GENERATION_FAILED: return "generation_failed";
        case SD_STATUS_BUSY: return "busy";
        case SD_STATUS_CANCELLED: return "cancelled";
    }
    return "status_" + std::to_string(static_cast<int>(st));
}

void apply_ctx_options(sd_ctx_opt_t* opt, const json& opts) {
    for (auto it = opts.begin(); it != opts.end(); ++it) {
        const std::string& key = it.key();
        const json& v = it.value();
        sd_status_t st = SD_STATUS_OK;
        if (v.is_boolean()) st = sd_opt_set_bool(opt, key.c_str(), v.get<bool>());
        else if (v.is_number_integer()) st = sd_opt_set_int(opt, key.c_str(), v.get<int64_t>());
        else if (v.is_number_float()) st = sd_opt_set_float(opt, key.c_str(), v.get<double>());
        else if (v.is_string()) st = sd_opt_set_string(opt, key.c_str(), v.get<std::string>().c_str());
        else {
            std::cerr << "[zsd.service] ctx_options." << key << " ignored: unsupported JSON type\n";
            continue;
        }
        if (st != SD_STATUS_OK)
            std::cerr << "[zsd.service] ctx_options." << key << " rejected: " << opt_status_text(st) << " ("
                      << sd_last_error() << ")\n";
    }
}

sd_ctx_t* ensure_context(const std::shared_ptr<ModelEntry>& e) {
    if (g_active.ctx && g_active.id == e->id) return g_active.ctx;
    free_active_context();

    sd_ctx_opt_t* opt = sd_ctx_opt_create();
    if (!opt) throw ApiError("model_load_failed", "sd_ctx_opt_create failed (out of memory)");
    auto fail = [&](const std::string& what) -> ApiError {
        const std::string err = sd_last_error();
        sd_opt_free(opt);
        throw ApiError("model_load_failed", what + ": " + err);
    };
    auto set_s = [&](const char* key, const fs::path& p) {
        if (p.empty()) return;
        const sd_status_t st = sd_opt_set_string(opt, key, p.string().c_str());
        if (st != SD_STATUS_OK) throw fail(std::string("set ") + key + "=" + p.string());
    };
    auto set_sv = [&](const char* key, const std::string& v) {
        if (v.empty()) return;
        const sd_status_t st = sd_opt_set_string(opt, key, v.c_str());
        if (st != SD_STATUS_OK) throw fail(std::string("set ") + key + "=" + v);
    };

    set_s("model_path", e->model_path);
    set_s("diffusion_model_path", e->diffusion_model_path);
    set_s("vae_path", e->vae_path);
    set_s("clip_l_path", e->clip_l_path);
    set_s("clip_g_path", e->clip_g_path);
    set_s("t5xxl_path", e->t5xxl_path);
    set_s("llm_path", e->llm_path);
    set_s("llm_vision_path", e->llm_vision_path);
    set_s("clip_vision_path", e->clip_vision_path);
    set_s("taesd_path", e->taesd_path);
    set_sv("model_args", e->model_args);
    set_sv("params_backend", e->params_backend);
    set_sv("backend", selected_device_token());
    {
        const sd_status_t st = sd_opt_set_int(opt, "n_threads", g_threads);
        if (st != SD_STATUS_OK) throw fail("set n_threads");
    }
    apply_ctx_options(opt, e->ctx_options);

    sd_ctx_t* ctx = nullptr;
    const int64_t t0 = now_ms();
    const sd_status_t st = sd_ctx_create(opt, &ctx);
    sd_opt_free(opt);
    if (st != SD_STATUS_OK || !ctx)
        throw ApiError("model_load_failed", "sd_ctx_create(" + e->id + ") failed: " + opt_status_text(st) +
                                                ": " + sd_last_error());
    if (!sd_ctx_supports_image_generation(ctx)) {
        sd_ctx_free(ctx);
        throw ApiError("model_load_failed", "model " + e->id + " does not support image generation");
    }
    // Progress events (no previews, no console progress bars inside the service).
    sd_progress_options_t popt{};
    popt.console_progress = false;
    popt.preview.mode = nullptr;
    popt.preview.interval = 0;
    sd_ctx_set_progress_callback(ctx, &sd_progress_cb, nullptr, &popt);

    g_active.id = e->id;
    g_active.ctx = ctx;
    std::cout << "[zsd.service] created context for " << e->id << " on " << g_device_label << " in "
              << (now_ms() - t0) << " ms" << std::endl;
    return ctx;
}

// ---------------------------------------------------------------- params
int get_int(const json& p, const char* key, int def) {
    if (!p.contains(key) || p[key].is_null()) return def;
    if (!p[key].is_number_integer())
        throw ApiError("invalid_request", std::string(key) + " must be an integer");
    return p[key].get<int>();
}
int64_t get_i64(const json& p, const char* key, int64_t def) {
    if (!p.contains(key) || p[key].is_null()) return def;
    if (!p[key].is_number_integer())
        throw ApiError("invalid_request", std::string(key) + " must be an integer");
    return p[key].get<int64_t>();
}
double get_num(const json& p, const char* key, double def) {
    if (!p.contains(key) || p[key].is_null()) return def;
    if (!p[key].is_number())
        throw ApiError("invalid_request", std::string(key) + " must be a number");
    return p[key].get<double>();
}
bool get_bool(const json& p, const char* key, bool def) {
    if (!p.contains(key) || p[key].is_null()) return def;
    if (!p[key].is_boolean())
        throw ApiError("invalid_request", std::string(key) + " must be a boolean");
    return p[key].get<bool>();
}
std::string get_str(const json& p, const char* key, const std::string& def = std::string()) {
    if (!p.contains(key) || p[key].is_null()) return def;
    if (!p[key].is_string())
        throw ApiError("invalid_request", std::string(key) + " must be a string");
    return p[key].get<std::string>();
}

void set_opt_bool(sd_opt_t* opt, const char* key, bool v) {
    const sd_status_t st = sd_opt_set_bool(opt, key, v);
    if (st != SD_STATUS_OK)
        throw ApiError("invalid_request", std::string(key) + " rejected: " + opt_status_text(st) + ": " +
                                               sd_last_error());
}
void set_opt_int(sd_opt_t* opt, const char* key, int64_t v) {
    const sd_status_t st = sd_opt_set_int(opt, key, v);
    if (st != SD_STATUS_OK)
        throw ApiError("invalid_request", std::string(key) + " rejected: " + opt_status_text(st) + ": " +
                                               sd_last_error());
}
void set_opt_float(sd_opt_t* opt, const char* key, double v) {
    const sd_status_t st = sd_opt_set_float(opt, key, v);
    if (st != SD_STATUS_OK)
        throw ApiError("invalid_request", std::string(key) + " rejected: " + opt_status_text(st) + ": " +
                                               sd_last_error());
}
void set_opt_str(sd_opt_t* opt, const char* key, const std::string& v) {
    const sd_status_t st = sd_opt_set_string(opt, key, v.c_str());
    if (st != SD_STATUS_OK)
        throw ApiError("invalid_request", std::string(key) + " rejected: " + opt_status_text(st) + ": " +
                                               sd_last_error());
}

// Raw generation-option passthrough ("options": {...}).
void apply_gen_options_raw(sd_img_gen_opt_t* opt, const json& opts) {
    for (auto it = opts.begin(); it != opts.end(); ++it) {
        const std::string& key = it.key();
        const json& v = it.value();
        if (v.is_boolean()) {
            set_opt_bool(opt, key.c_str(), v.get<bool>());
        } else if (v.is_number_integer()) {
            set_opt_int(opt, key.c_str(), v.get<int64_t>());
        } else if (v.is_number_float()) {
            set_opt_float(opt, key.c_str(), v.get<double>());
        } else if (v.is_string()) {
            set_opt_str(opt, key.c_str(), v.get<std::string>());
        } else if (v.is_array() && !v.empty() && v[0].is_number()) {
            bool all_int = true;
            for (const auto& x : v) if (!x.is_number_integer()) { all_int = false; break; }
            if (all_int) {
                std::vector<int32_t> ints;
                for (const auto& x : v) ints.push_back(static_cast<int32_t>(x.get<int64_t>()));
                const sd_status_t st = sd_opt_set_ints(opt, key.c_str(), ints.data(), ints.size());
                if (st != SD_STATUS_OK)
                    throw ApiError("invalid_request", key + " rejected: " + opt_status_text(st) + ": " +
                                                           sd_last_error());
            } else {
                std::vector<float> flt;
                for (const auto& x : v) flt.push_back(static_cast<float>(x.get<double>()));
                const sd_status_t st = sd_opt_set_floats(opt, key.c_str(), flt.data(), flt.size());
                if (st != SD_STATUS_OK)
                    throw ApiError("invalid_request", key + " rejected: " + opt_status_text(st) + ": " +
                                                           sd_last_error());
            }
        } else {
            throw ApiError("invalid_request",
                           "options." + key + " has an unsupported JSON type (use bool/int/float/string/number array)");
        }
    }
}

// ---------------------------------------------------------------- image io
std::string extension_lower(const fs::path& p) {
    std::string ext = p.extension().string();
    for (char& c : ext) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return ext;
}

bool save_image_file(const fs::path& path, int w, int h, int c, const unsigned char* data, std::string& err) {
    const std::string ext = extension_lower(path);
    int ok = 0;
    if (ext == ".jpg" || ext == ".jpeg") ok = stbi_write_jpg(path.string().c_str(), w, h, c, data, 92);
    else if (ext == ".bmp") ok = stbi_write_bmp(path.string().c_str(), w, h, c, data);
    else ok = stbi_write_png(path.string().c_str(), w, h, c, data, w * c);
    if (!ok) err = "failed to write image file: " + path.string();
    return ok != 0;
}

// Per-request output directory: empty -> service default (--output-dir);
// relative paths are resolved against the service default, absolute paths
// (or "D:\..." / "D:/...") are used as given.
fs::path request_output_dir(const std::string& requested) {
    if (requested.empty()) return g_output_dir;
    fs::path d(requested);
    const bool absolute = d.is_absolute() ||
                          (requested.size() >= 2 && std::isalpha(static_cast<unsigned char>(requested[0])) && requested[1] == ':');
    return absolute ? d : (g_output_dir / d);
}

fs::path make_output_path(const fs::path& dir, const std::string& filename, const std::string& default_base, int index) {
    (void)index;
    fs::path out;
    if (!filename.empty()) {
        fs::path f(filename);
        const bool absolute = f.is_absolute() ||
                              (filename.size() >= 2 && std::isalpha(static_cast<unsigned char>(filename[0])) && filename[1] == ':');
        out = absolute ? f : (dir / f);
    } else {
        out = dir / default_base;
    }
    std::error_code ec;
    if (!out.parent_path().empty()) fs::create_directories(out.parent_path(), ec);
    return out;
}

fs::path batch_path(const fs::path& base, int index, int count) {
    if (count <= 1) return base;
    const fs::path parent = base.parent_path();
    const std::string stem = base.stem().string();
    const std::string ext = base.extension().string();
    return parent / (stem + "_" + std::to_string(index) + ext);
}

// ---------------------------------------------------------------- job
struct gen_setup {
    std::shared_ptr<ModelEntry> entry;
    std::string mode;            // "txt2img" | "img2img"
    std::string prompt;
    std::string negative_prompt;
    int width = kDefaultWidth;
    int height = kDefaultHeight;
    int steps = kDefaultSteps;
    double cfg_scale = kDefaultCfg;
    int64_t seed = kDefaultSeed;
    std::string sampler;
    std::string scheduler;
    int clip_skip = 0;           // 0 = unset (model default)
    int batch_count = 1;
    double strength = 0.75;
    double flow_shift = -1;      // <0 = unset
    bool vae_tiling = false;
    std::string init_image;
    std::string mask_image;
    std::string output_dir;
    std::string filename;
    json raw_options = json::object();
};

gen_setup build_setup(const json& p, bool default_img2img) {
    gen_setup s;
    s.entry = resolve_model(get_str(p, "model"));
    if (s.entry->kind == "component" || s.entry->kind == "taesd" || s.entry->kind == "lora" ||
        s.entry->kind == "video" || s.entry->kind == "upscaler") {
        throw ApiError("model_not_generatable",
                       "model " + s.entry->id + " is a catalog entry (kind=" + s.entry->kind +
                           "), not a text-to-image model; choose an image generation package");
    }
    if (!s.entry->has_any_model())
        throw ApiError("model_not_generatable", "model " + s.entry->id + " has no runnable model file");
    if (!entry_installed(*s.entry))
        throw ApiError("model_not_downloaded",
                       "model files are not downloaded: " + s.entry->id +
                           " — open zSDStudio Model Center or run scripts/download_models.py --models " +
                           s.entry->id + " --source modelscope");
    s.prompt = get_str(p, "prompt");
    if (s.prompt.empty() && !p.contains("options"))
        throw ApiError("invalid_request", "missing string field: prompt (or pass prompt via options)");
    s.negative_prompt = get_str(p, "negative_prompt", model_default_str(*s.entry, "negative_prompt"));
    s.width = get_int(p, "width", model_default_int(*s.entry, "width", kDefaultWidth));
    s.height = get_int(p, "height", model_default_int(*s.entry, "height", kDefaultHeight));
    s.steps = get_int(p, "steps", model_default_int(*s.entry, "steps", kDefaultSteps));
    s.cfg_scale = get_num(p, "cfg_scale", model_default_num(*s.entry, "cfg_scale", kDefaultCfg));
    s.seed = get_i64(p, "seed", kDefaultSeed);
    s.sampler = get_str(p, "sampler", model_default_str(*s.entry, "sampler"));
    s.scheduler = get_str(p, "scheduler", model_default_str(*s.entry, "scheduler"));
    s.clip_skip = get_int(p, "clip_skip", model_default_int(*s.entry, "clip_skip", 0));
    s.batch_count = get_int(p, "batch_count", model_default_int(*s.entry, "batch_count", 1));
    s.strength = get_num(p, "strength", model_default_num(*s.entry, "strength", 0.75));
    s.flow_shift = get_num(p, "flow_shift", -1);
    s.vae_tiling = get_bool(p, "vae_tiling", false);
    s.init_image = get_str(p, "init_image");
    s.mask_image = get_str(p, "mask_image");
    s.output_dir = get_str(p, "output_dir");
    s.filename = get_str(p, "filename");
    if (p.contains("options") && !p["options"].is_null()) {
        if (!p["options"].is_object()) throw ApiError("invalid_request", "options must be a JSON object");
        s.raw_options = p["options"];
    }

    if (s.width < 64 || s.width > 4096) throw ApiError("invalid_request", "width must be in 64..4096");
    if (s.height < 64 || s.height > 4096) throw ApiError("invalid_request", "height must be in 64..4096");
    if (s.steps < 1 || s.steps > 200) throw ApiError("invalid_request", "steps must be in 1..200");
    if (s.cfg_scale < 0.0 || s.cfg_scale > 50.0)
        throw ApiError("invalid_request", "cfg_scale must be in 0..50");
    if (s.batch_count < 1 || s.batch_count > kMaxBatch)
        throw ApiError("invalid_request", "batch_count must be in 1.." + std::to_string(kMaxBatch));
    if (s.strength <= 0.0 || s.strength > 1.0)
        throw ApiError("invalid_request", "strength must be in (0, 1]");
    if (s.clip_skip < 0 || s.clip_skip > 32) throw ApiError("invalid_request", "clip_skip must be in 0..32");

    s.mode = (!s.init_image.empty() || default_img2img) ? "img2img" : "txt2img";
    if (s.mode == "img2img" && s.init_image.empty())
        throw ApiError("invalid_request", "img2img requires init_image (path to PNG/JPG/BMP)");
    return s;
}

json run_generation(const gen_setup& s, const request& r) {
    (void)r;
    const int64_t t0 = now_ms();
    g_busy.store(true);
    g_progress_stage.store(0);
    g_progress_step.store(0);
    g_progress_total.store(0);
    g_job_t0.store(t0);

    struct BusyReset {
        ~BusyReset() {
            g_busy.store(false);
            g_progress_stage.store(0);
        }
    } busy_reset;

    try {
        sd_ctx_t* ctx = ensure_context(s.entry);
        {
            std::lock_guard<std::mutex> lock(g_state_mu);
            g_active_model = s.entry->id;
        }

        sd_img_gen_opt_t* opt = sd_img_gen_opt_create();
        if (!opt) throw ApiError("internal", "sd_img_gen_opt_create failed (out of memory)");
        struct OptFree {
            sd_opt_t* p;
            ~OptFree() { if (p) sd_opt_free(p); }
        } opt_free{opt};

        // 1. raw passthrough options first, canonical fields override below.
        apply_gen_options_raw(opt, s.raw_options);

        // 2. canonical fields.
        if (!s.prompt.empty() || !s.raw_options.contains("prompt")) set_opt_str(opt, "prompt", s.prompt);
        if (!s.negative_prompt.empty() || !s.raw_options.contains("negative_prompt"))
            set_opt_str(opt, "negative_prompt", s.negative_prompt);
        set_opt_int(opt, "width", s.width);
        set_opt_int(opt, "height", s.height);
        set_opt_int(opt, "seed", s.seed);
        set_opt_int(opt, "sample.steps", s.steps);
        set_opt_float(opt, "sample.guidance.txt_cfg", s.cfg_scale);
        if (!s.sampler.empty()) set_opt_str(opt, "sample.method", s.sampler);
        if (!s.scheduler.empty()) set_opt_str(opt, "sample.scheduler", s.scheduler);
        if (s.clip_skip > 0) set_opt_int(opt, "clip_skip", s.clip_skip);
        if (s.batch_count > 1 || !s.raw_options.contains("batch_count"))
            set_opt_int(opt, "batch_count", s.batch_count);
        if (s.flow_shift >= 0) set_opt_float(opt, "sample.flow_shift", s.flow_shift);
        if (s.vae_tiling) set_opt_bool(opt, "vae_tiling.enabled", true);

        // 3. img2img inputs.
        struct TensorFree {
            sd_tensor_t* p = nullptr;
            ~TensorFree() { if (p) sd_tensor_free(p); }
        } t_init, t_mask;
        if (s.mode == "img2img") {
            int iw = 0, ih = 0, ic = 0;
            unsigned char* px = stbi_load(s.init_image.c_str(), &iw, &ih, &ic, 3);
            if (!px)
                throw ApiError("invalid_request", "cannot read init_image: " + s.init_image +
                                                       " (" + (stbi_failure_reason() ? stbi_failure_reason() : "decode failed") + ")");
            const int64_t shape[3] = {3, iw, ih};
            t_init.p = sd_tensor_create(SD_TENSOR_U8, 3, shape, px, static_cast<size_t>(iw) * ih * 3);
            stbi_image_free(px);
            if (!t_init.p) throw ApiError("invalid_request", std::string("sd_tensor_create(init_image) failed: ") + sd_last_error());
            set_opt_int(opt, "width", iw);
            set_opt_int(opt, "height", ih);
            const sd_status_t st = sd_opt_set_tensor(opt, "init_image", t_init.p);
            if (st != SD_STATUS_OK)
                throw ApiError("invalid_request", std::string("init_image rejected: ") + opt_status_text(st) + ": " + sd_last_error());
            set_opt_float(opt, "strength", s.strength);

            if (!s.mask_image.empty()) {
                int mw = 0, mh = 0, mc = 0;
                unsigned char* mp = stbi_load(s.mask_image.c_str(), &mw, &mh, &mc, 1);
                if (!mp) throw ApiError("invalid_request", "cannot read mask_image: " + s.mask_image);
                const int64_t mshape[3] = {1, mw, mh};
                t_mask.p = sd_tensor_create(SD_TENSOR_U8, 3, mshape, mp, static_cast<size_t>(mw) * mh);
                stbi_image_free(mp);
                if (!t_mask.p) throw ApiError("invalid_request", std::string("sd_tensor_create(mask_image) failed: ") + sd_last_error());
                const sd_status_t stm = sd_opt_set_tensor(opt, "mask_image", t_mask.p);
                if (stm != SD_STATUS_OK)
                    throw ApiError("invalid_request", std::string("mask_image rejected: ") + opt_status_text(stm) + ": " + sd_last_error());
            }
        }

        // 4. generate.
        sd_result_t* result = nullptr;
        g_progress_stage.store(1);
        const sd_status_t gst = sd_generate_image(ctx, opt, &result);
        if (gst != SD_STATUS_OK || !result) {
            const std::string detail = sd_last_error();
            if (result) sd_result_free(result);
            throw ApiError("generation_failed", "sd_generate_image failed: " + opt_status_text(gst) + ": " + detail);
        }
        struct ResultFree {
            sd_result_t* p;
            ~ResultFree() { if (p) sd_result_free(p); }
        } result_free{result};

        const size_t count = sd_result_get_image_count(result);
        if (count == 0) throw ApiError("generation_failed", "sd_generate_image returned no image");

        // 5. save every image.
        const fs::path out_dir = request_output_dir(s.output_dir);
        const std::string base_name = "zsd_" + iso_time_local() + "_seed" + std::to_string(s.seed) + "_" +
                                      s.entry->id + ".png";
        json images = json::array();
        int saved = 0;
        for (size_t i = 0; i < count; ++i) {
            const sd_tensor_t* t = sd_result_get_image(result, i);
            if (!t) continue;
            if (sd_tensor_type(t) != SD_TENSOR_U8 || sd_tensor_rank(t) != 3) {
                throw ApiError("generation_failed", "result image tensor is not U8 [C,W,H]");
            }
            const int c = static_cast<int>(sd_tensor_dim(t, 0));
            const int w = static_cast<int>(sd_tensor_dim(t, 1));
            const int h = static_cast<int>(sd_tensor_dim(t, 2));
            const unsigned char* data = static_cast<const unsigned char*>(sd_tensor_data(t));
            if (!data || c < 1 || c > 4) throw ApiError("generation_failed", "result image tensor is empty");

            fs::path out;
            if (s.filename.empty()) {
                out = make_output_path(out_dir, "", base_name, static_cast<int>(i));
                if (count > 1) out = batch_path(out, static_cast<int>(i), static_cast<int>(count));
            } else {
                out = make_output_path(out_dir, s.filename, base_name, static_cast<int>(i));
                if (count > 1) out = batch_path(out, static_cast<int>(i), static_cast<int>(count));
            }
            std::string werr;
            if (!save_image_file(out, w, h, c, data, werr)) throw ApiError("io_error", werr);
            json item;
            item["index"] = static_cast<int>(i);
            item["path"] = out.string();
            item["width"] = w;
            item["height"] = h;
            item["channels"] = c;
            item["bytes"] = file_size_or_zero(out);
            images.push_back(item);
            ++saved;
        }
        if (saved == 0) throw ApiError("generation_failed", "no image could be read from the result");

        const double elapsed = static_cast<double>(now_ms() - t0);
        json data;
        data["model"] = s.entry->id;
        data["model_name"] = s.entry->name;
        data["family"] = s.entry->family;
        data["mode"] = s.mode;
        data["prompt"] = s.prompt;
        data["negative_prompt"] = s.negative_prompt;
        data["width"] = s.width;
        data["height"] = s.height;
        data["steps"] = s.steps;
        data["cfg_scale"] = s.cfg_scale;
        data["seed"] = s.seed;
        data["sampler"] = s.sampler.empty() ? "auto" : s.sampler;
        data["scheduler"] = s.scheduler.empty() ? "auto" : s.scheduler;
        data["batch_count"] = static_cast<int>(count);
        data["images"] = images;
        data["elapsed_ms"] = elapsed;
        data["backend"] = g_backend;
        data["backend_variant"] = kBackendVariant;
        data["device"] = g_device_label;
        data["sd_version"] = sd_version_text().c_str();
        data["sd_revision"] = kSdRevisionId;
        {
            std::lock_guard<std::mutex> lock(g_state_mu);
            g_last_job = s.entry->id + " " + s.mode + " " +
                         std::to_string(saved) + " image(s) in " + std::to_string(static_cast<int64_t>(elapsed)) + " ms";
        }
        return data;
    } catch (const ApiError& e) {
        g_last_error = e.what();
        throw;
    } catch (const std::exception& e) {
        g_last_error = e.what();
        throw ApiError("internal", e.what());
    }
}

// ---------------------------------------------------------------- handlers
json handle_txt2img(const request& r) {
    std::lock_guard<std::mutex> lock(g_job_mu);
    gen_setup s = build_setup(r.params, false);
    if (!s.init_image.empty()) s.mode = "img2img";
    return run_generation(s, r);
}

json handle_img2img(const request& r) {
    std::lock_guard<std::mutex> lock(g_job_mu);
    gen_setup s = build_setup(r.params, true);
    s.mode = "img2img";
    return run_generation(s, r);
}

json handle_generate(const request& r) {
    std::lock_guard<std::mutex> lock(g_job_mu);
    gen_setup s = build_setup(r.params, false);
    return run_generation(s, r);
}

json handle_list_models() {
    json arr = json::array();
    std::string active;
    {
        std::lock_guard<std::mutex> lock(g_state_mu);
        active = g_active_model;
    }
    for (const auto& e : g_models) {
        json aliases = json::array();
        for (const auto& a : e->aliases) aliases.push_back(a);
        json tags = json::array();
        for (const auto& t : e->tags) tags.push_back(t);
        json comps = json::object();
        auto put = [&](const char* k, const fs::path& p) {
            if (!p.empty()) comps[k] = p.string();
        };
        put("model", e->model_path);
        put("diffusion_model", e->diffusion_model_path);
        put("vae", e->vae_path);
        put("clip_l", e->clip_l_path);
        put("clip_g", e->clip_g_path);
        put("t5xxl", e->t5xxl_path);
        put("llm", e->llm_path);
        put("llm_vision", e->llm_vision_path);
        put("clip_vision", e->clip_vision_path);
        put("taesd", e->taesd_path);
        json m;
        m["id"] = e->id;
        m["name"] = e->name;
        m["family"] = e->family;
        m["description"] = e->description;
        m["aliases"] = aliases;
        m["tags"] = tags;
        m["default"] = e->is_default;
        m["loaded"] = (active == e->id);
        m["installed"] = entry_installed(*e);
        m["runnable"] = e->has_any_model();
        m["kind"] = e->kind.empty() ? std::string("image") : e->kind;
        m["files_total"] = e->required_files.size();
        m["defaults"] = e->defaults;
        m["components"] = comps;
        m["approx_bytes"] = entry_present_bytes(*e);
        m["path"] = e->dir.empty() ? (e->model_path.empty() ? e->diffusion_model_path.string()
                                                              : e->model_path.string())
                                   : e->dir.string();
        arr.push_back(m);
    }
    json data;
    data["models"] = arr;
    data["default"] = "auto";
    return data;
}

json handle_info() {
    json data;
    data["service"] = "ZSD-LF";
    data["version"] = kServiceVersion;
    data["sd_cpp"] = std::string("stable-diffusion.cpp ") + kSdRevisionId + " (" + variant_description() + ")";
    data["sd_version"] = sd_version_text().c_str();
    data["sd_revision"] = kSdRevisionId;
    data["protocol"] = kProtocolVersion;
    data["backend"] = g_backend;                   // selected compute backend: "cpu" | "cuda" | "vulkan"
    data["backend_variant"] = kBackendVariant;     // build variant: "cpu" | "vulkan" | "cuda"
    data["backend_requested"] = g_backend_requested;
    data["backend_note"] = g_backend_note;
    data["device"] = g_device_label;               // "cpu" | "cuda:<index>" | "vulkan:<index>"
    data["device_index"] = (g_backend == "cuda" || g_backend == "vulkan") ? g_gpu_index : 0;
    data["cuda_device_count"] = g_cuda_device_count;
    data["vulkan_device_count"] = g_vulkan_device_count;
    json avail = json::array();
    avail.push_back("cpu");
    if (g_cuda_available) avail.push_back("cuda");
    if (g_vulkan_available) avail.push_back("vulkan");
    data["available_backends"] = avail;
    data["devices"] = list_devices_text();
    data["threads"] = g_threads;
    size_t installed_count = 0;
    for (const auto& e : g_models) if (entry_installed(*e)) ++installed_count;
    data["models_loaded"] = g_models.size();   // catalog entries (downloaded or not)
    data["models_installed"] = installed_count;
    data["models_catalog"] = g_models.size();
    data["active_model"] = g_active_model;
    data["models_root"] = g_models_root.string();
    data["output_dir"] = g_output_dir.string();
    data["auto_fetch"] = g_auto_fetch;
    data["auto_fetch_note"] = g_auto_fetch_note;
    data["model_source"] = g_model_source;
    data["endpoint"] = g_endpoint;
    data["app"] = g_app_name;
    data["uptime_s"] = (now_ms() - g_start_ms) / 1000.0;
    data["requests"] = g_request_count.load();
    data["errors"] = g_error_count.load();
    data["busy"] = g_busy.load();
    data["last_error"] = g_last_error;
    return data;
}

json handle_status() {
    json data;
    const bool busy = g_busy.load();
    const int stage = g_progress_stage.load();
    data["busy"] = busy;
    data["stage"] = stage == 2 ? "sampling" : (stage == 1 ? "loading" : "idle");
    data["step"] = g_progress_step.load();
    data["total_steps"] = g_progress_total.load();
    data["elapsed_ms"] = busy ? static_cast<double>(now_ms() - g_job_t0.load()) : 0.0;
    {
        std::lock_guard<std::mutex> lock(g_state_mu);
        data["active_model"] = g_active_model;
        data["last_job"] = g_last_job;
    }
    data["last_error"] = g_last_error;
    data["device"] = g_device_label;
    data["backend"] = g_backend;
    return data;
}

// sd_version() may be empty or the placeholder "unknown" when the prebuilt
// runtime does not embed a version string; fall back to the pinned revision.
std::string sd_version_text() {
    const char* v = sd_version();
    if (v != nullptr && v[0] != '\0' && std::strcmp(v, "unknown") != 0) return std::string(v);
    return std::string("sd.cpp-") + kSdRevisionId;
}

// ---------------------------------------------------------------- callbacks
template <typename Fn>
void guarded(const char* api, void* input, void* output, Fn fn) {
    const int64_t t0 = now_ms();
    try {
        const std::string body = read_call(input);

        request r = parse_request(body);
        if (r.bad) {
            ++g_error_count;
            write_call(output, error_envelope(api, "invalid_request", r.bad_message, double(now_ms() - t0)));
            return;
        }
        const json data = fn(r);
        ++g_request_count;
        write_call(output, ok_envelope(api, data, double(now_ms() - t0)));
    } catch (const ApiError& e) {
        ++g_error_count;
        g_last_error = e.what();
        std::cerr << "[zsd.service] " << api << " -> " << e.code << ": " << e.what() << std::endl;
        write_call(output, error_envelope(api, e.code, e.what(), double(now_ms() - t0)));
    } catch (const std::exception& e) {
        ++g_error_count;
        g_last_error = e.what();
        std::cerr << "[zsd.service] " << api << " failed: " << e.what() << std::endl;
        write_call(output, error_envelope(api, "internal", e.what(), double(now_ms() - t0)));
    } catch (...) {
        ++g_error_count;
        write_call(output, error_envelope(api, "internal", "unknown error", double(now_ms() - t0)));
    }
}

void LF_CDECL on_txt2img(void*, void* input, void* output) {
    guarded("txt2img", input, output, [](const request& r) { return handle_txt2img(r); });
}
void LF_CDECL on_img2img(void*, void* input, void* output) {
    guarded("img2img", input, output, [](const request& r) { return handle_img2img(r); });
}
void LF_CDECL on_generate(void*, void* input, void* output) {
    guarded("generate", input, output, [](const request& r) { return handle_generate(r); });
}
void LF_CDECL on_list_models(void*, void* input, void* output) {
    guarded("list_models", input, output, [](const request&) { return handle_list_models(); });
}
void LF_CDECL on_info(void*, void* input, void* output) {
    guarded("info", input, output, [](const request&) { return handle_info(); });
}
void LF_CDECL on_status(void*, void* input, void* output) {
    guarded("status", input, output, [](const request&) { return handle_status(); });
}
void LF_CDECL on_shutdown(void*, void*, void* output) {
    const int64_t t0 = now_ms();
    write_call(output, ok_envelope("shutdown", json{{"stopping", true}}, double(now_ms() - t0)));
    g_running.store(false);
}

// ---------------------------------------------------------------- args
struct options {
    std::string endpoint = kDefaultEndpoint;
    std::string app = kServiceName;
    fs::path models;
    fs::path output_dir;
    std::string backend;      // empty -> env ZSDCPP_BACKEND -> "auto"
    int gpu_index = 0;
    int threads = 0;
    int auto_fetch_cli = -1;  // -1 default(off) / 0 off / 1 on
    std::string model_source;
};

void print_usage() {
    std::cout
        << "usage: zsd_lf_service.exe [options]\n"
        << "  --backend <auto|cpu|gpu|cudaN|vulkanN>  compute backend (default auto; env ZSDCPP_BACKEND)\n"
        << "      auto     GPU when this GPU-variant exe sees its device (CUDA or Vulkan), otherwise CPU\n"
        << "      cpu      force CPU backend (works in every variant)\n"
        << "      gpu      require the GPU backend of this variant (cuda setup: CUDA; vulkan setup: Vulkan)\n"
        << "      cudaN    require CUDA device N (CUDA variant only; other variants exit 7)\n"
        << "      vulkanN  require Vulkan device N (Vulkan variant only; other variants exit 7)\n"
        << "  --gpu-index <n>            GPU device index for CUDA/Vulkan (default 0)\n"
        << "  --threads <n>              CPU threads for sd.cpp (default: hardware cores, min 4)\n"
        << "  --endpoint <addr>          LingoFuse endpoint (default ipc:zsd)\n"
        << "  --app <name>               LingoFuse app name (default ZSD)\n"
        << "  --models <dir>             model packages root (default: ZSDCPP_MODELS, <exe>\\models,\n"
        << "                             <exe>\\..\\models, then T:\\SD_Models\\_zsd_packages)\n"
        << "  --output-dir <dir>         where generated images go (default: ZSDCPP_OUTPUT, <exe>\\output)\n"
        << "  --auto-download            fetch missing default model package on startup\n"
        << "                             (default: off; only when explicitly requested)\n"
        << "  --model-source <name>      modelscope (default) or hf; env ZSDCPP_MODEL_SOURCE\n"
        << "  --help\n"
        << "exit codes: 0 ok, 1 bad args, 2 model init, 3 LingoFuse runtime, 4 app,\n"
        << "            5 register, 6 prepare, 7 backend unavailable\n";
}

fs::path exe_dir() {
#ifdef _WIN32
    char buf[MAX_PATH] = {0};
    const DWORD n = GetModuleFileNameA(nullptr, buf, MAX_PATH);
    if (n > 0 && n < MAX_PATH) return fs::path(std::string(buf, n)).parent_path();
#endif
    return fs::current_path();
}

bool parse_args(int argc, char** argv, options& o) {
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        auto need = [&](const char* name) -> std::string {
            if (i + 1 >= argc) throw std::runtime_error(std::string("missing value for ") + name);
            return argv[++i];
        };
        if (a == "--help" || a == "-h") { print_usage(); return false; }
        else if (a == "--endpoint") o.endpoint = need("--endpoint");
        else if (a == "--app") o.app = need("--app");
        else if (a == "--models") o.models = fs::path(need("--models"));
        else if (a == "--output-dir") o.output_dir = fs::path(need("--output-dir"));
        else if (a == "--backend" || a == "--device") o.backend = need("--backend");
        else if (a == "--gpu-index") o.gpu_index = std::stoi(need("--gpu-index"));
        else if (a == "--threads") o.threads = std::stoi(need("--threads"));
        else if (a == "--auto-download") o.auto_fetch_cli = 1;
        else if (a == "--model-source") o.model_source = lower_ascii(need("--model-source"));
        else throw std::runtime_error("unknown option: " + a);
    }
    if (o.gpu_index < 0) throw std::runtime_error("--gpu-index must be >= 0");
    if (o.threads < 0 || o.threads > 256) throw std::runtime_error("--threads must be 0..256");
    if (!o.model_source.empty() && o.model_source != "modelscope" && o.model_source != "hf")
        throw std::runtime_error("--model-source must be modelscope or hf");
    return true;
}

fs::path resolve_models_root(const fs::path& requested) {
    std::error_code ec;
    if (!requested.empty()) return requested;
    if (const char* env = std::getenv("ZSDCPP_MODELS")) {
        if (*env) return fs::path(env);
    }
    const fs::path beside = exe_dir() / "models";
    if (fs::exists(beside, ec) && fs::is_directory(beside, ec)) return beside;
    const fs::path parent_models = exe_dir().parent_path() / "models";
    if (fs::exists(parent_models, ec) && fs::is_directory(parent_models, ec)) return parent_models;
    return fs::path("T:\\SD_Models");
}

fs::path resolve_output_dir(const fs::path& requested) {
    if (!requested.empty()) return fs::absolute(requested);
    if (const char* env = std::getenv("ZSDCPP_OUTPUT")) {
        if (*env) return fs::absolute(fs::path(env));
    }
    return fs::absolute(exe_dir() / "output");
}

fs::path find_downloader_script() {
    std::error_code ec;
    std::vector<fs::path> candidates;
    if (const char* env = std::getenv("ZSDCPP_DOWNLOAD_SCRIPT")) {
        if (*env) candidates.emplace_back(env);
    }
    const fs::path here = exe_dir();
    candidates.push_back(here / "download_models.py");
    candidates.push_back(here.parent_path() / "download_models.py");
    candidates.push_back(here.parent_path() / "scripts" / "download_models.py");
    candidates.push_back(here.parent_path().parent_path() / "scripts" / "download_models.py");
    candidates.push_back(here.parent_path().parent_path().parent_path() / "scripts" / "download_models.py");
    candidates.push_back(fs::current_path() / "scripts" / "download_models.py");
    for (const auto& c : candidates)
        if (fs::is_regular_file(c, ec)) return c;
    return {};
}

#ifdef _WIN32
std::string search_exe_on_path(const char* name) {
    char buf[MAX_PATH * 4] = {0};
    const DWORD n = SearchPathA(nullptr, name, nullptr, sizeof(buf), buf, nullptr);
    if (n > 0 && n < sizeof(buf)) return std::string(buf, n);
    return {};
}

bool find_python(std::string& exe, std::string& prefix_args) {
    if (const char* env = std::getenv("ZSDCPP_PYTHON")) {
        if (*env) { exe = env; prefix_args.clear(); return true; }
    }
    std::string p = search_exe_on_path("python.exe");
    if (!p.empty()) { exe = p; prefix_args.clear(); return true; }
    p = search_exe_on_path("python3.exe");
    if (!p.empty()) { exe = p; prefix_args.clear(); return true; }
    p = search_exe_on_path("py.exe");
    if (!p.empty()) { exe = p; prefix_args = "-3 "; return true; }
    return false;
}

bool run_auto_fetch() {
    const fs::path script = find_downloader_script();
    if (script.empty()) {
        std::cerr << "[zsd.service] auto-fetch skipped: download_models.py not found near " << exe_dir().string()
                  << "\n";
        return false;
    }
    std::string py, py_prefix;
    if (!find_python(py, py_prefix)) {
        std::cerr << "[zsd.service] auto-fetch skipped: Python 3 not found in PATH\n";
        return false;
    }
    std::error_code ec;
    fs::create_directories(g_models_root, ec);
    auto quote = [](const std::string& s) { return "\"" + s + "\""; };
    const std::string cmd = quote(py) + " " + py_prefix + quote(script.string()) + " --source " +
                            g_model_source + " --dest " + quote(g_models_root.string()) + " --models " +
                            kDefaultModel;
    std::cout << "[zsd.service] auto-fetch: running " << cmd << std::endl;
    STARTUPINFOA si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    PROCESS_INFORMATION pi{};
    std::vector<char> mutable_cmd(cmd.begin(), cmd.end());
    mutable_cmd.push_back('\0');
    const BOOL ok = CreateProcessA(nullptr, mutable_cmd.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW,
                                   nullptr, nullptr, &si, &pi);
    if (!ok) return false;
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD exit_code = 1;
    GetExitCodeProcess(pi.hProcess, &exit_code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    std::cout << "[zsd.service] auto-fetch finished: exit=" << exit_code << std::endl;
    return exit_code == 0;
}
#endif

void drain_status() {
    while (LF_GetStatusCount() > 0) {
        const char* s = LF_GetStatus();
        if (!s) break;
        std::cout << "[LF] " << s << std::endl;
    }
}

}  // namespace

int main(int argc, char** argv) {
#ifdef _WIN32
    SetConsoleOutputCP(CP_UTF8);
#endif
    options o;
    try {
        if (!parse_args(argc, argv, o)) return 0;
    } catch (const std::exception& e) {
        std::cerr << "[zsd.service] " << e.what() << "\n";
        print_usage();
        return 1;
    }
    g_endpoint = o.endpoint;
    g_app_name = o.app;
    g_gpu_index = o.gpu_index;
    g_threads = o.threads;
    if (g_threads <= 0) {
        unsigned hc = std::thread::hardware_concurrency();
        g_threads = hc == 0 ? 4 : static_cast<int>(std::min<unsigned>(hc, 32));
        if (g_threads < 4) g_threads = 4;
    }
    g_models_root = fs::absolute(resolve_models_root(o.models));
    g_output_dir = resolve_output_dir(o.output_dir);
    { std::error_code ec; fs::create_directories(g_output_dir, ec); }
    g_start_ms = now_ms();

    g_model_source = "modelscope";
    if (const char* env = std::getenv("ZSDCPP_MODEL_SOURCE")) {
        if (*env) g_model_source = lower_ascii(env);
    }
    if (!o.model_source.empty()) g_model_source = o.model_source;
    if (g_model_source != "modelscope" && g_model_source != "hf") {
        std::cerr << "[zsd.service] invalid model source: " << g_model_source << "\n";
        return 1;
    }
    bool auto_fetch = false;
    std::string auto_note = "disabled (default)";
    if (const char* env = std::getenv("ZSDCPP_AUTO_FETCH")) {
        if (*env) {
            const std::string v = lower_ascii(env);
            if (v == "1" || v == "true" || v == "on" || v == "yes") {
                auto_fetch = true;
                auto_note = "enabled by ZSDCPP_AUTO_FETCH=" + v;
            } else {
                auto_note = "disabled by ZSDCPP_AUTO_FETCH=" + v;
            }
        }
    }
    if (o.auto_fetch_cli == 1) { auto_fetch = true; auto_note = "enabled by --auto-download"; }
    else if (o.auto_fetch_cli == 0) { auto_fetch = false; auto_note = "disabled by --no-auto-download"; }
    g_auto_fetch = auto_fetch;
    g_auto_fetch_note = auto_note;

    std::string backend_req = o.backend;
    if (backend_req.empty()) {
        if (const char* env = std::getenv("ZSDCPP_BACKEND")) {
            if (*env) backend_req = env;
        }
    }
    if (backend_req.empty()) backend_req = "auto";
    g_backend_requested = lower_ascii(backend_req);

    // stable-diffusion.cpp logging goes through the process-wide callback.
    sd_set_log_callback(&sd_log_cb, nullptr, false);

    std::string backend_err;
    if (!select_backend(g_backend_requested, backend_err)) {
        std::cerr << "[zsd.service] backend init failed: " << backend_err << "\n";
        return 7;
    }

    std::cout << "[zsd.service] ZSD-LF " << kServiceVersion << " sd.cpp=" << kSdRevisionId
              << " variant=" << kBackendVariant << " backend=" << g_backend_requested << " -> "
              << g_device_label << "[" << g_backend_note << "] threads=" << g_threads
              << " sd_version=" << (sd_version_text().c_str()) << std::endl;
    std::cout << "[zsd.service] models root: " << g_models_root.string() << std::endl;
    std::cout << "[zsd.service] output dir:  " << g_output_dir.string() << std::endl;

    // 0. Optional first-start auto-download (off by default; 4-18 GB per package).
    if (g_auto_fetch) {
#ifdef _WIN32
        run_auto_fetch();
#endif
    } else {
        std::cout << "[zsd.service] auto-fetch " << g_auto_fetch_note << std::endl;
    }

    // 1. Scan and validate model packages before the endpoint becomes visible.
    try {
        scan_models();
    } catch (const std::exception& e) {
        std::cerr << "[zsd.service] model init failed: " << e.what() << "\n"
                  << "[zsd.service] hint: put <package>\\zsd_model.json under " << g_models_root.string()
                  << " or run scripts\\download_models.py --dest <models_root> --models " << kDefaultModel
                  << "\n";
        return 2;
    }

    // 2. LingoFuse runtime.
    if (!LF_LoadLibrary()) {
        std::cerr << "[zsd.service] LF_LoadLibrary failed: LingoFuse64.dll not found (exe dir or PATH)\n";
        return 3;
    }
    LF_SetOption("Quiet", "True");
    LF_ResetPrepare();
    const int svc_rc = LF_PrepareService(g_endpoint.c_str(), g_endpoint.c_str());
    if (svc_rc != 1) {
        std::cerr << "[zsd.service] LF_PrepareService(" << g_endpoint << ") failed: rc=" << svc_rc << "\n";
        LF_FreeLibrary();
        return 3;
    }
    TAppHnd app = LF_CreateApp(g_app_name.c_str(), kServiceDesc);
    if (!app) {
        std::cerr << "[zsd.service] LF_CreateApp failed\n";
        LF_FreeLibrary();
        return 4;
    }
    const int cli_rc = LF_PrepareClient(g_endpoint.c_str(), app);
    if (cli_rc < 0) {
        std::cerr << "[zsd.service] LF_PrepareClient(" << g_endpoint << ") failed: rc=" << cli_rc << "\n";
        LF_FreeApp(app);
        LF_FreeLibrary();
        return 3;
    }

    struct api {
        const char* name;
        const char* desc;
        LF_CallFunc fn;
    };
    const api apis[] = {
        {"txt2img", "stable-diffusion.cpp text-to-image passthrough (prompt/model/width/height/steps/cfg_scale/seed/sampler/scheduler + raw options)", on_txt2img},
        {"img2img", "stable-diffusion.cpp image-to-image passthrough (init_image + strength, optional mask_image)", on_img2img},
        {"generate", "unified generation: img2img when init_image is present, else txt2img", on_generate},
        {"list_models", "list model packages under the models root and load state", on_list_models},
        {"info", "service version, sd.cpp revision, backend/device, threads, models and stats", on_info},
        {"status", "busy flag and progress of the running generation job", on_status},
        {"shutdown", "stop the service", on_shutdown},
    };
    for (const auto& a : apis) {
        if (!LF_RegisterCall(app, a.name, a.desc, nullptr, a.fn)) {
            std::cerr << "[zsd.service] register " << a.name << " failed\n";
            LF_FreeApp(app);
            LF_FreeLibrary();
            return 5;
        }
        std::cout << "[zsd.service] exposed " << a.name << std::endl;
    }

    const int done = LF_PrepareDone();
    if (done != 1) {
        std::cerr << "[zsd.service] LF_PrepareDone failed: rc=" << done << "\n";
        LF_ExitMainThread();
        LF_Shutdown();
        LF_FreeApp(app);
        LF_FreeLibrary();
        return 6;
    }

    std::signal(SIGINT, [](int) { g_running.store(false); });
    std::signal(SIGTERM, [](int) { g_running.store(false); });
    std::thread([] {
        std::string line;
        while (std::getline(std::cin, line)) {
            if (line == "quit" || line == "exit") {
                g_running.store(false);
                break;
            }
            if (line == "info") {
                std::cout << handle_info().dump() << std::endl;
            } else if (line == "status") {
                std::cout << handle_status().dump() << std::endl;
            } else if (line == "models") {
                std::cout << handle_list_models().dump() << std::endl;
            }
        }
    }).detach();

    std::cout << "[zsd.service] ready: endpoint=" << g_endpoint << " app=" << g_app_name
              << " backend=" << g_backend << " device=" << g_device_label
              << " models=" << g_models.size() << " source=" << g_model_source << std::endl;

    while (g_running.load()) {
        drain_status();
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }

    std::cout << "[zsd.service] shutting down" << std::endl;
    for (const auto& a : apis)
        LF_Unregister(app, a.name);
    LF_ExitMainThread();
    LF_Shutdown();
    LF_FreeApp(app);
    LF_FreeLibrary();
    {
        std::lock_guard<std::mutex> lock(g_job_mu);
        free_active_context();
    }
    sd_set_log_callback(nullptr, nullptr, false);
    g_models.clear();
    g_by_name.clear();
    std::cout << "[zsd.service] stopped" << std::endl;
    return 0;
}
