#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Refresh zSDCPP-LF's model catalog from an sd.cpp models collection manifest.

Input: the collection manifest produced for PassByYou888/sd-models (batch 1/2/3),
e.g. <collection>/manifest.json (142 files / 70 families).

Outputs written under the repository:
  model_packages/<id>.json   one package descriptor per model family (files list,
                             component mapping, kind/tags/description)
  scripts/model_files.json   per-file download manifest with ModelScope resolve URLs
                             (three PassByYou888 repositories) and hf-mirror fallback

Usage:
  python scripts/refresh_catalog.py --manifest <collection>/manifest.json
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import sys
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
PKG_DIR = os.path.join(REPO, "model_packages")
FILES_JSON = os.path.join(HERE, "model_files.json")

BATCH_REPOS = {
    1: "PassByYou888/sd-models",
    2: "PassByYou888/sd-models-batch2",
    3: "PassByYou888/sd-models-batch3",
}

# ModelScope automatically reverts files whose remote path contains sensitive
# words; these batch-3 files are stored under neutral remote names.
REMOTE_OVERRIDES = {
    "shared/qwen3-vl-8b-instruct-uncensored-AD-Q4_K.gguf": "shared/qwen3-vl-8b-instruct-AD-Q4_K.gguf",
    "shared/qwen3-vl-4b-instruct-uncensored-AD-Q4_K.gguf": "shared/qwen3-vl-4b-instruct-AD-Q4_K.gguf",
    "shared/qwen3-4b-uncensored-z-image-engineer-v4-Q8_0.gguf": "shared/qwen3-4b-z-image-engineer-v4-Q8_0.gguf",
    "image/moss-image/moss-nsfw-uncensored-lora/MOSS-Image-NSFW-Uncensored-LoRA-F16.gguf": "image/moss-image/moss-lora/MOSS-Image-Lora-F16.gguf",
    "image/moss-image/moss-nsfw-uncensored-lora/MOSS-Image-NSFW-Uncensored-LoRA-Alternative-1750-F16.gguf": "image/moss-image/moss-lora/MOSS-Image-Lora-Alternative-1750-F16.gguf",
}

# Shared-component dependencies for common image families whose notes do not
# spell them out. Paths are relative to the models root (shared/...).
SHARED_DEPS = {
    "flux1-dev": {"vae": "shared/ae.safetensors", "clip_l": "shared/clip_l.safetensors", "t5xxl": "shared/t5xxl_fp16.safetensors"},
    "flux1-kontext": {"vae": "shared/ae.safetensors", "clip_l": "shared/clip_l.safetensors", "t5xxl": "shared/t5xxl_fp16.safetensors"},
    "flux2-dev": {"vae": "shared/flux2-vae.safetensors"},
    "flux2-klein-9b": {"vae": "shared/flux2-vae.safetensors", "llm": "shared/qwen3-8b-Q4_K_M.gguf"},
    "flux2-klein-base-4b": {"vae": "shared/flux2-vae.safetensors", "llm": "shared/qwen3-4b-Q8_0.gguf"},
    "sd3.5-large": {"clip_l": "shared/clip_l.safetensors", "clip_g": "shared/clip_g.safetensors", "t5xxl": "shared/t5xxl_fp16.safetensors"},
    "qwen-image-edit-2509": {"vae": "shared/qwen_image_vae.safetensors", "llm": "shared/qwen2.5-vl-7b-Q8_0.gguf", "llm_vision": "shared/qwen2.5-vl-7b-mmproj-Q8_0.gguf"},
    "qwen-image-edit-2511": {"vae": "shared/qwen_image_vae.safetensors", "llm": "shared/qwen2.5-vl-7b-Q8_0.gguf", "llm_vision": "shared/qwen2.5-vl-7b-mmproj-Q8_0.gguf"},
    "qwen-image-2.1": {"vae": "shared/qwen_image_2.1_vae_bf16.safetensors", "llm": "shared/qwen3-vl-8b-instruct-Q4_K_M.gguf"},
    "qwen-image-2.1-noctq-v4": {"vae": "shared/qwen_image_2.1_vae_bf16.safetensors", "llm": "shared/qwen3-vl-8b-instruct-Q4_K_M.gguf"},
    "qwen-image-2.1-noctq-anime-v1": {"vae": "shared/qwen_image_2.1_vae_bf16.safetensors", "llm": "shared/qwen3-vl-8b-instruct-Q4_K_M.gguf"},
    "qwen-image-2.1-chatrlabs-omni": {"vae": "shared/qwen_image_2.1_vae_bf16.safetensors", "llm": "shared/qwen3-vl-8b-instruct-Q4_K_M.gguf"},
    "z-image": {"vae": "shared/ae.safetensors", "llm": "shared/qwen3-4b-instruct-2507-Q8_0.gguf"},
    "chroma": {"vae": "shared/ae.safetensors", "t5xxl": "shared/t5xxl_fp16.safetensors"},
    "chroma1-radiance": {"vae": "shared/ae.safetensors", "t5xxl": "shared/t5xxl_fp16.safetensors"},
}

