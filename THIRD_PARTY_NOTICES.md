# THIRD_PARTY_NOTICES

Dependencies used by zSDCPP-LF and its prebuilt binaries:

## stable-diffusion.cpp (MIT)

- Upstream: https://github.com/leejet/stable-diffusion.cpp — commit `9496c7b`.
- License text: `LICENSES/stable-diffusion.cpp-MIT.txt`.
- Used: C API headers (`third_party/stable-diffusion.cpp/include/**`), import library generated from `stable-diffusion.dll`, API / parameter design of `zsd_lf_service.cpp`.

## ggml / ggml-cuda / ggml-cpu (MIT)

- Upstream: https://github.com/ggml-org/ggml (vendored by stable-diffusion.cpp).
- Distributed as prebuilt DLLs in the stable-diffusion.cpp runtime and staged next to `zsd_lf_service.exe`.

## CUDA Runtime 12.x (NVIDIA)

- `cudart64_12.dll`, `cublas64_12.dll`, `cublasLt64_12.dll` are copied from the local CUDA Toolkit for the GPU variant only, under the NVIDIA CUDA Toolkit EULA redistribution terms. Not part of the CPU variant.

## stb_image / stb_image_write (Public Domain or MIT)

- Used by the stable-diffusion.cpp runtime for image I/O (`third_party/stb` headers kept for reference).

## libwebp (BSD-3-Clause)

- If present in the prebuilt runtime directory, redistributed unmodified under its own BSD-3-Clause license.

## LingoFuse runtime (Z-Studio, proprietary)

- `LingoFuse64.dll`, `z_ipc_64.dll`, `mimalloc64.dll`, `mimalloc-redirect.dll` are LingoFuse runtime binaries obtained from the official LingoFuse distribution and redistributed unmodified for the local IPC layer. They are **not** covered by this project's MIT license.
- mimalloc (MIT, Microsoft) is bundled inside the LingoFuse runtime distribution.

## nlohmann/json-style single header (`LF/json.hpp`)

- Vendored JSON header used by the C++ service; MIT (Copyright (c) 2013-2022 Niels Lohmann) — see the header top for the full text.

## Python `requests` (optional, Apache-2.0)

- `scripts/download_models.py` works with the Python standard library only and uses `requests` when available.

## Model weights

- Not distributed in this repository. See each package JSON (`upstream`, `source`) and ModelScope repositories (`PassByYou888/sd-models` series) for upstream license terms (CreativeML OpenRAIL-M / OpenRAIL++-M, Apache-2.0, FLUX.1 [schnell] Apache-2.0, Tongyi-MAI Z-Image license, Qwen-Image Apache-2.0 etc.).