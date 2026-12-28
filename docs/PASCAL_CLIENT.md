# Pascal 客户端库、CLI、桌面工作台与 MCP 网关

## 单元总览（clients/pascal/）

- `zSDCPP.Types.pas`：枚举（后端、模式）与记录 `TZSDServiceConfig`、`TZSDGenerateRequest`、`TZSDImageInfo`、`TZSDGenerateResult`、`TZSDModelInfo`、`TZSDInfo`；常量 `ZSD_APP='ZSD'`、`ZSD_DEFAULT_ENDPOINT='ipc:zsd'` 与默认超时。
- `zSDCPP.Json.pas`：极简 JSON 解析 `ZSDParseText`、`ZSDJsonBytes`、`ZSDGetS/F/I/I64` 等。
- `zSDCPP.Protocol.pas`：`ZSDBuildGenerateRequest`、`ZSDParseGenerate`（解析 `data`，`wall_ms` 回退 `elapsed_ms`）、`ZSDParseInfo/Models`。
- `zSDCPP.Client.pas`：`TZSDClient`，提供 `Connect/Disconnect/CheckApi/CallBytes/CallApi/Info/Status/Models/Generate`。
- `zSDCPP.Service.Manager.pas`：`TZSDServiceManager`，`EnsureRunning/ProbeAlive/StopService/StartedByUs`，按配置选 `deploy\gpu` 或 `deploy\cpu` 变体拉起服务并等待 endpoint 就绪。
- `zSDCPP.MCP.pas`：标准 MCP 网关核心与 Streamable HTTP / stdio 服务（详见 `docs/mcp-api.md`）。
- `lingofuse_import.pas` / `lingofuse_helper.pas`：LingoFuse 动态加载与调用封装。
- `cli/zsd_cli.pas`：CLI 实现，编译产物 `deploy\zsd.exe`。

LingoFuse 调用约定：

- `LF_CreateApp` → `LF_PrepareClient(endpoint, appHnd)`；`LF_Set_Opt_Wait_Connection_ReadyOk(False)` 时 `PrepareDone` 立即返回。
- 异步就绪下，`TZSDClient.CallBytes` 在 `LF_CallApp` 前先 `LF.Sync` + `LF.CheckApi(FServiceApp, Api)` 守卫，避免请求在 API 未发布时被服务端丢弃。
- `Disconnect` 顺序为 `LF.ExitMainThread` 再 `LF.Shutdown`，不可颠倒。
- `ZSD_WARM_RETRIES=48` 用于首次连接后等待 API 就绪；`ServicePresent` 在 `--no-start` 下放宽到 8000 ms。

## CLI：deploy\zsd.exe

用法：`zsd.exe <命令> [--选项 值 ...]`，选项可用 `--opt val` 或 `--opt=val`。

- `info`：显示服务 / 后端 / 设备 / 模型数；选项 `--no-start`、`--json <file>`、`--endpoint <ipc:zsd>`、`--timeout <ms>`。
- `models`：列出已部署模型包与可用性；选项同上。
- `status`：存活与忙碌状态；选项同上。
- `gen`：文生图 / 图生图；选项 `--prompt`、`--negative`、`--model`、`--width`、`--height`、`--steps`、`--cfg`、`--seed`、`--sampler`、`--scheduler`、`--init-image`、`--mask-image`、`--out-dir`、`--filename`、`--json <file>`、`--no-start`、`--timeout`。
- `raw <api> [json]`：直接调用任意 API，如 `raw shutdown`；选项 `--json <file>`、`--no-start`。
- `api-health` / `api-gen` / `api-status` / `api-wait` / `api-cancel` / `api-image` / `api-shutdown`：走 Studio 内置异步 HTTP API（默认 `http://127.0.0.1:8795`，`--api-url` / `--api-token` 可改）。`api-gen` 默认异步返回任务 ID；加 `--wait` 客户端轮询至终态；`--timeout` 单位为秒，`0` 表示无限等待；`--count` 一次多张；`--callback-url` / `--callback-token` 订阅完成回调；`--out-dir` 时保存图片；`--job-timeout` 设置任务执行超时秒数（0 不限）。详见 `docs/ASYNC_HTTP_API.md`。
- `help` / `--help`：用法。

退出码：0 成功；2 参数错误；3 连接 / 服务未就绪或 API 错误；4 生成失败 / 无结果。

典型用法：

```powershell
.\deploy\zsd.exe info
.\deploy\zsd.exe models
.\deploy\zsd.exe gen --prompt "a red apple on a wooden table, studio photo" --model sd-turbo --width 512 --height 512 --steps 1 --cfg 1.0 --seed 42 --json out.json
.\deploy\zsd.exe raw info --no-start
```

环境变量：`ZSDCPP_MODELS`（模型根，传给自动拉起的服务）、`ZSDCPP_OUTPUT`（输出目录）、`ZSDCPP_BACKEND`（`gpu` / `cpu` / `auto`）、`ZSDCPP_PYTHON`（模型下载使用的 Python）。CLI 默认 `backend=auto`，自动拉起时优先 `deploy\gpu\zsd_lf_service.exe`，不存在时回退 `deploy\cpu`；要用 CPU 变体可先 `powershell -File scripts\start_service.ps1 -Backend cpu -Models .\models`，再用 `--no-start` 连接，或设置 `ZSDCPP_BACKEND=cpu`。

