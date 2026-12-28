# 模型包（model_packages）与全量模型目录

服务不内置权重，只认**模型根**（`--models <dir>`；未传时读环境变量 `ZSDCPP_MODELS`，再回退到可执行文件旁的 `models` 或仓库根 `./models`）下的包描述与权重：

- `<models_root>\_zsd_packages\<id>\zsd_model.json`：目录描述（服务在启动前由 `zSDCPP.Service.Manager` 播种全部 `model_packages\*.json`；`scripts\download_models.py` 每次运行也会补齐缺失描述）。
- `<models_root>\sd\...`、`<models_root>\image\...`、`<models_root>\shared\...` 等：权重文件（safetensors / gguf / VAE 等）。
- 仓库 `model_packages\<id>.json` 为目录源；`scripts\model_files.json` 为 142 个文件的下载清单（ModelScope 直链、hf-mirror 备用链接、大小与 SHA-256）。

## 全量目录（70 个模型家族 / 142 个文件 / 约 662.27 GiB）

模型目录来自 PassByYou888 的三批公开 ModelScope 仓库：

- Batch 1：`PassByYou888/sd-models`，71 个文件，基础生成模型与共享组件。
- Batch 2：`PassByYou888/sd-models-batch2`，61 个文件，图像 / 视频 / 放大扩展模型。
- Batch 3：`PassByYou888/sd-models-batch3`，10 个文件，脱敏模型与脱敏 LoRA；5 个敏感文件名在远端使用中性名，下载器内置映射；该仓库直链不可用时自动回退 hf-mirror。

