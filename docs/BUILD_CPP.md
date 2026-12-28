# 构建指南（C++ 服务 / 两变体 / Pascal 工具）

## 依赖

- Visual Studio 2022（MSVC x64，C++17）。
- CMake 3.20+。
- stable-diffusion.cpp 预编译运行时（commit `9496c7b`）：`stable-diffusion.dll`、`ggml*.dll`、`include/`；目录通过 `-SdRuntime` 或环境变量 `ZSDCPP_SD_RUNTIME` 传入。
- CUDA 12.x 运行时（仅 GPU 变体）：`cudart64_12.dll`、`cublas64_12.dll`、`cublasLt64_12.dll`；路径通过 `-CudaBin` 或 `ZSDCPP_CUDA_BIN` 传入，未设置时从 `CUDA_PATH\bin` 推断。
- LingoFuse 运行时：`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`；路径通过 `-LingoFuseBin` 或 `ZSDCPP_LINGOFUSE_BIN` 传入。
- FPC 3.2.2 与 Lazarus（lazbuild）：通过 `-Fpc` / `-LazBuild` 或 `ZSDCPP_FPC` / `ZSDCPP_LAZBUILD` 传入；未设置时自动在 `PATH` 与 `LAZARUS_DIR` 下查找。
- Python 3.9+（仅模型下载脚本使用）。

导入库 `third_party\sd\stable-diffusion.lib` 由 `dumpbin /exports <runtime>\stable-diffusion.dll` 得到符号，再经 `lib /def:stable-diffusion.def /machine:x64 /out:stable-diffusion.lib` 生成；头文件 `third_party\stable-diffusion.cpp\include\` 为上游 `9496c7b` 版本。

## 配置与编译 C++ 服务

```powershell
# 在仓库根目录，先设置运行时与工具链位置
$env:ZSDCPP_SD_RUNTIME = '<stable-diffusion runtime folder>'
$env:ZSDCPP_LINGOFUSE_BIN = '<LingoFuse runtime folder>'
$env:ZSDCPP_CUDA_BIN = '<CUDA toolkit bin folder>'

# 一键构建（CPU/GPU 服务 + Pascal CLI/GUI/MCP）
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What all
```

也可以手工调用 CMake 分别构建两个变体：

```powershell
cmake -S . -B build-gpu -G "Visual Studio 17 2022" -A x64 -DZSDCPP_BACKEND=gpu -DSD_RUNTIME_DIR=$env:ZSDCPP_SD_RUNTIME
cmake --build build-gpu --config Release