## 桌面工作台：demos\zSDStudio2 → deploy\zSDStudio.exe

**用途**：日常出图、多任务排队、模型切换与下载、后期编辑的主工作台，支持 `--auto` 无人值守自检。界面为现代浅色风格，全部窗体由 `.lfm` + `.pas` 成对实现，正文不小于 12pt。

- 主窗体：`zsd2.studio.lfm/.pas`（1380×880，最小 1180×760），左侧导航为「创作 / 任务队列 / 模型中心 / 后期编辑」，右侧内容区随页面切换，顶栏显示服务就绪、后端与在线工作进程数。
- 后期编辑窗体：`zsd2.editor.lfm/.pas`（1280×820，最小 1120×720），滑杆、变换、风格预设与实时预览。
- 主进程控制面：`zsd2.core.pas` 的 `TZSDCore`，负责工作进程池、任务队列、工作线程与下载子进程。
- 内置异步 HTTP API：`zsd2.api.pas` 的 `TZSDJobApiServer`，随 Studio 启动监听 `127.0.0.1:8795`（`--api-host`、`--api-port`、`--api-token`、`--api-only`、`--api-allow-shutdown`、`--no-api` 或 `ZSDCPP_API_*` 环境变量配置）。API 提交的任务进入 `TZSDCore` 队列并显示在任务列表；支持完成回调（notify，图片 base64 直接推送）、等待型、轮询型与多图。接口与 CLI 示例见 `docs/ASYNC_HTTP_API.md`。
- 主题与栅格：`zsd2.theme.pas` 现代浅色 token 与样式；`zsd2.raster.pas` 基于 `Z.MemoryRaster` 的后期算法与 LCL 位图桥接。
- 历史 v1：`demos\zSDStudio\zSDStudioForm.lfm/.pas`，保留作对照，pmmake 输出到 `deploy\legacy\zSDStudio.exe`。

**人工点击路径**：

1. 启动 `deploy\zSDStudio.exe`，顶栏应显示「服务就绪 · GPU / CPU · 工作进程 N/N 在线」。
2. 「创作」页填提示词，选模型（或点「模型管理」跳转模型中心），按需调整宽高、步数、CFG、种子、采样器与并行工作进程数，点「开始生成」。
3. 右侧出现结果预览与元信息；点「后期编辑」打开编辑窗，拖滑杆或点预设，点「保存副本」或「另存为…」导出 PNG/JPG。
4. 「任务队列」页查看全部任务状态、耗时、执行槽与输出路径，可重试、取消排队、删除任务或清除已完成。
5. 「模型中心」页查看 9 个模型的就绪状态；点「设为当前模型」回到创作页并带出默认参数；点「下载 / 补全模型」以子进程下载并刷新状态。

**命令行（`--auto` 自检）**：`zSDStudio.exe --auto --backend=gpu|auto|cpu --workers=N --model=sd-turbo --prompt=... --width=512 --height=512 --steps=1 --cfg=1.0 --seed=42 --outdir=<dir> [--filename=...]`。自检流程：等工作池就绪 → 刷新模型 → 提交两条任务验证工作槽 → 首张结果进入后期编辑套用「电影对比」并导出 `zSDStudio_edit_film.png` → 用 `PrintWindow` 仅抓取各窗体生成 `zSDStudio_{main,jobs,models,editor}.png` → 写 `zSDStudio_last.json` / `zSDStudio_run.log` → 正常关闭并回收子进程。

## MCP 网关：demos\zSDMCP → deploy\zsd_mcp.exe

`zsd_mcp.exe` 把同一套服务能力暴露为标准 MCP 工具（`zsd_status`、`zsd_info`、`zsd_list_models`、`zsd_generate`、`zsd_img2img`、`zsd_download_model`），支持 stdio 与 Streamable HTTP，默认联调 Z-AgentHub，也可接入其他标准 MCP 客户端。参数、鉴权、错误码与配置示例见 `docs/mcp-api.md`。

## 踩坑记录

1. 缺 `{$R *.lfm}` 会 `EResNotFound`；窗体全局变量不要与 unit 同名。
2. `--auto` 阶段变量必须从 0 开始并防重入，否则自检会跳过生成后直接退出。
3. `lazbuild` 增量不会重嵌 `.lfm`，改窗体后要全量重建或 touch `.pas`。
4. `wall_ms=0` 的根因是 FPC `QWord→Double` 得到 NaN，已改为 `Int64` 中转并在协议层回退 `elapsed_ms`。
5. CLI 曾用 `Halt` 跳过清理导致进程挂起，改为返回退出码后自然结束。
6. 控制台程序 stdout 会被 LingoFuse 启动日志污染，已默认静默，保证 MCP stdio 输出只有 JSON-RPC 行。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 现可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成：`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 下载模型；工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制；自检达到 `2/2 就绪 · 2 在线`，两条任务分别在 worker 1 / worker 2 完成。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。