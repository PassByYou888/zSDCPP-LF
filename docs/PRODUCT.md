# zSDCPP-LF 产品定义（PRODUCT）

## 一句话定位

zSD Studio 是 stable-diffusion.cpp 的 Pascal 桌面工作台：把开源 C++ 推理引擎变成开箱即用的本地出图工具，支持 GPU / CPU 双后端、多任务并行、模型切换与下载、内置光栅后期编辑，并可被智能体通过 MCP 调用。

## 目标用户与真实问题

- 目标用户：需要在本地生成图片、不想折腾命令行与 Python 环境的创作者、设计师、开发者和自动化流程搭建者。
- 真实问题：stable-diffusion.cpp 本身是 C++ 推理引擎，普通用户需要自备编译环境、记参数、手动拉权重、自己写脚本排队；GPU 与 CPU 环境差异大，出错时难以判断是模型缺失还是后端不可用。
- 现有替代：各色 WebUI / ComfyUI 依赖 Python 生态、安装重、扩展多；纯 CLI 对非技术用户门槛高，也没有内置后期整理。
- 差异价值：单一 C++ 服务 + Pascal 原生桌面工具 + LingoFuse 本地 IPC，安装包轻、启动直接可用；主进程统一调度多工作进程，模型与下载状态可视化；内置 Z 系光栅后期，生成到导出不换工具；同时提供 CLI 与标准 MCP，人工与 Agent 共用同一能力。

## 核心能力（PRD-lite）

1. 创作页：提示词、负向词、模型选择、尺寸、步数、CFG、种子、采样器、调度器、输出目录、并行工作进程数（1–4）；点击「开始生成」后右侧预览结果与耗时。
2. 任务队列：显示每条任务的状态、模型、提示词、尺寸、用时、输出文件、执行槽；支持查看详情、后期编辑所选图片、重试、取消排队、删除、清除已完成。
3. 模型中心：列出全量 70 个模型家族 / 142 个文件（约 662 GiB）及其就绪状态；本地没有模型的家族同样显示「未下载」并可直接点击下载；展示包详情与默认参数；支持「设为当前模型」（仅图像生成类）「下载 / 补全模型」（独立子进程，实时日志与进度）、刷新列表、打开模型目录。
4. 后期编辑：亮度、对比度、饱和度、柔化、暗角、黑白，90° 旋转与水平/垂直翻转，4 个快捷风格预设；实时预览，保存副本 / 另存为 PNG/JPG，不覆盖原图。
5. 自动化：`--auto` 无人值守自检；`zsd.exe` CLI 覆盖 info / models / status / gen / raw；`zsd_mcp.exe` 暴露 6 个标准 MCP 工具。
6. 双后端：GPU 变体（CUDA，自动探测并回退 CPU）与 CPU 变体（强制 CPU，拒绝 GPU 请求并明确报错）。

## 不做项与边界

- 不重新实现 stable-diffusion.cpp 采样器或模型加载，只做 Passthrough 与参数映射。
- 不在仓库分发模型权重，权重统一从 ModelScope 下载。
- 首版不做复杂图层、蒙版画笔或视频后期；后期编辑为轻量影调与几何变换，原图可交给外部工具继续编辑。
- Windows x64 已实测；Linux / macOS 未实测。

## 运行环境与依赖

- Windows x64；GPU 变体需要 NVIDIA 显卡与 CUDA 12.x 运行时，CPU 变体无需 GPU。
- 运行时依赖 stable-diffusion.cpp 预编译运行时、LingoFuse 运行时；模型下载需要 Python 3.9+。
- 构建依赖 VS2022 + CMake 3.20+ + Lazarus/FPC 3.2.2；详细环境变量见 `docs/BUILD_CPP.md`。

## 典型应用价值

- 本地快速验证提示词与模型效果，不依赖云端服务。
- 批量多任务排队出图，后期一键套用统一风格导出。
- 作为其他程序或智能体的本地出图后端：CLI、LingoFuse API 与 MCP 三种接入方式并存。

## 入口

- 桌面工具：`deploy\zSDStudio.exe`。
- 命令行：`deploy\zsd.exe`。
- MCP 网关：`deploy\zsd_mcp.exe`，接入说明见 `docs/mcp-api.md`。
- 展示与下载：<https://zpascal.net/>、GitHub Releases、Gitee Releases。
- 支持与共建：<https://zpascal.net/join.html>、<https://zpascal.net/forum/t/12>。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.2` 生成：`zSDStudio-Setup-2.1.2-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。