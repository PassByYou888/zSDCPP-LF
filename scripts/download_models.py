#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Download zSDCPP-LF model packages (Stable Diffusion / FLUX / Z-Image / Qwen-Image ...).

Source of truth
  * model_packages/<id>.json   one passthrough package descriptor per model
  * scripts/model_files.json   file manifest (url / size / sha256) extracted from the
                               reference models collection (ModelScope:
                               PassByYou888/sd-models, sd-models-batch2, sd-models-batch3)

Layout written under --dest (the service models root):
    <dest>/<component path>              e.g. sd/sd-turbo/sd_turbo.safetensors, shared/ae.safetensors
    <dest>/_zsd_packages/<id>/zsd_model.json

Usage
    python scripts/download_models.py --list
    python scripts/download_models.py --dest ./models --models sd-turbo
    python scripts/download_models.py --dest ./models --models all --source modelscope
    python scripts/download_models.py --dest ./models --models sd-turbo --check
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)


def _first_existing(cands):
    for c in cands:
        if os.path.exists(c):
            return c
    return cands[0]


# Works both in the repo (scripts/download_models.py) and in a flat deploy /
# Q demo folder (download_models.py + model_packages/ + scripts/model_files.json).
PACKAGE_DIR = _first_existing([
    os.path.join(HERE, "model_packages"),
    os.path.join(REPO, "model_packages"),
    os.path.join(os.getcwd(), "model_packages"),
])
MANIFEST_PATH = _first_existing([
    os.path.join(HERE, "model_files.json"),
    os.path.join(HERE, "scripts", "model_files.json"),
    os.path.join(REPO, "scripts", "model_files.json"),
    os.path.join(os.getcwd(), "scripts", "model_files.json"),
])

COMPONENT_KEYS = ("model", "checkpoint", "diffusion_model", "vae", "clip_l", "clip_g",
                  "t5xxl", "llm", "llm_vision", "clip_vision", "taesd")


def load_packages():
    packages = {}
    if not os.path.isdir(PACKAGE_DIR):
        raise SystemExit(f"model_packages directory not found: {PACKAGE_DIR}")
    for name in sorted(os.listdir(PACKAGE_DIR)):
        if not name.lower().endswith(".json"):
            continue
        with open(os.path.join(PACKAGE_DIR, name), "r", encoding="utf-8-sig") as f:
            j = json.load(f)
        pid = j.get("id") or os.path.splitext(name)[0]
        packages[pid] = j
    return packages


def load_manifest():
    with open(MANIFEST_PATH, "r", encoding="utf-8-sig") as f:
        return json.load(f)


def component_paths(pkg):
    out = []
    for key in COMPONENT_KEYS:
        v = pkg.get(key)
        if isinstance(v, str) and v.strip():
            out.append((key, v.strip()))
    return out


def human(n):
    if n is None:
        return "?"
    n = float(n)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024 or unit == "TB":
            return f"{n:.2f} {unit}"
        n /= 1024.0
    return f"{n:.2f} TB"


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(4 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url, dest, size=None, sha256=None):
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    part = dest + ".part"
    have = os.path.getsize(part) if os.path.exists(part) else 0
    if size and have > size:
        os.remove(part)
        have = 0

    headers = {"User-Agent": "zSDCPP-LF/0.1 (python-urllib)"}
    if have > 0:
        headers["Range"] = f"bytes={have}-"

    req = urllib.request.Request(url, headers=headers)
    mode = "ab" if have > 0 else "wb"
    last_print = 0.0
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            status = getattr(resp, "status", 200)
            if have > 0 and status == 200:
                # Server ignored Range; restart.
                mode = "wb"
                have = 0
            total = resp.headers.get("Content-Length")
            total = int(total) + have if total and total.isdigit() else size
            with open(part, mode) as f:
                while True:
                    chunk = resp.read(1024 * 1024)
                    if not chunk:
                        break
                    f.write(chunk)
                    have += len(chunk)
                    now = time.time()
                    if now - last_print > 2.0:
                        last_print = now
                        pct = f"{have * 100.0 / total:5.1f}%" if total else "  ?  "
                        print(f"    {pct} {human(have)} / {human(total)}", flush=True)
    except urllib.error.HTTPError as e:
        raise SystemExit(f"download failed ({e.code}) {url}\n  dest: {dest}")
    except urllib.error.URLError as e:
        raise SystemExit(f"download failed ({e.reason}) {url}\n  dest: {dest}")

    os.replace(part, dest)
    if size and os.path.getsize(dest) != int(size):
        print(f"  warning: size mismatch, expected {size}, got {os.path.getsize(dest)}", flush=True)
    if sha256:
        print("    verifying sha256 ...", flush=True)
        got = sha256_file(dest)
        if got.lower() != sha256.lower():
            os.remove(dest)
            raise SystemExit(f"sha256 mismatch for {dest}\n  expected {sha256}\n  got      {got}")


