# 模型包（model_packages）

服务不内置权重，只认**模型根**（`--models <dir>`；未传时读环境变量 `ZSDCPP_MODELS`，再回退到可执行文件旁的 `models` 或仓库根 `./models`）下的包描述：

- `<models_root>\_zsd_packages\<id>\zsd_model.json`：已部署包，服务启动或刷新时扫描；仓库 `model_packages\<id>.json` 为源。
- `<models_root>\manifest.json`：模型文件清单，供下载脚本校验。
- `<models_root>\sd\...`、`sdxl\...`、`shared\...` 等：权重文件（safetensors / gguf / ae.safetensors 等）。

## 已提供 9 个模型包

- `sd-turbo`（默认）：family `sd`，上游 stabilityai/sd-turbo；1–4 步出图，512×512 冒烟默认，sampler `euler_a`，steps 2，cfg 1.0，clip_skip 0，scheduler `discrete`。
- `sd15`：family `sd`，Stable Diffusion 1.5 系，经典 512×512。
- `sdxl-turbo`：family `sdxl`，stabilityai/sdxl-turbo，SDXL 加速版，1024 级。
- `sdxl-base`：family `sdxl`，标准 SDXL base。
- `sd3.5-medium`：family `sd3`，stabilityai/stable-diffusion-3.5-medium，含 T5 文本编码器。
- `z-image-turbo`：family `zimage`，Tongyi-MAI/Z-Image-Turbo。
- `flux1-schnell`：family `flux1`，black-forest-labs/FLUX.1-schnell，GGUF Q4_K，4 步 1024，组件含 `diffusion_model`、`vae=shared/ae.safetensors`、`clip_l`、`t5xxl`。
- `flux2-klein-4b`：family `flux2`，black-forest-labs/FLUX.2-klein-4B。
- `qwen-image`：family `qwenimage`，Qwen/Qwen-Image，含 `shared/qwen3-4b-instruct-2507-Q8_0.gguf` 文本编码器。

所有包权重由项目方上传到 **ModelScope**：`PassByYou888/sd-models` 系列仓库，包内 `source.modelscope` 字段与 `scripts/model_files.json` 的 `source` 字段给出对应关系；本仓库不含权重。`shared\` 下为各包共享组件（manifest 中单独列出，下载脚本按需拉取），例如 `shared/ae.safetensors`（FLUX VAE）、`shared/clip_l.safetensors`、`shared/t5xxl_fp16.safetensors`（sd3.5 / flux 文本编码器）、`shared/clip_g.safetensors`、`shared/qwen_image_vae.safetensors`、`shared/qwen2.5-vl-7b-Q8_0.gguf`、`shared/qwen3-4b-instruct-2507-Q8_0.gguf`、`shared/umt5-xxl-encoder-Q8_0.gguf`、`shared/gemma-3-12b-it-Q4_K_M.gguf` 等。

## 包描述格式（model_packages/sd-turbo.json）

```json
{
  "id": "sd-turbo",
  "name": "SD Turbo",
  "family": "sd",
  "description": "Stable Diffusion Turbo — 1~4 步出图，512x512 最快基线（GPU/CPU 冒烟默认模型）",
  "aliases": ["sd_turbo", "turbo"],
  "tags": ["sd1.5", "fast", "default"],
  "default": true,
  "model": "sd/sd-turbo/sd_turbo.safetensors",
  "defaults": { "scheduler": "discrete", "cfg_scale": 1.0, "clip_skip": 0,
                "sampler": "euler_a", "steps": 2, "width": 512, "height": 512 },
  "upstream": "stabilityai/sd-turbo",
  "source": { "modelscope": "PassByYou888/sd-models",
              "note": "下载走 scripts/download_models.py（manifest: scripts/model_files.json）" }
}
```

单文件包用 `"model": "<相对路径>"`；多文件包按角色字段声明 `diffusion_model`、`vae`、`clip_l`、`clip_g`、`t5xxl`、`llm` 等，服务按角色组装 `sd_ctx_opt_set_*` 并把每个角色路径解析到模型根下。

## 下载与校验

```powershell
py scripts\download_models.py --list                          # 列出全部模型包
py scripts\download_models.py --check --dest .\models         # 仅校验本地是否齐全
py scripts\download_models.py --dest .\models --models sd-turbo
py scripts\download_models.py --dest .\models --models sd-turbo,flux1-schnell --source modelscope
```

脚本要求 Python 3.9+（标准库即可运行，有 `requests` 时优先使用）从 `scripts\model_files.json` 读取文件名、大小、SHA256 与 ModelScope 仓库路径，下载到 `<dest>\<rel_path>`，支持断点续传并在完成后校验大小。`--dest` 缺省时依次取环境变量 `ZSDCPP_MODELS` 或仓库根 `./models`；`--source` 可选 `modelscope`（默认）、`hf` 或 `huggingface`（后两者等价）。

## 服务端行为

- 启动时扫描 `<models_root>\_zsd_packages\*\zsd_model.json`，缺失或 JSON 非法时跳过并写入 `last_error`；若 `<models_root>\manifest.json` 存在则统计条目数。
- `list_models` 返回解析后的路径、`present` 与 `missing[]`，客户端据此标注模型是否就绪；桌面工作台会按包描述中的 `model` / `diffusion_model` / `vae` / `clip_l` / `clip_g` / `t5xxl` / `llm` 逐项校验权重文件并显示「已就绪 / 未下载」。
- `generate` 的 `model` 接受 id 或 `aliases` 中任意别名，大小写不敏感；模型文件不存在返回 `model_not_found`。
- 切换模型时服务内部重建上下文（首次加载 sd-turbo 约十余秒；同一模型热运行 512×512 1 步在 GPU 上约 1.8 秒）。