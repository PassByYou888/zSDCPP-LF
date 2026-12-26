# MCP API 接入说明（zsd_mcp.exe）

`zsd_mcp.exe` 是 zSDCPP-LF 的标准 MCP 网关：复用 `TZSDServiceManager` / `TZSDClient` 通过 LingoFuse 连接本地推理服务，把出图能力以标准 MCP tools 暴露给 Z-AgentHub、LM Studio、Claude Desktop 或其他 MCP 客户端。

## 启动方式

```powershell
# stdio 传输（每行一条 JSON-RPC，stdout 只输出纯 JSON，诊断信息写 stderr）
.\deploy\zsd_mcp.exe --stdio --endpoint ipc:zsd --app ZSD --models-root .\models

# Streamable HTTP 传输
.\deploy\zsd_mcp.exe --http 127.0.0.1:19933 --http-path /mcp --token <bearer-token> --models-root .\models --run-ms 0
```

参数：

- `--endpoint <ipc:zsd>`：LingoFuse endpoint；`--app <ZSD>`：LingoFuse App 名。
- `--server-name <name>`：MCP serverInfo 名称，默认 `zsd-mcp`。
- `--models-root <dir>`：模型根，传给 `zsd_download_model` 与自动拉起服务的默认值；缺省读 `ZSDCPP_MODELS`。
- `--base-dir <dir>`：查找 `download_models.py` 的目录，缺省为 exe 所在目录。
- `--python <python.exe>`：下载使用的 Python，缺省读 `ZSDCPP_PYTHON` 或 `python`。
- `--stdio`：标准输入输出传输；`--http <host:port>`：Streamable HTTP 传输。
- `--http-path </mcp>`：HTTP 路径；`--token <token>`：可选 Bearer 鉴权；`--run-ms <ms>`：HTTP 模式运行时长，0 表示一直运行。

## 传输与鉴权

- stdio：每行一个 JSON-RPC 请求；stdout 只输出响应 JSON，诊断与启动日志在 stderr；支持 UTF-8 BOM 去除与空行忽略。
- Streamable HTTP：`POST /mcp` 接收 JSON-RPC；`GET /health` 返回 `{"ok":true,"service":"...","transport":"streamable-http","mcp_path":"/mcp","auth":true,"tools":6,"version":"1.0.0"}`；`OPTIONS` 返回 204；其他方法返回 405。
- 鉴权：启动时指定 `--token` 后，HTTP 请求必须带 `Authorization: Bearer <token>`，缺失或错误返回 401。
- 状态码：通知类消息（`notifications/initialized` 等无 id 的请求）返回 202 且无响应体；错误 JSON 返回 `-32700` 解析错误；未知工具返回 MCP `isError=true`。

## 协议方法

- `initialize`：返回 `protocolVersion`（默认 `2025-06-18`，兼容 `2025-03-26`、`2024-11-05`）、`capabilities`（tools/resources/prompts）、`serverInfo`（name / version `1.0.0`）。
- `ping`：返回空对象。
- `notifications/initialized`：通知，HTTP 返回 202。
- `tools/list`：返回 6 个工具定义与 `inputSchema`。
- `tools/call`：调用指定工具，返回 `content:[{type:"text",text:"<工具 JSON 结果>"}]`，失败时 `isError:true`。
- `resources/list` / `prompts/list`：返回空列表（预留扩展）。

## 工具清单

- `zsd_status`：无参数；经 LingoFuse 调用服务 `status`，返回后端、设备、忙碌标记与请求计数。
- `zsd_info`：无参数；返回版本、后端变体、模型目录摘要、输出目录与 sd.cpp revision。
- `zsd_list_models`：无参数；返回模型包列表与 `present` / `missing` / `defaults` / `aliases`。
- `zsd_generate`：默认文生图；传入 `init_image` 时按图生图执行。必填 `prompt`；可选 `model`、`negative_prompt`、`width`、`height`、`steps`、`cfg_scale`、`seed`、`sampler`、`scheduler`、`clip_skip`、`batch_count`、`strength`、`flow_shift`、`vae_tiling`、`output_dir`、`filename`、`options`（原样透传 sd.cpp 选项）、`timeout_ms`（默认 600000）。返回输出图片路径、seed、耗时与服务元信息。
- `zsd_img2img`：图生图 / 局部重绘；必填 `init_image`；可选 `mask_image`、`prompt`、`strength`（0..1）及其他生成参数。
- `zsd_download_model`：调用 `download_models.py`（zShell `TShellRunner` 子进程）下载或校验模型包。必填 `model`；可选 `dest`（缺省网关的 models-root）、`source`（`modelscope` 默认 / `huggingface`）、`timeout_s`（默认 1800）。模型 id 会做字符白名单校验，日志超长会截断。

错误返回示例：

```json
{"ok":false,"error":{"code":"bad_request","message":"prompt is required"}}
```

未知工具返回 `{"ok":false,"error":{"code":"unknown_tool","message":"unknown tool: ..."}}`，并把 MCP 结果的 `isError` 置为 true。

## Z-AgentHub 接入（默认后台）

在 Z-AgentHub 配置的 `sources.mcp_servers` 中登记一个 HTTP MCP 源：

```json
{
  "id": "zsd",
  "language": "pascal",
  "transport": "http",
  "url": "http://127.0.0.1:19933/mcp",
  "headers": { "Authorization": "Bearer <your-token>" },
  "risk": "execute",
  "timeout_s": 180
}
```

接入后 `/api/tools` 会出现 6 个 `mcp__zsd__*` 工具，Hub 的 `/mcp` 也可直接调用 `initialize`、`tools/list` 与 `tools/call`。端到端验证结果：GPU 后端 26/26 PASS，CPU 后端 26/26 PASS（见 `docs/verification.md`）。

## 其他 MCP 客户端

- 支持 stdio 的客户端：命令填 `deploy\zsd_mcp.exe`，参数填 `--stdio --endpoint ipc:zsd --app ZSD --models-root <dir>`。
- 支持 Streamable HTTP 的客户端：URL 填 `http://127.0.0.1:19933/mcp`，需要时在请求头加 `Authorization: Bearer <token>`。
- 不依赖 Z-AgentHub 私有协议；只要客户端支持标准 MCP JSON-RPC 即可接入。

## 自测

```powershell
powershell -ExecutionPolicy Bypass -File scripts\test-mcp-agenthub.ps1 -Backend gpu -ModelsRoot .\models
powershell -ExecutionPolicy Bypass -File scripts\test-mcp-agenthub.ps1 -Backend cpu -ModelsRoot .\models -SkipHub
```

脚本会启动真实 `zsd_lf_service.exe`（独立 endpoint，避免端口冲突）、真实 `zsd_mcp.exe --http` 与可选的真实 Z-AgentHub，逐项校验 health、鉴权、初始化、工具列表、6 个工具调用、错误 JSON、stdio 纯 JSON、Hub `/api/tools` 与 `/mcp` 调用链。