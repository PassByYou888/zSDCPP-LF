# Windows 安装与首次使用（zSD Studio 2.1）

zSD Studio 提供三套 Windows x64 安装程序（Inno Setup 7，按用户安装，默认无需管理员权限）：

- `zSDStudio-Setup-2.1.3-CPU.exe`：任意 Windows 10/11 x64；随包 stable-diffusion.cpp CPU 基线 + ggml CPU 变体；最通用，没有独立显卡也能用。
- `zSDStudio-Setup-2.1.3-Vulkan.exe`：支持 Vulkan 的显卡（NVIDIA / AMD / Intel）；在 CPU 基线之上带 `ggml-vulkan.dll` + `vulkan-1.dll`；需要显卡驱动提供 Vulkan，探测不到设备时可回落 CPU。
- `zSDStudio-Setup-2.1.3-CUDA.exe`：NVIDIA 显卡（Pascal 及以上）；在 CPU 基线之上带 `ggml-cuda.dll` + CUDA 12 运行库 DLL；不需要安装 CUDA Toolkit，但需要较新的 NVIDIA 驱动，探测不到设备时可回落 CPU。

三套安装包都**不包含任何模型权重**，只带软件、推理运行时和模型下载工具。

## 1. 安装

1. 下载并运行对应变体的 `zSDStudio-Setup-2.1.3-<CPU|Vulkan|CUDA>.exe`。
2. 按向导接受默认安装目录（按用户安装时为 `%LOCALAPPDATA%\Programs\zSD Studio`）或自行选择。
3. 安装完成后可从开始菜单或桌面快捷方式启动 `zSD Studio`。
4. 同一台机器切换变体时，直接运行另一套安装程序覆盖安装即可；`models` 目录不会被卸载或删除。

安装目录中的主要内容：

- `zSDStudio.exe`：桌面工作台（浅色图文 UI，含创作、任务队列、模型中心、后期编辑）。
- `zsd.exe`：命令行工具（`info` / `models` / `gen` / `shutdown` 等）。
- `zsd_mcp.exe`：MCP 网关（可接 Z-AgentHub 或其他 MCP 客户端）。
- `zsd_lf_service.exe` + 运行时 DLL：C++ 推理服务与 stable-diffusion.cpp 运行时。
- `zsd_variant.txt`：记录本安装包变体（`cpu` / `vulkan` / `cuda`）。
- `python\python.exe` + `scripts\download_models.py` + `scripts\model_files.json`：模型下载运行时（只用 Python 标准库）。
- `model_packages\*.json`：内置全量模型目录（70 个包描述、142 个文件条目，仅描述与下载元数据，不含权重）。
- `assets\`：界面图标与配图；`docs\`：文档。

## 2. 下载模型（首次必做）

打开 `zSD Studio` 后，点击左侧「模型中心」：

1. 通过表格上方的「分类」下拉框按类型筛选（全部类型 / 图像生成 / 编辑 / 视频生成 / 超分 / 放大 / LoRA 适配 / 共享组件 / TAESD 预览），或在「搜索」框输入模型 ID、名称或关键词（支持空格分词）实时过滤；右侧显示「显示 N / 70 个模型」，点「清空」恢复全部。
2. 在筛选后的列表中选择要用的模型（首次推荐 `sd-turbo`，512×512、1~4 步即可出图）。
3. 点击「加入后台下载」，工具会在后台启动独立子进程，通过内嵌 Python 从 **PassByYou888 的三批 ModelScope 仓库**（`sd-models` / `sd-models-batch2` / `sd-models-batch3`，遇到不可达时自动回退 hf-mirror）按需下载；可连续点击多个模型，最多同时下载 4 个，在「后台下载任务」列表切换查看每个任务的实时进度与日志（断点续传、大小与 SHA-256 校验）。
4. 下载完成后状态变为「已就绪」，点击「设为当前模型」，回到「创作」页填写提示词并点击「开始生成」；已完成的任务记录可点「清理已完成」清空。

内置全量目录共 **70 个模型家族 / 142 个文件（约 662 GiB）**，本地没有权重时也会全部列出并标记「未下载」，选中任意模型即可点击「加入后台下载」。按类型分为图像生成/编辑、视频生成、超分/放大、LoRA 适配、共享组件库与 TAESD 预览；常用 9 个图像生成包：`sd-turbo`（默认）、`sd15`、`sdxl-turbo`、`sdxl-base`、`sd3.5-medium`、`z-image-turbo`、`flux1-schnell`、`flux2-klein-4b`、`qwen-image`。脱敏模型在名称与说明中明确标注，下载前请自行确认适用性。

### 使用第三方模型

如果 PassByYou888 ModelScope 收录的模型不够用，可以从其他网站自行下载**兼容 stable-diffusion.cpp** 的模型，按 `_zsd_packages\<模型ID>\zsd_model.json` 的目录格式放入模型根目录即可使用（模型根默认是安装目录下的 `models`，也可通过环境变量 `ZSDCPP_MODELS` 指定）。工作台「模型中心」与命令行 `zsd.exe models` 均会给出同样的提示。

### 命令行下载示例

```powershell
cd "$env:LOCALAPPDATA\Programs\zSD Studio"
.\python\python.exe .\scripts\download_models.py --dest .\models --models sd-turbo
```

脚本支持断点续传、文件大小与 SHA-256 校验；`--models` 可传多个模型 ID，`--list` 可查看全部 70 个内置包；`--check` 可校验本地模型是否齐全；`--models all` 可下载全量约 662 GiB。下载源默认 `modelscope`（三批仓库直链，失败自动回退备用源），也支持 `--source hf`。

## 3. 使用工作台

- **创作**：填写提示词、负向提示词，选择模型、尺寸、步数、CFG、采样器、调度器与并行工作进程数（1–4），点击「开始生成」。
- **任务队列**：查看每个任务的排队/运行/完成状态、耗时、执行槽与输出文件；支持后期编辑所选图片、重试、取消排队、删除与清除已完成。
- **模型中心**：查看全量 70 个模型包（状态 / 模型 ID / 类型 / 说明）的就绪状态，支持按分类筛选和关键词搜索；本地未下载的模型直接显示并可点击「加入后台下载」，支持多个模型并发后台下载、逐个查看进度与日志、清理已完成记录、设置当前模型（仅图像生成类）、刷新列表与打开模型目录。
- **后期编辑**：基于 Z 系光栅核心 `Z.MemoryRaster` 的独立工作台，支持亮度、对比度、饱和度、柔化、暗角、黑白、旋转翻转与四组快捷风格预设；「保存副本 / 另存为」不会覆盖原图。

主窗口是唯一控制面，内部通过 LingoFuse IPC 启动并管理 1–4 个推理子进程与下载子进程；退出工作台时会回收全部子进程。

## 4. 命令行与自动化

```powershell
# 查看服务信息（自动拉起对应变体服务）
.\zsd.exe info

