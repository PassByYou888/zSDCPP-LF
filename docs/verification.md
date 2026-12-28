# 验证记录（verification）

## 构建验证

- C++ 服务：GPU 与 CPU 两变体均由 CMake（VS2022 x64 Release）构建通过，产物分别位于 `deploy\gpu\zsd_lf_service.exe` 与 `deploy\cpu\zsd_lf_service.exe`。
- Pascal 工程：`pmmake pmmake.pms --build --mode=Release --rebuild` 结果 `projects=3 dproj=0 lpi=3 failed=0 warnings=0`，`builds=3 buildfailed=0`（zSDStudio2 / zSDStudioLegacy / zSDMCP）。
- 一键脚本：`scripts\build.ps1 -What pascal` 可构建 CLI、v2 GUI 与 MCP 网关；`scripts\build.ps1 -What all` 覆盖两变体与 Pascal 工具。
- 构建脚本已脱敏：工具链与运行库位置通过环境变量传入，不硬编码机器路径。

## 功能验证

- GPU `info`：`variant=gpu backend=cuda device=cuda:0 sd_version=sd.cpp-9496c7b`。
- GPU 生成：sd-turbo 512×512、steps=1、cfg=1.0、seed=42，模型已加载时服务端 1803 ms、客户端往返 1922 ms，PNG 约 578 KB。
- CPU 生成：同参数服务端约 13.9 s，PNG 约 578 KB；256×256 约 15.0 s。
- CPU 变体越权请求：`--backend gpu` 直接拒绝并返回退出码 7。
- 桌面工作台 `--auto`（v2）：GPU 2 工作槽两条任务分别由 worker 1 / worker 2 完成，后期编辑套用「电影对比」并导出 `zSDStudio_edit_film.png`，同时用 PrintWindow 仅截取主窗体、任务队列、模型中心、后期编辑四个窗体；退出时回收推理子进程。
- 模型下载：`download_models.py --list`、`--check`、`--models sd-turbo` 在已有模型根上校验通过；`--source huggingface` 与 `--source hf` 等价。

## MCP 端到端验证

- 测试脚本：`scripts\test-mcp-agenthub.ps1`。
- GPU 后端：26/26 PASS，退出码 0。
- CPU 后端：26/26 PASS，退出码 0。
- 覆盖项：`/health`、缺失与错误 Bearer token 返回 401、`initialize`、`notifications/initialized` 返回 202、`tools/list` 返回 6 个工具、错误 JSON 返回 -32700、`zsd_status` / `zsd_info` / `zsd_list_models` / `zsd_generate`（384×384 steps=1 seed=42 真实出图）/ `zsd_img2img`（以上一步输出图做 strength 0.6 重绘）/ `zsd_download_model`（sd-turbo 已存在校验 exit 0）/ 无效模型返回 isError、未知工具、缺少 prompt 返回 bad_request、stdio 3 条纯 JSON-RPC 输出、Z-AgentHub `/api/health`、Hub `/api/tools` 6 个 `mcp__zsd__*` 工具、Hub `/mcp` 的 initialize / tools/list / status / generate 真实出图。
- 测试使用独立 endpoint 与临时输出目录，不干扰已运行的 `ipc:zsd` 服务；临时目录测试后清理。

## 门禁与合规

- 隐私脱敏：使用知识库提供的提交隐私检查脚本对仓库扫描，结果 0 违规（构建产物、部署目录与 `source-data` 不纳入版本控制）。
- 文档排版：使用知识库提供的 Markdown 排版检查脚本扫描，结果 0 违规（无长表格、无 Tab 文本制图、无超长单元格）。
- 编码：文本文件统一 UTF-8（无 BOM），换行 CRLF；`git diff --check` 通过。
- UI 规范：全部界面为 `.lfm` + `.pas` 成对，无纯代码拼 UI；控件登记见 `docs/UI_DESIGN.md`；正文不小于 12pt。

## 跨平台与环境边界

- 已实测：Windows 11 x64 + MSVC 2022 + FPC 3.2.2 + Lazarus 4.x；GPU 环境（NVIDIA CUDA 12.x）与 CPU 环境（32 线程）均完成真实出图验证。
- 未实测：Linux / macOS（源码含 FPC 条件编译与 POSIX socket 分支，但未在目标平台编译或运行）；除 sd-turbo 外的 8 个模型包仅完成权重就绪校验，未逐一出图；Gitee / GitHub / zpascal.net 的发布与 CodeBuild 结果以发布后回读为准。

## 复现命令

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What all
pmmake pmmake.pms --build --mode=Release --rebuild
powershell -ExecutionPolicy Bypass -File scripts\run_demo.ps1 -Backend gpu -Models .\models
powershell -ExecutionPolicy Bypass -File scripts\test-mcp-agenthub.ps1 -Backend gpu -ModelsRoot .\models
powershell -ExecutionPolicy Bypass -File scripts\test-mcp-agenthub.ps1 -Backend cpu -ModelsRoot .\models -SkipHub
```

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成：`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。