`model_packages\` 共 70 个包描述，按 `kind` 分类：

- `image`（图像生成/编辑）：常用 9 包为 `sd-turbo`（默认冒烟包）、`sd15`、`sdxl-turbo`、`sdxl-base`、`sd3.5-medium`、`z-image-turbo`、`flux1-schnell`、`flux2-klein-4b`、`qwen-image`；另收录 FLUX.1/2/3 系列、Qwen-Image / Qwen-Image-Edit / 2.1 系列、SD2.1 / SD3.5-Large、Z-Image 基础版、Chroma、Krea2、LongCat、MOSS、Fibo2、Mage-Flow、Ovis-Image、Nucleus-Image、HiDream-O1 等图像模型。
- `video`（视频生成）：HunyuanVideo 1.5、LTX-2.3 / 2.5、Wan2.1 / Wan2.2、LingBot-Video 等。
- `upscaler`（超分/放大）：Real-ESRGAN、Kandinsky ImageSR、RelayVSR、SeedVR2、PiD 等。
- `lora`（LoRA 适配）：MOSS-Image 脱敏 LoRA 等。
- `component`（共享组件库）：`shared` 包汇总 38 个跨模型复用的 VAE、文本编码器、LLM、CLIP Vision、Tokenizer 等组件；下载单模型包时其 `files` 列表会自动带上所依赖的共享组件。
- `taesd`：8 个 TAESD 预览解码器。

脱敏模型在 `tags` 中含 `uncensored`，描述以「【脱敏模型】」或「含脱敏组件」标注，界面按模型名与说明明确区分，不得与标准模型混淆。

## 包描述格式（以 flux1-dev 为例）

```json
{
  "id": "flux1-dev",
  "name": "flux1-dev",
  "family": "flux1-dev",
  "kind": "image",
  "description": "图像生成/编辑 · FLUX.1-dev GGUF Q4_K（4 个文件，16.11 GiB）",
  "tags": ["image", "flux"],
  "files": [
    "flux1/flux1-dev/flux1-dev-q4_k.gguf",
    "shared/ae.safetensors",
    "shared/clip_l.safetensors",
    "shared/t5xxl_fp16.safetensors"
  ],
  "diffusion_model": "flux1/flux1-dev/flux1-dev-q4_k.gguf",
  "vae": "shared/ae.safetensors",
  "clip_l": "shared/clip_l.safetensors",
  "t5xxl": "shared/t5xxl_fp16.safetensors",
  "source": {
    "modelscope": ["PassByYou888/sd-models"],
    "note": "ModelScope 三批仓库直链（batch3 敏感文件名使用中性远端路径）..."
  }
}
```

- `files`：该包需要的全部相对权重路径（自有权重 + 共享依赖），是 UI 就绪判断与下载脚本的完整清单。
- 角色字段：单文件包用 `model` / `checkpoint`；多文件包声明 `diffusion_model`、`vae`、`clip_l`、`clip_g`、`t5xxl`、`llm`、`llm_vision`、`clip_vision`、`taesd` 等，服务按角色组装 `sd_ctx_opt_set_*`。
- 已下载与否由服务在每次 `list_models` 时按 `files` 逐项实时检查，返回 `installed`（布尔）、`kind`、`runnable`、`files_total` 与当前已落盘字节数 `approx_bytes`；下载完成后无需重启服务即可刷新为已就绪。

## 下载与校验

```powershell
py scripts\download_models.py --list                          # 列出 70 个模型包（id / 类型 / 文件数 / 大小 / 说明）
py scripts\download_models.py --check --dest .\models         # 校验全部模型包的本地文件
py scripts\download_models.py --check --dest .\models --models flux1-dev
py scripts\download_models.py --dest .\models --models sd-turbo
py scripts\download_models.py --dest .\models --models flux1-dev,qwen-image --source modelscope
py scripts\download_models.py --dest .\models --models all    # 全量约 662 GiB
```

- 脚本只用 Python 标准库；读取包 `files` 列表，逐文件检查 `<dest>\<rel_path>` 的大小；缺失时从 `scripts\model_files.json` 取直链下载到临时 `.part` 文件，支持断点续传、完整大小检查与 SHA-256 校验。
- `--source modelscope`（默认）优先使用 `https://www.modelscope.cn/models/<repo>/resolve/master/<path>`；遇到 404/401/网络失败自动切换 hf-mirror 备用链接重试。`--source hf` 则优先备用链接。
- 每次运行都会把 70 个目录描述播种到 `<dest>\_zsd_packages\<id>\zsd_model.json`；即使模型根里没有任何权重，`zSDStudio` 模型中心与 `zsd.exe models` 也能列出全部 70 个包并显示「未下载」，选中后直接点击「下载 / 补全模型」即可下载。
- 如果 PassByYou888 收录的模型不够用，也可自行从其他网站下载兼容 stable-diffusion.cpp 的模型套装，按 `_zsd_packages\<模型ID>\zsd_model.json` 格式放入模型根目录使用。

## 服务端行为

- 启动时扫描 `<models_root>\_zsd_packages\*\zsd_model.json`，同时扫描可执行文件旁 / 上级目录、当前工作目录与 `ZSDCPP_PACKAGE_DIR` 下的 `model_packages\*.json` 全量目录；缺失权重的目录也会列出（`installed=false`），不会因本地无模型而无法启动。
- `list_models` 返回每个包的 `installed`、`kind`、`runnable`、`files_total`、`approx_bytes` 与组件路径；模型中心据此显示「已就绪 / 未下载」。
- `generate` / `txt2img` / `img2img` 的 `model` 接受 id 或 `aliases`；未下载的模型返回 `model_not_downloaded` 并提示下载命令；非图像生成类条目（component / video / upscaler / lora / taesd）返回 `model_not_generatable`。
- `info` 的 `models_loaded` / `models_catalog` 为目录条目总数（70），`models_installed` 为本地已就绪数量；`zsd.exe info` 显示 `models=70`。
- 切换模型时服务内部重建上下文（首次加载 sd-turbo 约十余秒；同一模型热运行 512×512 1 步在 GPU 上约 1.8 秒）。

## 2.1.3 更新（模型分类搜索与多任务后台下载）

