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