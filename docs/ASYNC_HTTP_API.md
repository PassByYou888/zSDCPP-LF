# 异步 HTTP 图像生成 API（zSDStudio）

`zSDStudio.exe` 内置一个面向外部程序 / LLM / Agent 的异步 HTTP API：提交生成请求后**立即返回任务**，任务进入 Studio 的任务队列并由工作进程池执行；完成后可以通过**回调通知（notify）**把图片数据直接推给调用方，也可以由调用方用**等待 / 轮询**接口取回结果。API 提交的任务会同步出现在 Studio 的任务列表里，和界面手动提交的任务走同一套队列与调度。

这套 HTTP API 与 `zsd_lf_service.exe` 的 LingoFuse Passthrough API（见 `API.md`）是两层能力：LingoFuse API 是底层同步 IPC，本页的 HTTP API 是 Studio 主进程对外提供的异步任务控制面。

## 启动与配置

默认只要启动 `zSDStudio.exe` 就会监听 `127.0.0.1:8795`（普通界面模式同样启用）。常用参数：

- `--api-host HOST` / 环境变量 `ZSDCPP_API_HOST`：监听地址，默认 `127.0.0.1`；设为 `0.0.0.0` 可供局域网访问。
- `--api-port N` / 环境变量 `ZSDCPP_API_PORT`：监听端口，默认 `8795`。
- `--api-token TOKEN` / 环境变量 `ZSDCPP_API_TOKEN`：默认空（不鉴权）；设置后 `/v1/*` 需要 `Authorization: Bearer TOKEN` 或 `X-API-Key: TOKEN`，`/health` 始终开放。
- `--api-only`：不显示主窗体，作为后台 API 服务运行；此时允许 `POST /v1/shutdown`。
- `--api-allow-shutdown`：普通界面模式下也允许受控关闭接口。
- `--no-api` / 环境变量 `ZSDCPP_API_DISABLED=1`：不启动 HTTP API。

示例：

```powershell
.\deploy\zSDStudio.exe --api-only --backend=cuda --workers=2 --models .\models --api-port 8795 --api-token change-me
```

普通界面启动时，顶栏会显示 `· API 127.0.0.1:8795`，表示接口已接入；启动失败会在顶栏和状态栏给出原因。

## 交互模型

1. **异步提交**：`POST /v1/jobs` 把任务放入队列后立即返回 `202 Accepted` 与任务 ID。
2. **通知型（推荐给 LLM / 其他程序）**：提交时带 `callback_url`，任务到达终态后 Studio 主动 `POST` 一份 JSON 到回调地址，里面直接带每张图片的 `base64` 与 `data_url`，调用方不需要再轮询或下载。
3. **等待型**：提交时带 `"wait": true`（或稍后调用 `GET /v1/jobs/{id}/wait?timeout_seconds=N`），服务端保持请求直到任务结束或达到调用方指定的超时；`timeout_seconds=0` 表示无限等待。
4. **轮询型**：用 `GET /v1/jobs/{id}` 查询状态，完成后用 `GET /v1/jobs/{id}/images/{index}` 取图片二进制，或带 `?include_data=1` 直接取 base64。
5. `job_timeout_seconds` 控制任务在 worker 中的执行超时，`0`（默认）表示不限制执行时间；首次加载模型可能需要数十秒到数分钟，也可以由调用方自行加长。

任务状态：`queued` → `running` → `completed` / `failed` / `cancelled`。任务终态判断以 `status` 字段为准。

## 接口

所有响应均为 JSON（图片二进制接口除外），带 CORS `*`。`/v1/*` 在启用 token 时需鉴权，未授权返回 `401`。

### `GET /health`、`GET /v1/health`

无需鉴权。返回服务版本、API 版本、队列统计、worker 池状态与后端：

