# zSD Studio 2.0 设计说明（DESIGN）

## 设计原则

- 先讲结果再讲技术：打开即见工作台，三击内完成「填提示词 → 生成 → 看结果」。
- 浅色现代：低对比灰蓝底 + 白卡片 + 单一蓝色强调，信息靠留白、字重和分隔线分层，不用 3D 边框与花哨渐变。
- 原生控件可维护：界面全部由 `.lfm` 设计文件与 `.pas` 成对实现，运行期只套主题样式，不在代码里动态堆控件。
- 状态透明：服务是否就绪、当前后端、在线工作进程数、模型是否就绪、下载进度、任务执行槽都直接可见。
- 失败可恢复：后端不可用、模型缺失、生成失败均给出明确文字并保留任务，可重试或取消，不静默吞错。

## 信息架构

- 主窗体 `TzSDStudioForm`：顶栏（品牌、服务状态、刷新状态）+ 左侧导航（创作 / 任务队列 / 模型中心 / 后期编辑）+ 内容区 + 状态栏。
- 创作页：左侧参数表单卡片，右侧结果预览卡片。
- 任务队列页：左侧任务表格，右侧所选任务预览、详情与操作按钮。
- 模型中心页：左侧模型包表格，右侧详情、当前模型与下载操作、进度条与日志。
- 后期编辑窗体 `TzSDEditForm`：顶栏文件与操作按钮，左侧滑杆/变换/预设，右侧实时预览画布。

## 设计系统 Token

- 背景：应用 `#F5F7FB`，卡片 `#FFFFFF`，侧栏/画布 `#EEF2F7`，输入填充 `#F3F6F9`。
- 文字：正文 `#1F2937`，次级 `#64748B`，强调 `#2563EB`，成功 `#16A34A`，警示 `#D97706`，危险 `#DC2626`。
- 边框与分隔：`#DDE3EC`；输入控件细边框或无边框填充。
- 字体：`Microsoft YaHei UI`；品牌 -23 粗体，页面标题 -19 粗体，卡片标题 -17 / -14 粗体，正文 -13（≥12pt），说明 -13。
- 间距：卡片内边距 16–24，表单行距 8–12，分组之间 16；按钮高度 34–40，主按钮宽 140–180。
- 圆角与阴影：保持系统原生扁平外观，通过底色块与 1px 分隔线区分层级。

## 页面状态清单

- 服务状态：启动中（灰色探测中）/ 服务就绪（绿色 + 后端 + 工作进程 x/y 在线）/ 推理中（追加运行任务数）/ 启动失败（红色提示与日志入口）。
- 创作页：空结果（提示占位说明）/ 生成中（按钮禁用、状态栏提示）/ 成功（预览 + 元信息）/ 失败（状态栏与任务详情显示错误原因，可在任务队列重试）。
- 任务队列：空列表提示、排队中、运行中、已完成、失败、已取消；选中行显示详情，双击进入后期编辑。
- 模型中心：未加载、已就绪、未下载（列出缺失文件）、下载中（进度条 + 日志）、下载失败（日志显示退出码与原因）。
- 后期编辑：未打开图片（提示打开方式）/ 已载入 / 已修改（状态显示调整数量）/ 导出成功或失败提示。

## 关键交互

- 主任务路径：创作页填提示词 → 选模型（模型下拉或模型中心「设为当前模型」）→ 「开始生成」→ 预览 → 「后期编辑」→ 「保存副本」。
- 快捷键与焦点：表单控件 Tab 顺序自上而下；主要按钮可通过默认焦点触发；对话框使用系统原生 `TOpenDialog` / `TSaveDialog` / `TSelectDirectoryDialog`。
- 错误恢复：生成失败任务保留在队列，提供「重试」；取消只对排队中任务生效，运行中任务完成后才释放工作槽。
- 下载隔离：模型下载在独立子进程中运行，可查看日志，完成后自动刷新模型就绪状态；关闭主窗体时统一回收推理与下载子进程。

## 进程与通信设计

- 主进程唯一控制面：UI、任务队列、工作池、下载管理、生命周期与日志均在主进程。
- 推理子进程：每个工作槽一个 `zsd_lf_service.exe`，使用独立 endpoint（`ipc:zsd`、`ipc:zsd.1`、`ipc:zsd.2`…），只负责执行生成，不保存调度状态；通信一律 LingoFuse。
- 下载子进程：由 zShell `TShellRunner` 以 `python download_models.py ...` 执行，回收 stdout/stderr 与退出码。
- MCP 网关：独立控制台进程 `zsd_mcp.exe`，复用同一套服务管理器与客户端，以标准 MCP 协议对外；默认接入 Z-AgentHub，也兼容其他 MCP 客户端。

## 可访问性与可维护性

- 正文不小于 12pt，关键状态不只靠颜色表达（同时有文字说明）。
- 控件全部为 LCL 标准控件并登记在 `docs/UI_DESIGN.md`；新增控件先在控件台账登记。
- 视觉验收截图由 `--auto` 自检通过 PrintWindow 仅截目标窗体生成，存放于 `docs/screenshots/`。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.2` 生成：`zSDStudio-Setup-2.1.2-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。