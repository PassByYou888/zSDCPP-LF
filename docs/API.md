# API 参考（LingoFuse Passthrough）

> 本页是底层 `zsd_lf_service.exe` 的同步 LingoFuse IPC API。若要给 LLM、Agent 或其他程序做“提交任务后立即返回、完成回调通知或等待取图”的异步调用，请看 `ASYNC_HTTP_API.md`（`zSDStudio.exe` 内置 HTTP API 与 `zsd.exe api-*` 命令）。

服务：`zsd_lf_service.exe`（GPU / CPU 两变体）。LingoFuse App 名 `ZSD`，Endpoint `ipc:zsd`（`--app`、`--endpoint` 可改）。传输：`LF_CallApp(hnd, appName, apiName, jsonBytes)` 返回 UTF-8 JSON。

## 封套

成功响应：

```json
{ "ok": true, "v": 1, "api": "generate",
  "data": { },
  "meta": { "api": "generate", "elapsed_ms": 1234.5, "ts": 1798350000 } }
```

失败响应：

```json
{ "ok": false, "v": 1, "api": "generate",
  "error": { "code": "backend_unavailable", "message": "..." },
  "meta": { "api": "generate", "elapsed_ms": 1.2, "ts": 1798350000 } }
```

请求体是 JSON 对象或空；若含 `params` 字段则取 `params`，否则取顶层字段。常见错误码：`bad_request`、`unknown_api`、`bad_json`、`model_not_found`、`backend_unavailable`、`no_result`、`internal_error`。

## API 列表

- `info`：版本、后端、设备、模型根、已装模型数、出图目录；无参数。
- `status`：轻量存活探测与忙碌状态；无参数。
- `list_models`：列出 `<models_root>\_zsd_packages\<id>\zsd_model.json` 对应的已部署模型。
- `txt2img`：文生图，等价于 `generate` 并忽略 `init_image`。
- `img2img`：图生图，需要 `init_image`，可带 `mask_image`。
- `generate`：统一入口，有 `init_image` 走图生图，否则文生图。
- `shutdown`：优雅停止服务，仅本机 IPC 可达。

`info` / `status` 的 `data` 含：`service`、`version`、`protocol`、`app`、`endpoint`、`backend`、`backend_variant`、`available_backends`、`device`、`models_root`、`default_model`、`model_count`、`models`、`output_dir`、`binary_dir`、`sd_version`、`sd_revision`、`started_at`、`busy`、`requests_served`、`last_error`、`cpu_info`、`gpu_count`。

## generate 参数

- `model`（string）：模型 id 或别名，如 `sd-turbo`；缺省用包内 `"default": true` 的包。
- `prompt`（string，必填）：提示词。
- `negative_prompt`（string）：负向提示词。
- `width` / `height`（int）：输出尺寸，缺省取模型包 `defaults` 或 512。
- `steps`（int）：步数，缺省取包 defaults（sd-turbo 为 2）。
- `cfg_scale`（number）：CFG，缺省取包 defaults。
- `seed`（int）：随机种子，缺省 -1 表示随机。
- `sampler`（string）：euler_a / euler / heun / dpm2 / dpm++2s_a / dpm++2m / dpm++2mv2 / ipndm / ipndm_v / lcm / ddim_trailing / sa_solver / sa_solver_pece 等，透传 sd.cpp 枚举。
- `scheduler`（string）：discrete（默认）/ karras / exponential / ays / gits / smoothstep。
- `clip_skip`（int）：CLIP 跳过层数，缺省 0。
- `batch_count`（int）：批量张数，缺省 1。
- `strength`（number）：img2img 重绘强度 0–1。
- `flow_shift`（number）：flux / sd3 用，缺省 -1 表示不设置。
- `vae_tiling`（bool）：开启 VAE 分块。
- `init_image`（string）：img2img 初始图路径，绝对路径或相对 `binary_dir`。
- `mask_image`（string）：img2img 蒙版图路径。
- `output_dir`（string）：输出目录，绝对路径或相对服务默认 `--output-dir` 的子路径。
- `filename`（string）：输出文件名，绝对或相对；缺省 `zsd_YYYYMMDD_HHMMSS_seed<seed>_<model>.png`。
- `options`（object）：透传 sd.cpp 上下文选项，如 `{"sample.guidance.txt_cfg": 1.0}`，值支持 bool / number / string。

未给出的字段依次回退：请求 → 模型包 `defaults` → 内置默认。

## generate 响应 data

```json
{ "elapsed_ms": 1803.0, "model": "sd-turbo", "family": "sd",
  "mode": "txt2img", "width": 512, "height": 512, "steps": 1, "cfg_scale": 1.0,
  "seed": 42, "sampler": "euler_a", "scheduler": "discrete",
  "backend": "cuda", "backend_variant": "gpu", "device": "cuda:0",
  "sd_version": "sd.cpp-9496c7b", "sd_revision": "9496c7b",
  "images": [ { "path": "output/zsd_20261227_034032_seed42_sd-turbo.png",
                "filename": "zsd_20261227_034032_seed42_sd-turbo.png",
                "index": 0, "width": 512, "height": 512, "channels": 3, "bytes": 578188 } ] }
```

`list_models` 的 `data.models[]` 每项包含：`id`、`name`、`family`、`description`、`aliases`、`tags`、`default`、`package_dir`、`model_path`、`files[]`（每项含 `role` 与原值）、`present`（是否全部文件存在）、`missing[]`、`defaults`、`upstream`、`source`。

## 与 Pascal 客户端的对应

`clients/pascal/zSDCPP.Client.pas` 的 `TZSDClient` 已封装 `Connect` / `Disconnect` / `CheckApi` / `CallBytes` / `CallApi` / `Info` / `Status` / `Models` / `Generate`，自动拼 `ZSDBuildGenerateRequest` 并解析为 `TZSDGenerateResult`。`LF_Set_Opt_Wait_Connection_ReadyOk(False)` 下 `PrepareDone` 立即返回，`CallBytes` 在调用前以 `LF.CheckApi(FServiceApp, Api)` 为守卫，避免在 API 尚未发布前发请求被服务端丢弃。