```json
{"ok":true,"service":"zSDStudio","version":"2.1.1","api_version":"1.0.0",
 "address":"http://127.0.0.1:8795","auth":false,
 "queue":{"total":0,"queued":0,"running":0,"done":0,"failed":0,"cancelled":0},
 "workers":{"total":2,"ready":2,"connected":2,"busy":0},"backend":"cuda","requests":1}
```

### `POST /v1/jobs`（别名 `POST /v1/images/generations`）

提交生成任务。请求体字段：

- `prompt`（必填，也兼容 `text`）：提示词。
- `n` / `count` / `batch_count`：一次生成张数，范围 `1..8`，默认 `1`；映射到服务的 `batch_count`。
- `model`：模型 ID 或别名，如 `sd-turbo`；默认 `auto`（包内 `default: true` 的模型）。
- `negative_prompt`（兼容 `negative`）、`width`、`height`、`steps`、`cfg_scale`（兼容 `cfg`）、`seed`、`sampler`、`scheduler`、`clip_skip`、`strength`、`flow_shift`、`vae_tiling`、`init_image`、`mask_image`：与 `API.md` 的 `generate` 参数一致，省略时回退模型默认值。
- `output_dir`、`filename`：透传给生成任务；`output_dir` 可以指定图片落盘目录。
- `options`：透传 sd.cpp 选项对象。
- `callback_url`（兼容 `webhook_url`、`callback.url`）：完成通知地址，必须是 HTTP(S) URL。
- `callback_token`（兼容 `callback.token`）：回调时以 `Authorization: Bearer <token>` 发送。
- `wait`：`true` 时同步等待任务终态后返回（兼容 `mode: "wait"`）；默认 `false` 立即返回。
- `timeout_seconds`（兼容 `timeout`）：配合 `wait` 使用，等待秒数；`0` 表示无限等待。等待超时返回 `202` 与当前任务快照，任务仍在队列继续执行。
- `job_timeout_seconds`：任务执行超时秒数；`0` 或不传表示不限制。
- `include_data`：是否在响应/通知里附带图片 `base64` 与 `data_url`；通知回调始终附带图片数据。

异步提交成功返回 `202`：

```json
{"ok":true,"accepted":true,"id":"zsd-1","job_id":1,"status":"running",
 "status_url":"/v1/jobs/zsd-1","poll_interval_ms":500,"callback_registered":false}
```

`wait: true` 时任务完成返回 `200` 与完整任务快照；超时返回 `202` 与当前状态。参数错误返回 `400`，鉴权失败 `401`，请求体过大 `413`。

任务快照主要字段：

```json
{"ok":true,"id":"zsd-1","job_id":1,"source":"api","status":"completed","state_text":"已完成",
 "prompt":"a red apple on a wooden table, product photo","model":"sd-turbo",
 "width":512,"height":512,"steps":2,"cfg_scale":1,"seed":42,"batch_count":2,
 "sampler":"euler_a","scheduler":"discrete","worker":1,"elapsed_ms":33000,
 "created_at":"2026-12-27 19:12:44","started_at":"2026-12-27 19:12:44",
 "finished_at":"2026-12-27 19:13:17","error":"","backend":"cuda","device":"cuda:0",
 "image_count":2,
 "images":[{"index":0,"filename":"zsd_....png","path":"...","mime":"image/png",
            "width":512,"height":512,"bytes":584666,
            "download_url":"/v1/jobs/zsd-1/images/0"}],
 "callback":{"configured":false,"status":"","attempts":0,"http_status":0,"error":"","done":false}}
```

带 `include_data=1` 查询或在通知回调中，`images[]` 每项额外包含：

```json
{"base64":"iVBORw0KGgo...","data_url":"data:image/png;base64,iVBORw0KGgo..."}
```

### 回调通知（notify）

带 `callback_url` 的任务完成后，Studio 在后台线程 `POST` 到该地址，`Content-Type: application/json`，并带请求头 `X-ZSD-Event: job.completed | job.failed | job.cancelled`；配置了 `callback_token` 时带 `Authorization: Bearer <token>`。负载结构：