# 列出可用模型
.\zsd.exe models

# 生成图片（自动从 passbyyou 的模型根读取）
.\zsd.exe gen --model sd-turbo --prompt "a red apple on a wooden table, soft natural light" --width 512 --height 512 --steps 2 --cfg 1.0 --seed 42

# 指定后端（安装版只有单变体时通常保持 auto 即可）
.\zsd.exe info --backend cpu

# 无人值守桌面自检（生成 4 张真实界面截图与日志后退出）
.\zSDStudio.exe --auto --model sd-turbo --steps 1 --seed 42
```

环境变量：

- `ZSDCPP_MODELS`：模型根目录（默认安装目录下 `models`；也可指定外部目录，如自行准备的模型目录）。
- `ZSDCPP_OUTPUT`：输出目录（默认 `<exe>\output`）。
- `ZSDCPP_BACKEND`：默认后端（服务启动用，`auto` 时 GPU 变体优先本变体 GPU，无设备回落 CPU）。
- `ZSDCPP_PYTHON`：自定义 Python（默认使用安装目录内嵌 `python\python.exe`）。

安装版只有一个推理服务可执行文件（位于安装目录根），`zsd.exe` 与 `zSDStudio.exe` 会通过 `zsd_variant.txt` 识别并自动使用它。

## 5. 卸载与数据保留

- 在 Windows「设置 → 应用」或开始菜单「卸载 zSD Studio」中卸载。
- 卸载会移除程序与运行时文件，但保留 `<安装目录>\models` 与 `<安装目录>\output` 中的模型与输出图片（`models` 目录设置为卸载不删除）。
- 如需彻底清理，手动删除模型目录与输出目录即可。

## 6. 从源码构建安装包（开发者）

前置：Windows x64、MSVC 2022、CMake 3.24+、Lazarus/FPC 3.2.2、Inno Setup 7（`ISCC.exe`）、以及 `scripts\build.ps1` 用到的环境变量 `ZSDCPP_SD_RUNTIME`、`ZSDCPP_LINGOFUSE_BIN`、`ZSDCPP_CUDA_BIN`、`ZSDCPP_VULKAN_BIN`。

```powershell
# 1) 编译服务与 Pascal 工具（三变体）
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What all

# 2) 生成内嵌 Python 与安装包
pwsh -File scripts\make_embedded_python.ps1 -Source <Python 目录> -Dest deploy\python
pwsh -File scripts\build_installer.ps1 -Variant all -Version 2.1.3
```

产物位于 `dist\`：`zSDStudio-Setup-2.1.3-CPU.exe`、`zSDStudio-Setup-2.1.3-Vulkan.exe`、`zSDStudio-Setup-2.1.3-CUDA.exe`。打包脚本会对每个 stage 做硬性检查：不得包含 `.safetensors / .gguf / .ckpt / .pt / .pth / .onnx / .bin` 或 `models\` 路径下的任何权重文件。