KIND_ORDER = ("image", "video", "upscaler", "lora", "component", "taesd")
KIND_LABEL = {
    "image": "图像生成/编辑",
    "video": "视频生成",
    "upscaler": "超分/放大",
    "lora": "LoRA 适配",
    "component": "共享组件库",
    "taesd": "TAESD 预览解码器",
}

VIDEO_PREFIXES = ("hunyuanvideo", "ltx-", "wan2.", "lingbot-video")
UPSCALER_FAMILIES = {"esrgan", "kandinsky-imagesr", "relayvsr", "seedvr2", "pid"}

SHARED_KEY_BY_ROLE = {
    "vae": "vae",
    "llm": "llm",
    "llm_vision": "llm_vision",
    "clip_vision": "clip_vision",
    "t5xxl": "t5xxl",
    "taesd": "taesd",
}


def batch_of(entry):
    b = entry.get("batch")
    if b in (2, "2"):
        return 2
    if b in (3, "3"):
        return 3
    return 1


def modelscope_url(entry):
    batch = batch_of(entry)
    repo = BATCH_REPOS[batch]
    rel = entry["path"]
    remote = REMOTE_OVERRIDES.get(rel, rel)
    return "https://www.modelscope.cn/models/%s/resolve/master/%s" % (
        repo, urllib.parse.quote(remote, safe="/")), repo, remote


def human_gib(n):
    return "%.2f GiB" % (float(n or 0) / (1024.0 ** 3))


def classify(family, entries):
    roles = {e.get("role") for e in entries}
    if family == "shared":
        return "component"
    if family == "taesd":
        return "taesd"
    if "lora" in roles:
        return "lora"
    if family in UPSCALER_FAMILIES:
        return "upscaler"
    if family.startswith(VIDEO_PREFIXES):
        return "video"
    return "image"


def shared_key_for(shared_entry):
    role = shared_entry.get("role", "")
    path = shared_entry.get("path", "")
    base = os.path.basename(path).lower()
    if role == "text_encoder":
        if "clip_l" in base:
            return "clip_l"
        if "clip_g" in base:
            return "clip_g"
        if "t5xxl" in base or "umt5" in base:
            return "t5xxl"
        if base.startswith("qwen3-vl"):
            return "llm"
    return SHARED_KEY_BY_ROLE.get(role)