```json
{"event":"job.completed","delivered_at":"2026-12-27 19:19:27",
 "job":{"ok":true,"id":"zsd-1","status":"completed","image_count":2,
        "images":[{"index":0,"filename":"...","mime":"image/png",
                   "base64":"...","data_url":"data:image/png;base64,...","download_url":"/v1/jobs/zsd-1/images/0"}]}}
```

- 回调方返回任意 `2xx` 视为送达。
- 失败自动重试，最多 3 次（退避约 1.5s、3s）；结果记录在任务快照的 `callback` 对象中：`status` 为 `pending` / `sent` / `failed`，并带 `attempts`、`http_status`、`error`、`done`。
- 任务完成时如果回调配置了无效 URL，任务本身仍按完成处理，`callback.status` 会记录失败原因。

### 查询、等待与取消

- `GET /v1/jobs`（别名 `/v1/jobs/list`）：列出当前任务（不含 base64，`jobs[]`）。
- `GET /v1/jobs/{id}[?include_data=1]`：查询单个任务快照；`{id}` 支持 `zsd-1` 或 `1`。
- `GET /v1/jobs/{id}/wait?timeout_seconds=N`：等待任务终态；`N=0` 或不传表示无限等待；终态返回 `200`，超时返回 `202` 与当前状态。
- `GET /v1/jobs/{id}/images/{index}`：下载第 `index` 张图片二进制（`image/png` 等）。
- `POST /v1/jobs/{id}/cancel`：取消排队中的任务；任务已在运行或已结束返回 `409`。
- `POST /v1/shutdown`：仅在 `--api-only` 或 `--api-allow-shutdown` 时允许，受控关闭 Studio 并回收 worker；普通模式返回 `403`。

不存在的任务返回 `404`。

## curl 示例

```bash
# 1) 异步提交（一次生成 2 张，带回调）
curl -sS -X POST http://127.0.0.1:8795/v1/jobs \
  -H "Content-Type: application/json" -H "Authorization: Bearer change-me" \
  -d '{"prompt":"a red apple on a wooden table, product photo","model":"sd-turbo","n":2,"width":512,"height":512,"steps":2,"seed":42,"callback_url":"http://127.0.0.1:8796/callback","callback_token":"cb-secret"}'

# 2) 轮询 / 等待 / 下载图片
curl -sS http://127.0.0.1:8795/v1/jobs/zsd-1 -H "Authorization: Bearer change-me"
curl -sS "http://127.0.0.1:8795/v1/jobs/zsd-1/wait?timeout_seconds=600" -H "Authorization: Bearer change-me"
curl -sS http://127.0.0.1:8795/v1/jobs/zsd-1/images/0 -H "Authorization: Bearer change-me" -o out.png

# 3) 等待型提交（timeout_seconds=0 表示无限等）
curl -sS -X POST http://127.0.0.1:8795/v1/jobs \
  -H "Content-Type: application/json" -H "Authorization: Bearer change-me" \
  -d '{"prompt":"a blue cup on a desk","model":"sd-turbo","wait":true,"timeout_seconds":0}'

# 4) 取消排队任务 / 受控关闭
curl -sS -X POST http://127.0.0.1:8795/v1/jobs/zsd-2/cancel -H "Authorization: Bearer change-me" -H "Content-Type: application/json" -d '{}'
curl -sS -X POST http://127.0.0.1:8795/v1/shutdown -H "Authorization: Bearer change-me" -H "Content-Type: application/json" -d '{}'
```

## 命令行客户端：`deploy\zsd.exe`

现有 `zsd.exe` 的 LingoFuse 命令（`info/models/status/gen/raw/shutdown`）保持不变，另新增一组 `api-*` 子命令，直接走上面的 HTTP API，适合作为其他程序的调用演示与脚本入口。全局参数：`--api-url`（默认 `http://127.0.0.1:8795`）、`--api-token`。

