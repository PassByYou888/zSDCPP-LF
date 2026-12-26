# 许可总览（LICENSE_OVERVIEW）

- 本项目原创代码：`src/**`、`clients/pascal/**`、`demos/zSDStudio/**`、`demos/zSDStudio2/**`、`demos/zSDMCP/**`、`scripts/**`、`model_packages/**`、`docs/**`、`tests/lf_probe_client.c`，采用 MIT 许可，见 `LICENSE`。
- 上游 [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp)（commit `9496c7b`）：MIT；本仓库复用其 C API 头文件与 API 设计，推理引擎本体以预编译运行时 `stable-diffusion.dll` 提供，源码未在本仓库再分发；许可原文见 `LICENSES/stable-diffusion.cpp-MIT.txt`。
- ggml / ggml-cuda / ggml-cpu：MIT（ggml 项目），随 stable-diffusion.cpp 预编译运行时以 `ggml*.dll` 形式分发。
- CUDA Runtime（`cudart64_12.dll`、`cublas64_12.dll`、`cublasLt64_12.dll`）：NVIDIA CUDA Toolkit 许可（可按条款再分发运行时），仅在 GPU 变体 staging 时从本机 CUDA 安装复制。
- stb 单头文件库：Public Domain / MIT 双选，随 stable-diffusion.cpp 运行时使用。
- libwebp：BSD-3-Clause，若预编译运行时目录中存在则保持原样分发。
- LingoFuse 运行时（`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`）：属于 Z 系 LingoFuse 运行时，不在本项目 MIT 范围内，以原许可从 LingoFuse 官方发布获取并随部署目录原样分发；许可见 LingoFuse 发布页。
- 模型权重（sd-turbo、SD1.5、SDXL、SD3.5、Z-Image-Turbo、FLUX、Qwen-Image 等）：各自上游 / ModelScope 仓库许可（CreativeML OpenRAIL 系、Apache-2.0、FLUX.1 [schnell] Apache-2.0 等），本仓库不包含权重；以各包 `upstream` 与 `source` 字段及 ModelScope 模型页说明为准。

分发二进制部署目录时，请连同 `LICENSE`、`LICENSE_OVERVIEW.md`、`THIRD_PARTY_NOTICES.md`、`LICENSES/` 一并保留。