cmake -S . -B build-cpu -G "Visual Studio 17 2022" -A x64 -DZSDCPP_BACKEND=cpu -DSD_RUNTIME_DIR=$env:ZSDCPP_SD_RUNTIME
cmake --build build-cpu --config Release
```

`scripts\build.ps1` 编完后把 `build-gpu\Release\zsd_lf_service.exe` 复制到 `deploy\gpu\`、`build-cpu\Release\zsd_lf_service.exe` 复制到 `deploy\cpu\`。已存在构建目录时直接增量编译，不再要求重新传入 `-DSD_RUNTIME_DIR`。

### 两个变体的差异（编译期宏 `ZSDCPP_BACKEND_GPU=1` / `ZSDCPP_BACKEND_CPU=1`）

- GPU 变体：`--backend auto` 默认先探测 CUDA（`sd_get_device_count` 等），有设备则 `cuda:0`，否则回退 CPU 并在 `info` 里如实上报；可 `--backend cuda --gpu-index N` 强制指定。
- CPU 变体：固定 `backend=cpu`、`device=cpu`、`available_backends=cpu`。传入 `--backend gpu/cuda` 时直接拒绝启动，stderr 打印说明并返回退出码 7（`backend_unavailable`），不会静默降级。

### post-build staging 与 deploy 目录

`CMakeLists.txt` 的 `POST_BUILD` 把运行时 DLL 复制到 `build-<variant>\Release\`，脚本再复制 exe 到 `deploy\<variant>\`。`deploy\` 最终布局：

- `zsd.exe`：Pascal CLI。
- `zSDStudio.exe`：v2 LCL 工作台（现代浅色 UI）。
- `zsd_mcp.exe`：MCP 网关（stdio / Streamable HTTP）。
- `LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`。
- `gpu\zsd_lf_service.exe` 与 `cpu\zsd_lf_service.exe` 及各自运行时 DLL。
- `model_packages\*.json`、`scripts\download_models.py`、`scripts\model_files.json`。
- `legacy\zSDStudio.exe`：v1 历史界面（仅在单独构建 v1 时生成）。

## Pascal 工程入口（pmmake）

仓库根目录 `pmmake.pms` 登记全部 Pascal 工程：

```powershell
pmmake pmmake.pms --dry-run
pmmake pmmake.pms --build --mode=Release --rebuild
```

- `zSDStudio2`：`demos\zSDStudio2\zSDStudio.lpr`，LCL GUI，输出 `deploy\zSDStudio.exe`。
- `zSDStudioLegacy`：`demos\zSDStudio\zSDStudio.lpr`，LCL GUI，输出 `deploy\legacy\zSDStudio.exe`（与 v2 分开避免覆盖）。
- `zSDMCP`：`demos\zSDMCP\zsd_mcp.lpr`，控制台，输出 `deploy\zsd_mcp.exe`。
- `zsd.exe` CLI 由 `scripts\build.ps1 -What pascal` 用 FPC 直接编译 `clients\pascal\cli\zsd_cli.pas`。

要点：`clients\pascal\` 的单元通过 lpi 的 `OtherUnitFiles` 引入；`zSDStudio.lpi` 的 `TargetFilename` 为 `..\..\deploy\zSDStudio`，`UnitOutputDirectory` 为 `..\..\build-zsdstudio2`。**增量构建不会重新嵌入已改动的 `.lfm`**，改动窗体后要用 `--rebuild`、`-B` 或 touch `.pas` 再编。

## 已知构建注意点

1. `.pas` 中必须保留 `{$R *.lfm}`，且 `.lfm` 根对象名要与 `TzSDStudioForm` / `TzSDEditForm` 一致。
2. `LF_Set_Opt_Wait_Connection_ReadyOk(False)` 使 `PrepareDone` 异步返回：客户端在 `LF_CallApp` 前必须 `LF.CheckApi(FServiceApp, Api)` 为真。
3. CLI 退出不要调用 `Halt`（会跳过清理导致进程挂起）；`Dispatch()` 返回退出码，主程序设 `ExitCode` 后自然结束。
4. FPC 把 `QWord` 直接转 `Double` 会得到 NaN，统一经 `Int64` 中转。
5. 服务端 `sd_version()` 在部分运行库里返回字面量 `unknown`，已由 `sd_version_text()` 回退为 `sd.cpp-9496c7b`。
6. 每请求 `output_dir` / `filename` 由 `request_output_dir()` / `request_output_filename()` 解析：绝对路径原样，相对路径相对服务启动时的 `--output-dir` 或 `binary_dir`。
7. 控制台程序默认关闭 LingoFuse 启动日志输出（`lingofuse_import.pas` 本地补丁），从而保证 MCP stdio 的 stdout 只有纯 JSON-RPC 行；需要日志时可调用 `LF_Set_Opt_ConsoleOutput(True)`。

## 服务退出码一览

- 0：正常退出（shutdown 或 stdin 收到 quit/exit）。
- 1：参数错误或通用初始化失败。
- 2：模型根目录扫描失败（无 zsd_model.json 包等）。
- 3：LingoFuse 运行库加载 / PrepareService 失败。
- 4：LF_CreateApp 失败。
- 5：LF_RegisterCall 注册 API 失败。
- 6：LF_PrepareDone 失败。
- 7：后端不可用（如 CPU 变体传 `--backend gpu`、GPU 变体在无 CUDA 机器强制 `--backend cuda`）。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成：`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。