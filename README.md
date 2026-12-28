# zSDCPP-LF

> Z 系多语言项目（LingoFuse 生态）｜把开源 C++ 推理引擎 stable-diffusion.cpp 接成一套开箱即用的本地图像生成工作台：`zSDStudio` 桌面工具负责出图、排队、模型管理与后期编辑，C++ 服务负责 CPU / Vulkan / CUDA 三套后端推理，其他语言可通过 LingoFuse、CLI 与 MCP 接入。

- 展示与文档：<https://zpascal.net/>
- 三套一键下载：[zpascal.net](https://zpascal.net/) · [GitHub Releases](https://github.com/PassByYou888/zSDCPP-LF/releases) · [Gitee Releases](https://gitee.com/passbyyou888/zSDCPP-LF/releases)
- 社区与共建：[Z 系共同用户邀请函](https://zpascal.net/join.html) · [论坛邀请帖](https://zpascal.net/forum/t/12)

## 它能为你做什么

- 一句话出图：在 `zSDStudio` 填提示词、选模型、点「开始生成」，就能在桌面看到结果，不要求会写代码。
- CPU / Vulkan / CUDA 三套后端：Windows 提供三套独立 Setup（CPU 基线、Vulkan、CUDA），各自带齐运行时依赖；安装包不含任何模型权重，运行期按需从 PassByYou888 的 ModelScope 下载，也支持放置兼容 stable-diffusion.cpp 的第三方模型。
- 多任务并行：主进程统一调度 1–4 个工作进程（主服务 + 按需拉起的 `zsd.exe` 子进程），任务可排队、取消、重试，退出时回收全部子进程。
- 模型中心：内置全量目录 70 个模型家族 / 142 个文件（约 662 GiB，含图像生成、视频生成、超分、LoRA、共享组件与 TAESD）；本地没有权重也会列出并标注「未下载」，支持按分类筛选与关键词搜索（空格分词实时过滤），选中后加入后台下载（最多 4 个模型并发、可逐个查看进度与日志），完成后自动刷新为「已就绪」。
- 自带后期编辑：基于 Z 系光栅核心 `Z.MemoryRaster` 做亮度、对比度、饱和度、柔化、暗角、旋转翻转与风格预设，另存副本不覆盖原图。
- 现代浅色图文界面：2.1 重构为浅色工作台，创作 / 任务队列 / 模型中心 / 后期编辑四页均配 AI 生成的主题插画与引导文案，模型详情与下载提示更清晰；2.1.3 模型中心新增分类筛选、关键词搜索与多任务后台下载面板。
- 可被智能体调用：提供标准 MCP API（stdio / Streamable HTTP），默认接入 Z-AgentHub，也可接其他 MCP 客户端。

## 多语言接入

本仓以 C++ 实现推理服务与 Passthrough 接口，以 Pascal（Lazarus/FPC）实现桌面工具、CLI、MCP 网关与客户端库；同一套能力通过 LingoFuse IPC、`zsd.exe` 命令行与标准 MCP 对外提供，可被其他语言调用。完整语言矩阵与当前覆盖数以 [LingoFuse](https://github.com/PassByYou888/LingoFuse) 最新文档为准；本仓实测边界为 Windows x64（MSVC 2022 + FPC 3.2.2 + Lazarus），Linux 未实测。

## 三套一键下载

- 站内下载与展示页：<https://zpascal.net/>
- GitHub Releases：<https://github.com/PassByYou888/zSDCPP-LF/releases>
- Gitee Releases：<https://gitee.com/passbyyou888/zSDCPP-LF/releases>

仓库本身提供源码与脚本；Windows 三套安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成（`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`），模型权重不随仓库或安装包分发。详见 `docs/INSTALL_WINDOWS.md`。

## 快速开始

```powershell
# 1) 构建 C++ 服务（CPU/Vulkan/CUDA 三变体）与 Pascal 工具，产物在 deploy\
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What all

# 2) 下载默认模型包 sd-turbo 到模型根（默认 ./models，也可用 --dest 指定）
py scripts\download_models.py --dest .\models --models sd-turbo

# 3) 启动桌面工作台（点击路径：选模型 → 填提示词 → 开始生成 → 后期编辑）
$env:ZSDCPP_MODELS = (Resolve-Path .\models)
.\deploy\zSDStudio.exe
```

无人值守自检与命令行用法：

```powershell
.\deploy\zSDStudio.exe --auto --backend=auto --workers=2 --model=sd-turbo --steps=1 --seed=42 --models .\models
.\deploy\zsd.exe gen --prompt "a red apple on a wooden table, studio photo" --model sd-turbo --width 512 --height 512 --steps 1 --cfg 1.0 --seed 42 --json out.json
```

`zsd.exe` 按 `--backend auto|cpu|vulkan|cuda` 自动拉起对应变体服务（顺序 cuda → vulkan → cpu）；也可以先 `scripts\start_service.ps1 -Backend cpu -Models .\models` 手动起服务，再加 `--no-start` 连接。

异步 HTTP API（供 LLM / Agent / 其他程序调用）：`zSDStudio.exe` 启动后默认在 `http://127.0.0.1:8795` 提供异步任务 API，支持提交即返回、完成后回调通知（图片 base64 直接推送）、等待/轮询取图与一次多张；`zsd.exe api-gen --wait --out-dir <dir>` 可直接作为命令行调用示例。接口、参数、回调格式与 CLI 示例见 `docs/ASYNC_HTTP_API.md`。

## 模型与配套

- 模型权重托管在 ModelScope 三批仓库：`PassByYou888/sd-models`（71 文件）、`PassByYou888/sd-models-batch2`（61 文件）、`PassByYou888/sd-models-batch3`（10 文件）；本仓库只放包描述 `model_packages\*.json` 与下载清单 `scripts\model_files.json`，不含权重。
- 全量目录共 70 个包 / 142 个文件（约 662.27 GiB）：常用 9 个生成包为 `sd-turbo`（默认冒烟包）、`sd15`、`sdxl-turbo`、`sdxl-base`、`sd3.5-medium`、`z-image-turbo`、`flux1-schnell`、`flux2-klein-4b`、`qwen-image`；其余 61 个包覆盖 FLUX / Qwen-Image / SD3.5 / Z-Image 其他变体、Chroma、Wan / LTX / HunyuanVideo 视频模型、超分模型、脱敏模型与共享组件库。Batch3 的 5 个脱敏文件在 ModelScope 使用中性远端文件名，下载器已内置映射；该批 ModelScope 直链不可用时会自动回退到 hf-mirror 并校验 SHA-256。
- 配套文档：`docs/API.md`、`docs/ASYNC_HTTP_API.md`、`docs/ARCHITECTURE.md`、`docs/BUILD_CPP.md`、`docs/MODEL_PACKAGES.md`、`docs/PASCAL_CLIENT.md`、`docs/PLATFORM_COMPATIBILITY.md`、`docs/INSTALL_WINDOWS.md`、`docs/UI_DESIGN.md`、`docs/PRODUCT.md`、`docs/DESIGN.md`、`docs/verification.md`、`docs/mcp-api.md`。
- 英文简介：`README_EN.md`；机器可读摘要：`llms.txt`。

## 许可

本项目原创代码以 MIT 许可发布（见 `LICENSE`）。上游 stable-diffusion.cpp 为 MIT；ggml、CUDA Runtime、libwebp、stb 与 LingoFuse 运行时遵循各自许可，详见 `THIRD_PARTY_NOTICES.md` 与 `LICENSE_OVERVIEW.md`。模型权重按各自上游许可从 ModelScope 获取，本仓库不包含权重。

## 项目依赖关系

- 构建依赖：Windows x64、Visual Studio 2022（MSVC C++17）、CMake 3.20+、Lazarus 4.x 自带 FPC 3.2.2；Vulkan 变体另需 Vulkan SDK/运行时（打包时带入 `vulkan-1.dll`），CUDA 变体另需 NVIDIA CUDA 12.x 运行时（打包时带入 CUDA 12 运行库）。
- 运行依赖：stable-diffusion.cpp 预编译运行时（`stable-diffusion.dll` + `ggml*.dll`，commit `9496c7b` 的新 C API）；LingoFuse 运行时（`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc*.dll`）；模型下载脚本需要 Python 3.9+（仅用标准库即可运行）。
- 路径配置：以上依赖位置通过环境变量 `ZSDCPP_SD_RUNTIME`、`ZSDCPP_LINGOFUSE_BIN`、`ZSDCPP_CUDA_BIN`、`ZSDCPP_FPC`、`ZSDCPP_LAZBUILD`、`ZSDCPP_CMAKE` 传入构建脚本，仓库不硬编码本机绝对路径。
- 相关项目：上游推理引擎 [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp)；跨语言通信层 LingoFuse；子进程管控 zShell（`TShellRunner`）；光栅后期核心 Z.MemoryRaster；默认智能体后台 Z-AgentHub。

## Z 系工具体系与仓库互链

- 工具体系底座：Z-AgentHub（含 Z-AgentHub RAG 信息支持子系统）。
- 依赖 Z-AgentHub 的工具：Z-AgentHub RAG、Z-AgentChat、ZSearch Studio、zWiki-LF。
- 层级关系：Z-AgentChat 是最高层应用；其下为中间层 ZSearch Studio；底座为 Z-AgentHub（含 RAG）。
- 检索链路：Z-AgentChat 触发搜索时，把搜索请求转给 ZSearch Studio；ZSearch Studio 按当前环境决定是否检索 zWiki-LF，并同时把查询转给 Z-AgentHub RAG。
- 本仓库定位：本仓库是 Z 系工具体系中的工具之一，不直接参与 Z-AgentChat → ZSearch Studio → zWiki-LF / Z-AgentHub RAG 的检索链。

### 其他 Z 系工具仓库

- Z-Studio Desktop：https://github.com/PassByYou888/Z-Studio
- Z-AgentHub（含 RAG）：https://github.com/PassByYou888/Z-AgentHub
- Z-AgentChat：https://github.com/PassByYou888/Z-AgentChat
- ZSearch Studio：https://github.com/PassByYou888/ZSearch-Studio
- Z-MediaStudio：https://github.com/PassByYou888/Z-MediaStudio
- Z.ImLang Studio：https://github.com/PassByYou888/Z-ImLang
- zCaption Studio（zCaption-LF）：https://github.com/PassByYou888/zCaption-LF
- zWiki-LF：https://github.com/PassByYou888/zWiki-LF
- zFileTunnel-LF：https://github.com/PassByYou888/zFileTunnel-LF
- Z-Snap：https://github.com/PassByYou888/Z-Snap
- zShell（远程执行工作室）：https://github.com/PassByYou888/zShell

## 技术体系构成

- C++ 17 服务：`src/zsd_lf_service.cpp`（约 1 554 行），实现 LingoFuse 服务注册、模型包扫描、参数映射与 CPU/Vulkan/CUDA 三变体编译开关。
- Pascal 客户端与工具：`clients/pascal/`（类型、JSON、协议、客户端、服务管理器、LingoFuse 封装、MCP 网关）；`demos/zSDStudio2/`（现代浅色 LCL 工作台，`.lfm` + `.pas` 成对）；`demos/zSDMCP/`（独立 MCP 网关）；`demos/zSDStudio/`（v1 历史界面）。
- 模型与下载：`model_packages/*.json` 70 个包描述（对应 70 个模型家族），`scripts/model_files.json` 收录 142 个文件的 ModelScope 直链 / hf-mirror 备用链接与 SHA-256，`scripts/download_models.py` 负责一键下载、断点续传、逐文件大小与 SHA-256 校验；`scripts/refresh_catalog.py` 可从集合清单重建目录。
- 脚本与文档：`scripts/build.ps1`、`start_service.ps1`、`run_demo.ps1`、`test-mcp-agenthub.ps1`，以及 `docs/` 下的产品、设计、架构、验证与接入文档。
- 三方代码：`LF/`（LingoFuse C API 与 nlohmann/json 单头文件）、`third_party/stable-diffusion.cpp/include`（上游头文件）、`LICENSES/`。

## 代码量统计

- 自研 C++ 服务：1 个文件，约 1 554 行。
- 自研 Pascal：约 13 500 行（含客户端库、MCP 网关、v2/v1 界面与 `.lfm` 设计文件；其中 MCP 网关约 1 909 行）。
- Python 下载脚本：1 个文件，约 234 行。
- PowerShell 构建与测试脚本：4 个文件，约 718 行。
- 模型包描述：70 个 JSON 文件（142 个文件条目，约 662 GiB）。
- 三方与生成物不计入自研：`LF/` 与 `third_party/` 头文件、`.lpi`、`.res`、二进制与文档。

## AI 重生成成本假设估算

- 假设性估算：按自研代码约 1.5 万行、平均每行约 8–12 个输出 token 估算，全量重生成约 12–18 万输出 token。
- 按通用代码模型 API 每千输出 token 约 0.005–0.02 美元的量级假设，重生成成本约 0.6–3.6 美元，加上多轮调试与文档约 2–8 美元量级。
- 以上只是假设性估算，不代表实际发生费用，代码不一定全部由 AI 生成；实际费用取决于所用模型、上下文长度与返工次数。

## Demo 列表 / 运行截图

zSDStudio 2.1 创作页：浅色图文工作台，顶部显示后端与 2/2 工作进程在线，左侧为工作区导航与主题插画，右侧为生成结果预览。

![zSDStudio 创作页](docs/screenshots/zSDStudio_main.png)

zSDStudio 2.1 任务队列页：两个工作进程并行完成两条任务（worker 1 / worker 2），右侧查看预览、参数、耗时与执行槽。

![zSDStudio 任务队列页](docs/screenshots/zSDStudio_jobs.png)

zSDStudio 模型中心页：全量 70 个模型目录（142 个文件 / 三批 ModelScope 仓库）均可列出；本地缺失的模型显示「未下载」，选中后可直接点击「下载 / 补全模型」拉取，已下载的 `sd-turbo` 显示「已就绪」。界面同时保留包详情、第三方兼容模型提示与多工作进程调度。

![zSDStudio 模型中心页](docs/screenshots/zSDStudio_models.png)

zSDStudio 2.1 后期编辑工作台：基于 Z.MemoryRaster 的影调、变换与风格预设，另存副本不覆盖原图。

![zSDStudio 后期编辑工作台](docs/screenshots/zSDStudio_editor.png)

后期编辑导出的电影对比预设成品示例。

![后期编辑导出成片](docs/screenshots/zSDStudio_edit_film.png)

## 关于作者

老张（QQ: 600585），GitHub：<https://github.com/PassByYou888>