```powershell
# 健康检查
.\deploy\zsd.exe api-health --api-url http://127.0.0.1:8795 --api-token change-me

# 异步提交并立即返回 job id
.\deploy\zsd.exe api-gen --prompt "a red apple on a wooden table" --model sd-turbo --count 2 --steps 2 --api-token change-me

# 等待完成并把图片以数据下载保存到本地目录（--wait 为客户端轮询；--timeout 单位秒，0=无限等待）
.\deploy\zsd.exe api-gen --prompt "a red apple on a wooden table" --model sd-turbo --count 2 `
  --wait --timeout 0 --out-dir .\out --api-token change-me

# 通知型：回调地址 + 回调鉴权（任务完成后 Studio POST 图片 base64 给回调服务）
.\deploy\zsd.exe api-gen --prompt "a red apple on a wooden table" --model sd-turbo `
  --callback-url http://127.0.0.1:8796/callback --callback-token cb-secret --api-token change-me

# 查询 / 等待 / 取消 / 下载单张 / 关闭
.\deploy\zsd.exe api-status --id zsd-1 --api-token change-me
.\deploy\zsd.exe api-wait --id zsd-1 --timeout 600 --out-dir .\out --api-token change-me
.\deploy\zsd.exe api-cancel --id zsd-2 --api-token change-me
.\deploy\zsd.exe api-image --id zsd-1 --index 0 --out-dir .\out --api-token change-me
.\deploy\zsd.exe api-shutdown --api-token change-me
```

说明：

- `api-gen` 默认异步返回 `202` 提交结果 JSON；加 `--wait` 后先提交再轮询任务直到终态，返回最终任务 JSON；退出码 `0` 表示完成，`2` 表示任务失败/超时/HTTP 错误，`3` 表示参数缺失。
- `--out-dir` 指定后，`api-wait` / `api-gen --wait` 会按任务里的 `download_url` 下载全部图片并打印保存路径；`--include-data` 可让任务 JSON 里携带 base64。
- `--job-timeout` 设置任务执行超时秒数（0 或不传表示不限制）；`--timeout` 在 `api-*` 命令中单位为秒，在旧的 `gen` 命令中仍为毫秒。
- 回调服务可以用任意语言实现：接收 `POST` 请求、读取 JSON 中的 `job.images[].base64`（或直接用 `data_url`）即可拿到生成图。

## 已验证结果（2026-12-27，本机实测）

- 无界面后台启动 `zSDStudio.exe --api-only --backend=cuda --workers=1`，`GET /health` 正常；带 `--api-token` 时未鉴权访问 `/v1/jobs` 返回 `401`。
- 异步提交返回 `202`；`n=2` 单任务生成 2 张 PNG（512×512），`GET /v1/jobs/{id}?include_data=1` 返回两张图的 base64，`GET /v1/jobs/{id}/images/1` 返回 `image/png` 二进制。
- 回调通知：本地回调服务收到 `job.completed`，`Authorization: Bearer cb-secret` 正确，`job.images[0].base64` 为有效 PNG base64，任务快照 `callback.status=sent`、`attempts=1`、`http_status=200`。
- 回调失败重试：回调端前两次返回 `500`、第三次返回 `200` 时，任务快照 `callback.status=sent`、`attempts=3`、`http_status=200`、`done=true`；回调端始终返回 `500` 时，尝试 3 次后记为 `callback.status=failed`、`attempts=3`、`http_status=500`、`done=true`，不再重试。
- 等待型：`POST /v1/jobs` 带 `wait:true, timeout_seconds=60` 返回 `200` 与完成结果；`GET /wait?timeout_seconds=1` 对运行中任务返回 `202` 与当前状态，长等待返回 `200`。
- 队列与取消：worker=1 时第二个任务排队，`POST /cancel` 取消排队任务返回 `200`。
- CLI：`zsd.exe api-health / api-gen --wait --out-dir / api-status / api-wait / api-image / api-shutdown` 全链路实测通过；`api-shutdown` 后 Studio 与 worker 进程退出、端口释放。