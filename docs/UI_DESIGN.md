# zSD Studio 2.0 UI 设计说明

依据 Z 系 LCL 标准与工具产品设计工艺：**先设计文件、后代码；`.lfm` 与同名 `.pas` 成对；禁止在代码里凭空创建控件拼界面**。完整产品与设计系统说明见 `docs/PRODUCT.md` 与 `docs/DESIGN.md`。

## 设计目标

- 浅色为主：应用底色 `#F5F7FB`、卡片/表面 `#FFFFFF`、侧栏与画布 `#EEF2F7`、输入区填充 `#F3F6F9`、分隔线 `#DDE3EC`。
- 强调色 `#2563EB`（文字强调/主操作），成功 `#16A34A`，警示 `#D97706`，危险 `#DC2626`，正文 `#1F2937`，次级文字 `#64748B`。
- 字体 `Microsoft YaHei UI`：品牌 `-23` 粗体，页面标题 `-19` 粗体，卡片标题 `-17` / `-14` 粗体，正文 `-13`（不低于 12pt），说明文字 `-13` 灰色。
- 现代视觉：应用内嵌 Windows 视觉样式清单（Common-Controls 6.0 + DPI aware）；输入类控件为无边框填充式（Memo / Edit / Grid 去边框，ComboBox 细边框）；卡片靠底色与留白区分层级，不使用 3D 凸起边框。

## 主窗体 TzSDStudioForm（1380×880，最小 1180×760）

用途：日常出图、排队、模型管理的主工作台。

- **顶栏**：品牌「zSD Studio」+ 副标题；右侧实时状态（`● 服务就绪 · GPU · 工作进程 2/2 在线`，运行中追加 `推理中 N`）与「刷新状态」。
- **左侧导航（宽 208）**：「创作 / 任务队列 / 模型中心 / 后期编辑」四个入口，当前页加粗并使用强调色文字；底部显示「主进程统一调度：LingoFuse IPC 通信，zShell 管理推理与下载子进程」与版本号。
- **创作页**：左侧白卡片为表单（提示词、负向词、模型下拉 +「模型管理」快捷入口、宽/高/步数/CFG/种子、采样器/调度器、输出目录 + 浏览、开始生成 / 重置参数、并行工作进程数 1–4 与说明）；右侧为预览卡（生成图等比居中预览、元信息行、后期编辑、打开输出目录）。点击路径：启动 → 创作页填提示词 → 选模型 → 「开始生成」→ 右侧出现结果 → 点「后期编辑」进入编辑窗。
- **任务队列页**：左侧表格（# / 状态 / 模型 / 提示词 / 尺寸 / 用时 / 输出文件，行高 34，整行选择）；右侧预览 + 详情（参数、采样、耗时、执行槽 worker N、后端/设备、输出路径）+ 操作按钮（后期编辑所选图片 / 重试 / 取消排队 / 删除任务 / 清除已完成）。点击路径：左侧导航「任务队列」→ 点某行看详情 → 双击或点「后期编辑所选图片」→ 失败/取消任务点「重试」→ 排队中任务点「取消排队」。
- **模型中心页**：左侧全量 70 个模型家族 / 142 个文件目录表格（状态 / 模型 ID / 类型 / 说明；状态由服务按包 `files` 清单实时校验得出「已就绪 / 未下载」，本地无模型也会完整列出并可下载）。表格上方为筛选栏：分类下拉（全部类型 / 图像生成 / 编辑 / 视频生成 / 超分 / 放大 / LoRA 适配 / 共享组件 / TAESD 预览）、关键词搜索框（模型 ID / 名称 / 关键词，空格分词全匹配，实时筛选）、清空按钮与「显示 N / 70 个模型」计数。右侧详情、设为当前模型（仅图像生成类）、加入后台下载、刷新列表、打开模型目录；下方为后台下载任务列表（多个模型可同时下载，最多 4 个并发）与所选任务进度条、清理已完成按钮、实时滚动下载日志。点击路径：左侧导航「模型中心」→ 选择分类或输入关键词筛选 → 选任意模型（缺失模型显示「未下载」）→ 点击「加入后台下载」启动后台下载，可在下载任务列表切换查看每个任务的进度与日志；完成后自动刷新为「已就绪」。或点「设为当前模型」自动回到创作页并带出默认参数。
- **状态栏**：显示工作空间/模型目录或最近一次操作结果。

