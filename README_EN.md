# zSDCPP-LF

> A Z-Series multilingual project powered by LingoFuse: turn the open-source C++ engine stable-diffusion.cpp into a ready-to-use local image generation workbench — `zSDStudio` desktop tool for generation, queueing, model management and post-editing, a C++ service for GPU / CPU inference, and LingoFuse / CLI / MCP access for other languages.

- Showcase & docs: <https://zpascal.net/>
- Downloads: [zpascal.net](https://zpascal.net/) · [GitHub Releases](https://github.com/PassByYou888/zSDCPP-LF/releases) · [Gitee Releases](https://gitee.com/passbyyou888/zSDCPP-LF/releases)
- Community: [Z-Series invitation](https://zpascal.net/join.html) · [Forum invite thread](https://zpascal.net/forum/t/12)

## What it does

- One-screen generation: type a prompt, pick a model, click Generate, preview the image in the desktop workbench.
- GPU and CPU variants: one source tree builds both backends; the CPU build refuses GPU requests with exit code 7 instead of silently downgrading.
- Multi-task workers: the main process drives 1–4 worker subprocesses with queueing, cancel, retry and clean shutdown with no orphan processes.
- Model center: 9 model packages with per-file readiness checks, one-click switch, and a downloader subprocess.
- Built-in post editor: tone (brightness, contrast, saturation, soften, vignette, grayscale), rotate/flip and style presets on top of Z.MemoryRaster; saves copies and never overwrites originals.
- Agent-ready: standard MCP API (stdio and Streamable HTTP), verified end to end with Z-AgentHub and usable from other MCP clients.

## Multilingual access

The inference service and passthrough layer are implemented in C++; the desktop tool, CLI, MCP gateway and client library are implemented in Pascal (Lazarus/FPC). Capabilities are exposed through LingoFuse IPC, the `zsd.exe` CLI and standard MCP. See the [LingoFuse](https://github.com/PassByYou888/LingoFuse) repository for the current language matrix; verified boundary for this repository is Windows x64 (MSVC 2022 + FPC 3.2.2 + Lazarus), Linux is untested.

## Quick start

```powershell
# 1) Build the C++ services (CPU/GPU variants) and Pascal tools into deploy\
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What all

# 2) Download the default model package into the models root
py scripts\download_models.py --dest .\models --models sd-turbo

# 3) Launch the desktop workbench
$env:ZSDCPP_MODELS = (Resolve-Path .\models)
.\deploy\zSDStudio.exe
```

Unattended self-test and CLI:

```powershell
.\deploy\zSDStudio.exe --auto --backend=gpu --workers=2 --model=sd-turbo --steps=1 --seed=42
.\deploy\zsd.exe gen --prompt "a red apple on a wooden table, studio photo" --model sd-turbo --width 512 --height 512 --steps 1 --cfg 1.0 --seed 42 --json out.json
```

## Models and docs

- Weights are hosted on ModelScope (`PassByYou888/sd-models` series); the repository ships package descriptors (`model_packages\*.json`) and the download manifest (`scripts\model_files.json`) only.
- 9 packages: `sd-turbo` (default smoke model), `sd15`, `sdxl-turbo`, `sdxl-base`, `sd3.5-medium`, `z-image-turbo`, `flux1-schnell`, `flux2-klein-4b`, `qwen-image`.
- Documentation: `docs/API.md`, `docs/ARCHITECTURE.md`, `docs/BUILD_CPP.md`, `docs/MODEL_PACKAGES.md`, `docs/PASCAL_CLIENT.md`, `docs/PLATFORM_COMPATIBILITY.md`, `docs/UI_DESIGN.md`, `docs/PRODUCT.md`, `docs/DESIGN.md`, `docs/verification.md`, `docs/mcp-api.md`; Chinese README: `README.md`; machine summary: `llms.txt`.

## License

Original code in this repository is MIT licensed (`LICENSE`). Upstream stable-diffusion.cpp is MIT; ggml, CUDA Runtime, libwebp, stb and the LingoFuse runtime keep their own licenses (see `THIRD_PARTY_NOTICES.md` and `LICENSE_OVERVIEW.md`). Model weights follow their upstream licenses and are not included here.

## Project dependencies

- Build: Windows x64, Visual Studio 2022 (MSVC C++17), CMake 3.20+, Lazarus 4.x with FPC 3.2.2; the GPU variant also needs NVIDIA CUDA 12.x runtime.
- Runtime: prebuilt stable-diffusion.cpp runtime (`stable-diffusion.dll` + `ggml*.dll`, commit `9496c7b` new C API); LingoFuse runtime (`LingoFuse64.dll`, `z_ipc_64.dll`, `mimalloc*.dll`); Python 3.9+ for the model downloader (standard library only works).
- Locations are passed to the build scripts through `ZSDCPP_SD_RUNTIME`, `ZSDCPP_LINGOFUSE_BIN`, `ZSDCPP_CUDA_BIN`, `ZSDCPP_FPC`, `ZSDCPP_LAZBUILD`, `ZSDCPP_CMAKE`; no machine-specific absolute path is hard-coded.
- Related projects: [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp), LingoFuse, zShell (`TShellRunner`), Z.MemoryRaster, Z-AgentHub.

## Technology systems

- C++ 17 service: `src/zsd_lf_service.cpp` (~1,554 lines) with LingoFuse service registration, model-package scanning, parameter mapping and compile-time GPU/CPU variant switch.
- Pascal client and tools: `clients/pascal/` (types, JSON, protocol, client, service manager, LingoFuse wrapper, MCP gateway); `demos/zSDStudio2/` (modern light LCL workbench, `.lfm` + `.pas` pairs); `demos/zSDMCP/` (standalone MCP gateway); `demos/zSDStudio/` (v1 historical UI).
- Models and downloader: 9 package descriptors in `model_packages/*.json`; `scripts/download_models.py` + `scripts/model_files.json` download and verify from ModelScope.
- Scripts and docs: `scripts/build.ps1`, `start_service.ps1`, `run_demo.ps1`, `test-mcp-agenthub.ps1`, plus product, design, architecture, verification and MCP docs under `docs/`.
- Third party: `LF/` (LingoFuse C API and nlohmann/json single header), `third_party/stable-diffusion.cpp/include`, `LICENSES/`.

## Code statistics

- Original C++ service: 1 file, ~1,554 lines.
- Original Pascal: ~13,500 lines (client library, MCP gateway, v2/v1 UI and `.lfm` design files; MCP gateway alone ~1,909 lines).
- Python downloader: 1 file, ~234 lines.
- PowerShell build/test scripts: 4 files, ~718 lines.
- Model package descriptors: 9 JSON files.
- Third-party and generated artifacts are excluded: `LF/` and `third_party/` headers, `.lpi`, `.res`, binaries and docs.

## Hypothetical AI regeneration cost estimate

- Hypothetical estimate: ~15k original lines at ~8–12 output tokens per line suggests ~120k–180k output tokens for a full regeneration.
- At a generic code-model API price of ~USD 0.005–0.02 per 1k output tokens, that is ~USD 0.6–3.6, or ~USD 2–8 including multi-round debugging and documentation.
- This is a hypothetical estimate only, not actual spend; the code was not necessarily generated entirely by AI. Real cost depends on the model, context size and rework.

## Demos / screenshots

zSDStudio 2.0 Create page: light workbench with backend status, worker count and the generated preview.

![zSDStudio Create page](docs/screenshots/zSDStudio_main.png)

zSDStudio 2.0 Jobs page: two parallel workers completed two tasks; details show parameters, timing and worker slot.

![zSDStudio Jobs page](docs/screenshots/zSDStudio_jobs.png)

zSDStudio 2.0 Models page: readiness of the 9 model packages, details and download entry.

![zSDStudio Models page](docs/screenshots/zSDStudio_models.png)

zSDStudio 2.0 Post-edit workbench: tone, transform and style presets on top of Z.MemoryRaster; saves copies without overwriting originals.

![zSDStudio editor](docs/screenshots/zSDStudio_editor.png)

Exported film-contrast preset sample.

![Edited film preset output](docs/screenshots/gpu_edit_film.png)

## About the author

Lao Zhang (QQ: 600585), GitHub: <https://github.com/PassByYou888>