def pick_url(entry, source):
    if source == "hf":
        url = entry.get("source_url") or entry.get("url")
    else:
        url = entry.get("url") or entry.get("source_url")
    if not url:
        raise SystemExit("manifest entry has neither url nor source_url")
    return url


def main():
    ap = argparse.ArgumentParser(description="Download zSDCPP-LF model packages")
    ap.add_argument("--dest", default=os.environ.get("ZSDCPP_MODELS", ""),
                    help="models root (default: ZSDCPP_MODELS or ./models under the repo root)")
    ap.add_argument("--models", default="", help="comma-separated package ids/aliases, or 'all'")
    ap.add_argument("--source", default=os.environ.get("ZSDCPP_MODEL_SOURCE", "modelscope"),
                    choices=["modelscope", "hf", "huggingface"], help="preferred mirror (default modelscope)")
    ap.add_argument("--list", action="store_true", help="list packages and exit")
    ap.add_argument("--check", action="store_true", help="only report what is present/missing")
    ap.add_argument("--force", action="store_true", help="download even when a file with the right size exists")
    args = ap.parse_args()
    if args.source == "huggingface":
        args.source = "hf"
    if not args.dest:
        repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        args.dest = os.path.join(repo_root, "models")

    packages = load_packages()
    manifest = load_manifest()
    files = manifest.get("files", {})

    if args.list:
        print(f"{'id':<18} {'family':<12} {'size':>10}  description")
        for pid, p in packages.items():
            paths = [pp for _, pp in component_paths(p)]
            total = sum(int(files.get(pp, {}).get("size") or 0) for pp in paths)
            print(f"{pid:<18} {p.get('family',''):<12} {human(total):>10}  {p.get('description','')}")
        print("\nAliases:")
        for pid, p in packages.items():
            if p.get("aliases"):
                print(f"  {pid}: {', '.join(p['aliases'])}")
        return 0

    # Resolve selection (ids + aliases).
    name_to_id = {}
    for pid, p in packages.items():
        name_to_id[pid.lower()] = pid
        for a in p.get("aliases") or []:
            name_to_id[str(a).lower()] = pid
    if args.models.strip().lower() == "all":
        selected = list(packages.keys())
    else:
        requested = [x.strip() for x in args.models.split(",") if x.strip()]
        if not requested:
            ap.error("--models is required (package id / alias, comma separated, or 'all'); use --list to see them")
        selected = []
        for r in requested:
            pid = name_to_id.get(r.lower())
            if not pid:
                raise SystemExit(f"unknown model package: {r} (use --list)")
            if pid not in selected:
                selected.append(pid)

    dest_root = os.path.abspath(args.dest)
    os.makedirs(dest_root, exist_ok=True)
    pkg_root = os.path.join(dest_root, "_zsd_packages")
    os.makedirs(pkg_root, exist_ok=True)

    missing_total = 0
    for pid in selected:
        p = packages[pid]
        comps = component_paths(p)
        print(f"\n== {pid} ({p.get('name', pid)}) family={p.get('family','')} ==")
        ok_all = True
        missing = False
        for key, rel in comps:
            entry = files.get(rel)
            if not entry:
                print(f"  [{key}] {rel}: NOT in scripts/model_files.json — skip")
                ok_all = False
                continue
            dest = os.path.join(dest_root, rel.replace("/", os.sep))
            want = int(entry.get("size") or 0)
            have = os.path.getsize(dest) if os.path.exists(dest) else -1
            state = "ok" if (have > 0 and (want == 0 or have == want)) else ("MISSING" if have < 0 else f"size mismatch ({have})")
            print(f"  [{key}] {rel}: {state} ({human(have if have > 0 else want)})", flush=True)
            if have > 0 and (want == 0 or have == want) and not args.force:
                continue
            missing = True
            missing_total += 1
            if args.check:
                ok_all = False
                continue
            print(f"    GET {pick_url(entry, args.source)}", flush=True)
            download(pick_url(entry, args.source), dest, want, entry.get("sha256"))
        # stage descriptor (idempotent, even in --check mode)
        dst_dir = os.path.join(pkg_root, pid)
        os.makedirs(dst_dir, exist_ok=True)
        dst_json = os.path.join(dst_dir, "zsd_model.json")
        shutil.copyfile(os.path.join(PACKAGE_DIR, pid + ".json"), dst_json)
        print(f"  descriptor -> {dst_json}")
        if args.check and not ok_all:
            print("  status: incomplete")

    if args.check:
        print(f"\n--check finished: {missing_total} file(s) missing")
        return 0 if missing_total == 0 else 2
    print(f"\ndone: {len(selected)} package(s), {missing_total} file(s) fetched into {dest_root}")
    return 0


if __name__ == "__main__":
    sys.exit(main())