## 后期编辑窗 TzSDEditForm（1280×820，最小 1120×720）

用途：对生成图做轻量后期再导出（基于 Z 系光栅核心 `Z.MemoryRaster`），原图不被覆盖。

- **顶栏**：标题「后期编辑工作台 · Z-Raster」、当前文件路径、按钮：打开图片… / 重置 / 保存副本 / 另存为… / 关闭。
- **左栏（宽 300）**：影调滑杆（亮度、对比度、饱和度 -100..100；柔化模糊半径 0–6；暗角 0–100）、黑白（灰度）开关；变换 2×2（左转 90°、右转 90°、水平翻转、垂直翻转）；快捷风格 2×2（自然提亮、电影对比、暖调柔和、清冷通透）；使用提示与尺寸/状态行。
- **主画布**：当前效果等比居中预览（实时响应滑杆、预设与变换）。
- 点击路径：生成结果 → 「后期编辑」→ 拖滑杆或点预设/旋转 → 「保存副本」在同目录生成 `*_edit.png`，或「另存为…」选择新文件名与 PNG/JPG 格式。

## 控件使用登记

均为 LCL 标准控件：`TForm / TPanel / TLabel / TButton / TMemo / TEdit / TComboBox / TCheckBox / TTrackBar / TImage / TStringGrid / TProgressBar / TStatusBar / TTimer / TOpenDialog / TSaveDialog / TSelectDirectoryDialog`。窗体设计集中在 `zsd2.studio.lfm` 与 `zsd2.editor.lfm`，运行时仅通过 `zsd2.theme.pas` 设置字体、配色与扁平外观，不新增或移动控件。

## 验证截图

`docs/screenshots/zSDStudio_main.png`、`zSDStudio_jobs.png`、`zSDStudio_models.png`、`zSDStudio_models_filter.png`、`zSDStudio_models_downloads.png`、`zSDStudio_editor.png`、`zSDStudio_edit_film.png`（`--auto` 自检生成，`PrintWindow` 仅截目标窗体自身内容；`models_filter.png` 为分类 + 搜索演示，`models_downloads.png` 为 `--auto-ui --auto-downloads=...` 并发后台下载演示）。截图中的演示目录为通用路径，不含用户名与本机私有路径。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成：`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,models_filter,models_downloads,editor,edit_film}.png`。

## 2.1.3 更新（模型分类搜索与多任务后台下载）

- 模型中心新增分类筛选与关键词搜索：分类覆盖全部类型 / 图像生成 / 编辑 / 视频生成 / 超分 / 放大 / LoRA 适配 / 共享组件 / TAESD 预览；搜索支持模型 ID、名称、家族、说明与别名，空格分词后逐词全匹配，输入即实时筛选，右侧显示「显示 N / 70 个模型」。真实演示截图为视频生成分类 + 关键词 `wan`，命中 5 / 70 个模型。
- 下载由单任务阻塞改为后台多任务：`TZSDCore` 维护下载任务列表（最多同时 4 个模型并发），每个任务独立子进程、独立日志与进度解析；同一模型重复启动会被拒绝；可在任务列表点击切换查看任一任务的进度条与日志，完成后自动刷新模型列表与状态，也支持一键清理已完成记录。
- 下载脚本新增跨进程文件锁（锁文件放在系统临时目录，不在模型目录留垃圾），避免多个模型并发下载同一共享文件（如 `shared/ae.safetensors`）时互相覆盖；`seed_catalog` 改为临时文件 + 原子替换写入。已实测两个模型同时后台下载、断点续传、完成状态与跨进程锁串行化。
- 表格列宽微调：状态 92 / 模型 ID 186 / 类型 126 / 说明 364，类型列完整显示「图像生成 / 编辑」不再截断。