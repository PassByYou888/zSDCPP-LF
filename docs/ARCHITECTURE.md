# zSD Studio 2.0 架构（工具与应用层）

定位：本仓库不只是 C++ 服务源码，而是 **stable-diffusion.cpp 的 Pascal 工具体系**。上层 `zSDStudio.exe`（LCL 桌面工作台）是用户直接使用的应用；下层 C++ 服务、Pascal 客户端库、CLI、MCP 网关与模型下载脚本都是它的组成部分。

## 进程拓扑

```mermaid
flowchart LR
  subgraph Main["主进程 zSDStudio.exe（唯一控制面：UI / 调度 / 生命周期 / 日志）"]
    UI["LCL 窗体<br/>zsd2.studio / zsd2.editor"]
    CORE["TZSDCore<br/>任务队列 + 工作池调度"]
    RDL["模型目录<br/>list_models / 就绪校验"]
    DL["下载器<br/>TShellRunner"]
    RST["栅格后期核心<br/>zsd2.raster (Z.MemoryRaster)"]
    UI --> CORE
    UI --> RDL
    UI --> DL
    UI --> RST
  end

  subgraph Workers["推理子进程池（CPU 或 GPU 变体）"]
    W0["slot 0<br/>zsd_lf_service.exe<br/>ipc:zsd"]
    W1["slot 1<br/>zsd_lf_service.exe<br/>ipc:zsd.1"]
    W2["slot 2<br/>zsd_lf_service.exe<br/>ipc:zsd.2"]
  end

  MCP["zsd_mcp.exe<br/>MCP 网关（stdio / HTTP）"]
  PY["python.exe<br/>download_models.py"]
  MS["ModelScope<br/>PassByYou888/sd-models"]
  GPU["stable-diffusion.dll + ggml<br/>CPU / CUDA 12.x"]

  CORE -- "LingoFuse IPC<br/>App=ZSD / generate" --> W0
  CORE -- "LingoFuse IPC" --> W1
  CORE -- "LingoFuse IPC" --> W2
  MCP -- "LingoFuse IPC<br/>list_models / generate" --> W0
  MCP -- "zShell / TShellRunner<br/>download_models.py" --> PY
  DL -- "zShell / TShellRunner 启停与日志回收" --> PY
  PY -- "HTTPS" --> MS
  W0 --> GPU
  W1 --> GPU
  W2 --> GPU
```

## 关键约定