- 模型中心对 70 个包提供分类筛选（image / video / upscaler / lora / component / taesd）与关键词搜索（ID / 名称 / 家族 / 说明 / 别名，空格分词全匹配），筛选结果实时更新并显示 `显示 N / 70 个模型`。
- 后台下载支持最多 4 个模型同时进行（每个任务独立 `zShell` 子进程、进度解析与日志），任务列表可逐个切换查看；已完成任务可一键清理，下载完成自动触发模型列表刷新。
- `scripts\download_models.py` 新增按目标文件粒度的跨进程锁（锁文件放在系统临时目录），防止多个模型并发下载复用的共享组件时相互覆盖；目录播种改为原子替换写入。已实测 `esrgan` + `moss-nsfw-uncensored-lora` 同时后台下载、二次运行断点续传成功、3 进程锁串行化。

## 2.1.2 更新（全量模型目录与下载）

- 目录从 9 包扩展到 70 包 / 142 文件（约 662.27 GiB），`scripts\refresh_catalog.py --manifest <集合 manifest.json>` 可从集合清单重建 `model_packages\` 与 `scripts\model_files.json`。
- `scripts\download_models.py` 支持多仓库 ModelScope 直链、Batch3 中性文件名映射、hf-mirror 自动回退、SHA-256 校验与全量目录播种。
- C++ 服务 `zsd_lf_service` 0.3.0 支持未下载目录实时状态与清晰错误码；`zSDCPP.Service.Manager` 启动前自动播种全量目录；`zSDStudio` 模型中心列出全部 70 个包（状态 / 模型 ID / 类型 / 说明），缺失模型可直接下载，非图像类条目不能设为文生图当前模型。
- 向后兼容 2.1 的三后端（CPU / Vulkan / CUDA）与 Windows 三套 Setup；安装包仍不含任何模型权重。

## 2.1 更新（三后端与 Windows 三套 Setup）

- 后端变体扩展为 `-DZSDCPP_BACKEND=cpu|vulkan|cuda`（`gpu` 作为 `cuda` 别名）；`zsd_lf_service` 的 `info` 返回 `backend_variant`、`device`、`cuda_device_count`、`vulkan_device_count`、`available_backends`；请求不可用后端时退出码为 7，不静默降级。
- `scripts\build.ps1` 可构建 CPU / Vulkan / CUDA 三套运行时到 `deploy\cpu`、`deploy\vulkan`、`deploy\cuda`（各自带齐 ggml / CUDA 或 Vulkan 运行库）；`deploy` 根目录保留公共 Pascal 工具与 LingoFuse 运行时。
- Windows 安装包由 `scripts\build_installer.ps1 -Variant all -Version 2.1.3` 生成：`zSDStudio-Setup-2.1.3-{CPU,Vulkan,CUDA}.exe`，per-user 安装、不要求管理员；均不含任何模型权重，保留已有 `models\`；内嵌自足 Python 下载器，运行期从 PassByYou888 的 ModelScope 三批仓库下载模型，工具内同时提示用户可自行下载兼容 stable-diffusion.cpp 的第三方模型放入模型目录。
- `zSDStudio` 2.1：浅色图文界面重构（AI 主题插画 + 品牌图标 + 模型中心第三方模型提示 + 状态栏修复）。多工作任务槽：槽 0 为持久 LingoFuse 服务，槽 1–3 每个任务拉起独立 `zsd.exe` 子进程（独立 endpoint/app/LingoFuse mesh），避免 Pascal 客户端单进程单 mesh 的限制。
- 三后端实测（2026-12-27）：CPU 环境 `wall_ms=24828`；CUDA 环境（GPU）`wall_ms=14485`；Vulkan 环境 `wall_ms=29672`（sd-turbo 512×512 steps=1 cfg=1 seed=42）。
- 安装说明见 `INSTALL_WINDOWS.md`；最新截图见 `docs\screenshots\zSDStudio_{main,jobs,models,editor,edit_film}.png`。