def generate_package(family, entries, all_entries, shared_by_path, existing):
    kind = classify(family, entries)
    paths = [e["path"] for e in entries]
    comp = {}
    deps = {}

    # 1) Components that live in the family itself.
    if kind not in ("component", "taesd", "lora"):
        for e in entries:
            role = e.get("role", "")
            p = e["path"]
            if role in ("checkpoint", "model") and "model" not in comp:
                comp["model"] = p
            elif role in ("diffusion_model", "high_noise_diffusion_model") and "diffusion_model" not in comp:
                comp["diffusion_model"] = p
            elif role in ("vae", "t5xxl", "llm", "llm_vision", "clip_vision", "taesd"):
                comp.setdefault(role, p)

    # 2) Shared dependencies mentioned in notes ("复用 shared/xxx ...").
    for e in entries:
        note = e.get("note") or ""
        for ref in re.findall(r"shared/[A-Za-z0-9_\-\.\+]+", note):
            se = shared_by_path.get(ref)
            if se is None:
                continue
            key = shared_key_for(se)
            if key:
                deps.setdefault(key, ref)

    # 3) Curated fallbacks for common families without explicit notes.
    for key, ref in SHARED_DEPS.get(family, {}).items():
        deps.setdefault(key, ref)

    for key, ref in deps.items():
        if key not in comp:
            comp[key] = ref

    pkg_files = list(paths)
    for ref in comp.values():
        if ref not in pkg_files:
            pkg_files.append(ref)

    total_bytes = 0
    for p in pkg_files:
        e = all_entries.get(p)
        if e:
            total_bytes += int(e.get("size") or 0)
    uncensored = any((e.get("uncensored") or e.get("censorship") == "uncensored") for e in entries)

    note = ""
    main = next((e for e in entries if e.get("role") in ("diffusion_model", "checkpoint", "high_noise_diffusion_model")), entries[0])
    note = (main.get("note") or entries[0].get("note") or "").strip()
    note = re.sub(r"\s+", " ", note)
    note = re.sub(r"^【脱敏模型(?:/NSFW)?】\s*", "", note)
    if len(note) > 82:
        note = note[:80].rstrip() + "…"
    if not note:
        note = family
    desc = "%s · %s（%d 个文件，%s）" % (KIND_LABEL[kind], note, len(pkg_files), human_gib(total_bytes))
    if uncensored and "脱敏模型" not in desc:
        if kind == "component":
            desc = "含脱敏组件 · " + desc
        elif kind == "image":
            desc = "【脱敏模型】" + desc
        else:
            desc = "【脱敏】" + desc

    tags = [kind]
    if family.startswith("flux"):
        tags.append("flux")
    elif family.startswith("qwen-image"):
        tags.append("qwen-image")
    elif family.startswith("sd"):
        tags.append("sd")
    if uncensored:
        tags.append("uncensored")

    repos = []
    for e in entries:
        r = BATCH_REPOS[batch_of(e)]
        if r not in repos:
            repos.append(r)
    for p in pkg_files:
        e = all_entries.get(p)
        if e:
            r = BATCH_REPOS[batch_of(e)]
            if r not in repos:
                repos.append(r)

    pkg = {
        "id": family,
        "name": family,
        "family": family,
        "kind": kind,
        "description": desc,
        "aliases": [],
        "tags": tags,
        "files": pkg_files,
        "file_count": len(pkg_files),
        "size_bytes": total_bytes,
        "uncensored": bool(uncensored),
        "source": {
            "modelscope": repos,
            "note": "ModelScope 三批仓库直链（batch3 敏感文件名使用中性远端路径）；scripts/download_models.py 按 files 列表断点续传并校验 SHA-256",
        },
    }
    pkg.update(comp)
    if main.get("repo"):
        pkg["upstream"] = main.get("repo")
    if existing:
        # Keep hand-curated metadata of the original nine packages.
        for k in ("id", "name", "family", "description", "aliases", "tags", "defaults", "upstream"):
            if k in existing and existing[k] not in (None, "", []):
                pkg[k] = existing[k]
        pkg["kind"] = existing.get("kind", kind)
        pkg["files"] = pkg_files
        pkg["file_count"] = len(pkg_files)
        pkg["size_bytes"] = total_bytes
        if existing.get("source"):
            pkg["source"] = existing["source"]
        for key in ("model", "checkpoint", "diffusion_model", "vae", "clip_l", "clip_g", "t5xxl", "llm", "llm_vision", "clip_vision", "taesd"):
            if existing.get(key):
                pkg[key] = existing[key]
    return pkg


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default=os.environ.get("ZSDCPP_MODEL_MANIFEST", ""),
                    help="path to the collection manifest.json (142 entries)")
    args = ap.parse_args()
    if not args.manifest or not os.path.isfile(args.manifest):
        raise SystemExit("--manifest is required (collection manifest.json)")

    with open(args.manifest, "r", encoding="utf-8-sig") as f:
        m = json.load(f)
    entries = m.get("entries") or []
    if not entries:
        raise SystemExit("manifest has no entries")
    all_entries = {e["path"]: e for e in entries}
    shared_by_path = {e["path"]: e for e in entries if e.get("family") == "shared"}

    # 1) File manifest with ModelScope direct URLs + hf-mirror fallback.
    files = {}
    repo_files = {}
    for e in entries:
        ms_url, repo, remote = modelscope_url(e)
        files[e["path"]] = {
            "url": ms_url,
            "source_url": e.get("url", ""),
            "size": int(e.get("size") or 0),
            "sha256": e.get("sha256", ""),
            "repo": e.get("repo", ""),
            "role": e.get("role", ""),
            "family": e.get("family", ""),
            "batch": batch_of(e),
            "modelscope_repo": repo,
            "remote_path": remote,
            "censorship": e.get("censorship", ""),
        }
        repo_files.setdefault(repo, 0)
        repo_files[repo] += 1

    manifest_out = {
        "collection": "PassByYou888/sd-models (+ sd-models-batch2 / sd-models-batch3)",
        "generated": datetime.date.today().isoformat(),
        "entry_count": len(files),
        "repos": repo_files,
        "files": files,
    }
    with open(FILES_JSON, "w", encoding="utf-8", newline="\n") as f:
        json.dump(manifest_out, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print("wrote %s: %d files across %d ModelScope repositories" % (FILES_JSON, len(files), len(repo_files)))

    # 2) Existing packages (keep curated metadata, map their family to the package).
    existing_by_family = {}
    if os.path.isdir(PKG_DIR):
        for name in sorted(os.listdir(PKG_DIR)):
            if not name.lower().endswith(".json"):
                continue
            with open(os.path.join(PKG_DIR, name), "r", encoding="utf-8-sig") as f:
                j = json.load(f)
            main_path = j.get("diffusion_model") or j.get("model")
            fam = all_entries.get(main_path, {}).get("family")
            if fam:
                existing_by_family[fam] = j

    # 3) Group entries by family and write one package per family.
    families = {}
    for e in entries:
        families.setdefault(e["family"], []).append(e)

    written = 0
    for family in sorted(families):
        entries_f = families[family]
        existing = existing_by_family.get(family)
        pkg = generate_package(family, entries_f, all_entries, shared_by_path, existing)
        out_name = (existing or {}).get("id") or pkg["id"]
        pkg["id"] = out_name
        pkg["family"] = family
        path = os.path.join(PKG_DIR, out_name + ".json")
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(pkg, f, ensure_ascii=False, indent=2)
            f.write("\n")
        written += 1

    # Remove stale package descriptors that no longer match a family (only if
    # they are not referenced by the existing set).
    valid_ids = set()
    for family in families:
        existing = existing_by_family.get(family)
        valid_ids.add((existing or {}).get("id") or family)
    for name in sorted(os.listdir(PKG_DIR)):
        if name.lower().endswith(".json") and name[:-5] not in valid_ids:
            os.remove(os.path.join(PKG_DIR, name))
            print("removed stale package:", name)

    total_bytes = sum(int(e.get("size") or 0) for e in entries)
    print("wrote %d model_packages (families=%d, files=%d, %s)" % (
        written, len(families), len(entries), human_gib(total_bytes)))


if __name__ == "__main__":
    sys.exit(main())