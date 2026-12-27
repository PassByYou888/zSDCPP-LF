# 平台兼容性与实测数据

## 测试环境

- 操作系统：Windows 11 x64。
- GPU 环境：NVIDIA GPU（CUDA 12.x 运行时，24GB 级显存）。
- CPU 环境：32 线程 x86_64 CPU。
- 编译器：MSVC 2022（VS2022 x64）、FPC 3.2.2、Lazarus 4.x。
- sd.cpp 运行时：commit `9496c7b`，新 C API（`sd_ctx_opt_*` / `sd_generate_image`）。
- 模型根：manifest 142 条，已部署 9 个包（`_zsd_packages\<id>\zsd_model.json`）。

## GPU 变体 vs CPU 变体

- 编译宏：GPU 变体 `ZSDCPP_BACKEND_GPU=1`；CPU 变体 `ZSDCPP_BACKEND_CPU=1`。
- 默认 `--backend`：GPU 变体为 `auto`，探测到 CUDA 用 `cuda:<gpu-index>`（默认 0），否则回退 `cpu`；CPU 变体固定 `cpu`。
- `info` 上报：GPU 变体有卡时为 `variant=gpu backend=cuda available_backends=cuda+cpu(no device)`；CPU 变体为 `variant=cpu backend=cpu available_backends=cpu`。
- CUDA 运行时：GPU 变体随服务 staging `cudart64_12.dll` / `cublas64_12.dll` / `cublasLt64_12.dll`；CPU 变体不需要。
- 显式要求 GPU：GPU 变体 `--backend cuda` 正常；CPU 变体 `--backend gpu` / `cuda` 直接报错并以退出码 7 拒绝（不静默降级）。
- 适用场景：GPU 变体用于有 NVIDIA 显卡的主机；CPU 变体用于无 GPU 机器、CI 冒烟与纯 CPU 环境。
- 两种变体共享同一源码、同一 API 协议、同一 Pascal 客户端；客户端 `TZSDServiceManager` 通过 `TZSDServiceConfig.Backend` 选择拉起哪个目录的 exe。

## 实测记录（2026-12-27）

- GPU `info`（自动拉起）：`backend=cuda variant=gpu device=cuda:0 sd_version=sd.cpp-9496c7b sd_revision=9496c7b`。
- GPU 生成（模型热，sd-turbo 512×512 steps=1 cfg=1.0 seed=42）：服务端 **1803 ms**，578 188 B PNG，客户端 `wall_ms=1922`。
- GPU 生成（首次冷加载模型）：12771 ms，PNG 正常。
- CPU 变体 `info`：`variant=cpu backend=cpu available_backends=cpu device=cpu`。
- CPU 生成 256×256（steps=1 seed=42）：15021 ms，126 699 B PNG。
- CPU 生成 512×512（同上）：**13975 ms**，578 538 B PNG（与 GPU 同 seed 均为“木桌红苹果”照片级）。
- CPU 变体越权请求 GPU（`--backend gpu`）：退出码 **7**，stderr 明确说明 CPU 变体不支持 GPU。
- CLI 自动拉起服务：约 21 s（含启动与连接）；`--no-start` attach 已运行服务约 5.3 s。
- Studio `--auto`（GPU，v2，2 个工作槽）：`result=true`，两条任务并行完成，后期编辑导出与窗体截图落盘。
- MCP 端到端测试（`scripts/test-mcp-agenthub.ps1`）：GPU 后端 26/26 PASS，CPU 后端 26/26 PASS；覆盖 health、401 鉴权、initialize、tools/list（6 个工具）、6 个工具调用、错误 JSON、stdio 纯 JSON 输出、Z-AgentHub `/api/tools` 与 `/mcp` 调用链。

证据文件位于本地 `source-data/`（不入库）：`info_gpu.json`、`info_cpu.json`、`models_gpu.json`、`status_gpu.json`、`gpu_gen_test.json`、`gpu_gen_cli.json`、`cpu_gen_cli.json`、`cpu_gen_512_cli.json`、`mcp/gpu_stdout.txt`、`mcp/cpu_stdout.txt`、`output/` 与 `output_cpu/` 出图、服务 stdout/stderr 日志。

## 兼容性结论

- GPU 主机：默认用 GPU 变体；`auto` 探测失败自动回退 CPU，行为可在 `info` 核对。
- 无 GPU 主机：部署 `deploy\cpu\` 变体，`--backend cpu` 或默认；CPU 512×512 1 步约 14 s（稳态），更高分辨率或更多步数按线性以上增长。
- 多模型：9 个包均已按包描述声明文件角色并部署；本轮实测集中验证 sd-turbo 的 GPU/CPU 全链路与 MCP 全链路，其余 8 个模型包未逐一出图验证，使用前建议先用 `zsd.exe models` 确认 `present=true` 再以小步数试跑。
- 跨平台：Windows x64 已实测；Linux/macOS 未实测（仅源码具备 FPC 条件编译与 POSIX socket 分支）。
- Windows 终端编码：服务输出 UTF-8；PowerShell 读取日志请用 `-Encoding UTF8`。中文字符提示词经 JSON 透传（客户端以 UTF-8 编码写入）。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.2` 生成：`zSDStudio-Setup-2.1.2-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。