- **主进程唯一控制面**：`TzSDStudioForm` 持有 `TZSDCore`；池重建、任务派发、取消/重试、模型下载启停与退出回收都在主进程完成；退出时 `FCore.StopAll` 终止全部由它拉起的推理与下载子进程，不留孤儿。
- **角色显式传入**：每个推理槽启动参数为 `--backend <cpu|gpu|auto> --endpoint ipc:zsd[.N] --app ZSD --models <root>`，服务是纯执行单元，不持有调度状态。
- **进程间通信只走 LingoFuse**：每个工作线程各自建立 `TZSDClient` 连接对应 endpoint 调用 `generate` / `list_models`，不使用私有管道或 HTTP 平行协议。
- **zShell 管理子进程**：推理服务由 `TZSDServiceManager`（`TShellRunner` + 探活）拉起；模型下载由 `TZSDCore.StartDownload` 通过 `TShellRunner` 以 `python scripts\download_models.py --dest <ModelsRoot> --models <id> --source modelscope` 执行，stdout/stderr 行进队列后由 UI 定时器抽取到「下载日志」，退出码决定是否刷新模型目录。
- **GPU / CPU 两套变体**：`deploy\gpu\zsd_lf_service.exe`（CUDA）与 `deploy\cpu\zsd_lf_service.exe`（CPU-only）分别产出；`--backend gpu` 只选 GPU 变体，`--backend cpu` 只选 CPU 变体（CPU 变体收到 GPU 请求会以退出码 7 拒绝）。
- **多任务并行**：并行工作进程数可选 1–4；`ConfigurePool(N, Backend)` 为每个槽分配独立 endpoint 并启动一组工作线程。GPU 2 槽实测两条任务分别由 worker 1 / worker 2 完成（seed 42 / 43）；CPU 1 槽时两条任务顺序复用 worker 1。
- **模型切换与下载**：`list_models` 返回全量目录 70 个模型家族 / 142 个文件（约 662 GiB），每条带 `installed`、`kind`、`runnable` 与 `files` 实时校验结果；本地没有权重也全部列出。服务启动前由 Service Manager 把 `model_packages\*.json` 播种到 `<models_root>\_zsd_packages`，服务端同时补充扫描 exe 旁 / 上级目录与工作目录的 `model_packages\`。界面按 `installed` 显示「已就绪 / 未下载」，选中缺失模型即可调用下载子进程从 ModelScope 三批仓库拉取（Batch3 中性远端名，失败自动回退 hf-mirror 并校验 SHA-256）。切换模型会带出该包默认尺寸、步数、CFG、采样器与调度器。
- **后期编辑**：`demos/zSDStudio2/zsd2.raster.pas` 基于 Z 系光栅核心 `Z.MemoryRaster`（`TMRaster`）实现非破坏式影调（亮度 / 对比度 / 饱和度 / 柔化盒式模糊 / 暗角 / 黑白）、90° 旋转、水平 / 垂直翻转、预设风格（自然提亮、电影对比、暖调柔和、清冷通透）与 PNG/JPG 导出。编辑结果另存为副本，不覆盖生成原图；用户也可以用任何外部工具编辑 `output\` 目录中的原图。
- **MCP 网关**：`zsd_mcp.exe` 复用 `TZSDServiceManager` / `TZSDClient` 连接同一套服务，把能力以 6 个 MCP 工具暴露给 Z-AgentHub 或其他标准 MCP 客户端；详见 `docs/mcp-api.md`。

## 文件分工（v2）

- `demos/zSDStudio2/zsd2.studio.lfm/.pas`：主窗体（设计文件 + 代码成对），创作 / 任务队列 / 模型中心 三页 + 顶栏状态 + 底栏。
- `demos/zSDStudio2/zsd2.editor.lfm/.pas`：后期编辑窗体，滑杆、变换、快捷风格、预览与导出。
- `demos/zSDStudio2/zsd2.core.pas`：主进程控制面 `TZSDCore`，工作池、任务队列、工作线程、下载子进程。
- `demos/zSDStudio2/zsd2.raster.pas`：后期算法与 LCL 位图桥接。
- `demos/zSDStudio2/zsd2.theme.pas`：现代浅色主题 token 与控件样式助手。
- `demos/zSDStudio2/zSDStudio.lpr/.lpi`：工程入口（含 Windows 视觉样式清单 `zSDStudio.manifest`）。
- `demos/zSDMCP/zsd_mcp.lpr/.lpi`：独立 MCP 网关控制台工程。
- `demos/zSDStudio/`：v1 单服务版本，保留作历史对照。

## 自检入口

```powershell
.\deploy\zSDStudio.exe --auto --backend=gpu --workers=2 --model=sd-turbo --steps=1 --seed=42
.\deploy\zSDStudio.exe --auto --backend=cpu --workers=1 --model=sd-turbo --steps=1 --seed=7 --outdir .\deploy\output_cpu
```

`--auto` 流程：等工作池就绪 → 刷新模型列表 → 提交 2 个任务并验证由不同或相同 worker 完成 → 首张结果进入后期编辑（套用「电影对比」并导出 `zSDStudio_edit_film.png`）→ 用 `PrintWindow` 只截取各窗体生成 `zSDStudio_{main,jobs,models,editor}.png` → 写 `zSDStudio_last.json` / `zSDStudio_run.log` → 正常关闭并回收子进程。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成：`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。