## 2.1.2 更新（全量模型目录与下载）

- 模型目录扩展到 70 个家族 / 142 个文件（约 662.27 GiB）；生成器、下载器与三变体服务重编通过。
- 空模型根验证：安装版 `zsd.exe models`（环境变量 `ZSDCPP_MODELS` 指向空目录）返回 `models=70`，70 条均为 `not-downloaded`，并在 `<models_root>\_zsd_packages` 播种 70 份描述；`zsd.exe gen --model sd-turbo` 返回 `model_not_downloaded`（exit 2）。
- 下载验证（仓库脚本）：`--list` 列出 70 包；`moss-nsfw-uncensored-lora` 在 Batch3 ModelScope 直链 404 后自动回退 hf-mirror 下载 2 个文件并 SHA-256 通过；`esrgan` 从 Batch1 ModelScope 直链下载 2 个文件并 SHA-256 通过。
- 下载验证（安装版）：静默安装 `zSDStudio-Setup-2.1.2-CPU.exe` 到临时目录，核验内嵌 Python 3.14.7、`python\python.exe` 与 70 个 `model_packages` 就位；用安装版 `python.exe scripts\download_models.py --dest <empty> --models esrgan --source modelscope` 实测 2 个文件下载并 SHA-256 通过（6 s）。
- 打包修复：修正 `build_installer.ps1` 在 stage 中未先创建 `python` 目录导致内嵌 Python 被错拷为单文件的问题，并加入 `python\python.exe` 存在性硬校验；三套 2.1.2 Setup 重新生成（CPU / Vulkan / CUDA，大小与 SHA-256 见发布附件说明），均含 70 个模型描述且不含权重；CPU Setup 静默复装验证 `python\python.exe` 与 70 个包目录就位。
- Studio 自动演示（2026-12-28 03:31，CUDA，1 worker，模型根只含 sd-turbo）：模型中心显示 `models_count=70`，sd-turbo 就绪、其余显示「未下载」且「下载 / 补全模型」按钮可见；两条任务完成（12469 ms / 15907 ms）；后期编辑 film 导出 538,538 B；主窗 / 任务队列 / 模型中心 / 后期编辑截图已同步 `docs\screenshots\`。

- 2.1.2 最新截图（主工作台 / 任务队列 / 模型中心 / 后期编辑 / 后期成片）已同步到 `docs/screenshots/`，并已推送 zpascal.net 图库；GitHub 与 Gitee 的 `main` 分支均可读取对应截图文件。

## 2.1.3 更新（模型分类搜索与多任务后台下载）

- 编译验证：`lazbuild.exe -B demos\zSDStudio2\zSDStudio.lpi` 通过，产出 `deploy\zSDStudio.exe`（14,524,928 B，2026-12-28 包含 `PollDownloads` 非阻塞回收与演示截图能力）。
- 筛选 / 搜索验证：`--auto` 自动演示中把分类设为「视频生成」、搜索设为 `wan`，`filter_video_wan_count=5`（`display 5 / 70`），截图 `docs\screenshots\zSDStudio_models_filter.png`；默认全部类型显示 70 / 70，类型列「图像生成 / 编辑」完整显示。
- 并发后台下载核心实测：独立控制台自测程序调用 `TZSDCore`，同时启动 `esrgan`（33.52 MB）与 `moss-nsfw-uncensored-lora`（141.84 MB）两个下载任务；重复启动同一模型被拒绝；进度随输出实时更新，两个任务最终均为 `done 100% exit=0`；二次运行验证 `.part` 断点续传完成；`PollDownloads` 轮询负责非阻塞回收子进程并触发完成状态。日志保存在本机临时目录（未入库）。
- 跨进程锁验证：3 个 Python 进程同时对同一目标文件调用 `download_models.py` 的 `file_lock`，执行记录严格为 `start/end/start/end/start/end`，无重叠；锁文件位于系统临时目录 `zsd_download_locks`，模型目录无 `.lock` 残留。
- UI 演示截图：`--auto-ui --models=<空权重模型根> --auto-downloads=esrgan,moss-nsfw-uncensored-lora` 在模型中心捕获「后台下载任务（2 运行 / 2 总计）」，esrgan 6% 与 moss 0% 同时运行并显示所选任务日志，截图 `docs/screenshots/zSDStudio_models_downloads.png`；随后再次运行 `--auto` 恢复主工作台 / 任务队列 / 模型中心 / 后期编辑截图。
- 2.1.3 最新截图（主工作台 / 任务队列 / 模型中心 / 分类搜索 / 并发下载任务 / 后期编辑 / 后期成片）已同步到 `docs/screenshots/`。
