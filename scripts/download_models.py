#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Download zSDCPP-LF model packages (Stable Diffusion / FLUX / Z-Image / Qwen-Image ...).

Source of truth
  * model_packages/<id>.json   one package descriptor per model family (70 families,
                               142 files across PassByYou888/sd-models, sd-models-batch2
                               and sd-models-batch3 on ModelScope)
  * scripts/model_files.json   per-file manifest (ModelScope direct URL + hf-mirror fallback,
                               size / sha256, batch3 neutral remote path mapping)

Layout written under --dest (the service models root):
    <dest>/<component path>              e.g. sd/sd-turbo/sd_turbo.safetensors, shared/ae.safetensors
    <dest>/_zsd_packages/<id>/zsd_model.json   all catalog descriptors are seeded on every run

Usage
    python scripts/download_models.py --list
    python scripts/download_models.py --dest ./models --models sd-turbo
    python scripts/download_models.py --dest ./models --models flux1-dev --source modelscope
    python scripts/download_models.py --dest ./models --models all --source modelscope
    python scripts/download_models.py --dest ./models --models sd-turbo --check
"""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import shutil
import sys
import tempfile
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
# installed folder (download_models.py + model_packages/ + scripts/model_files.json).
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
        j["_file"] = name
        packages[pid] = j
    return packages


def load_manifest():
    with open(MANIFEST_PATH, "r", encoding="utf-8-sig") as f:
        return json.load(f)


def package_files(pkg):
    """All relative model files required by a package (own weights + shared deps)."""
    out = []
    listed = pkg.get("files")
    if isinstance(listed, list):
        for v in listed:
            if isinstance(v, str) and v.strip() and v.strip() not in out:
                out.append(v.strip())
    for key in COMPONENT_KEYS:
        v = pkg.get(key)
        if isinstance(v, str) and v.strip() and v.strip() not in out:
            out.append(v.strip())
    return out


def package_component_paths(pkg):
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


@contextlib.contextmanager
def file_lock(path):
    """Cross-process lock for one destination file.  Shared components (e.g.
    shared/ae.safetensors) are referenced by several model packages; concurrent
    background downloads must not write the same .part file at the same time."""
    # Keep lock files in the OS temp directory so model folders stay clean.
    lock_dir = os.path.join(tempfile.gettempdir(), "zsd_download_locks")
    os.makedirs(lock_dir, exist_ok=True)
    key = hashlib.sha1(os.path.abspath(path).encode("utf-8")).hexdigest()
    lock_path = os.path.join(lock_dir, key + ".lock")
    f = open(lock_path, "a+b")
    try:
        if os.name == "nt":
            import msvcrt
            if os.path.getsize(lock_path) == 0:
                f.write(b"\0")
                f.flush()
            while True:
                try:
                    f.seek(0)
                    msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
                    break
                except OSError:
                    time.sleep(0.5)
            try:
                yield
            finally:
                try:
                    f.seek(0)
                    msvcrt.locking(f.fileno(), msvcrt.LK_UNLCK, 1)
                except OSError:
                    pass
        else:
            import fcntl
            fcntl.flock(f.fileno(), fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(f.fileno(), fcntl.LOCK_UN)
    finally:
        f.close()


def download_once(url, dest, size=None, sha256=None, force=False):
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with file_lock(dest + ".lock"):
        # Another model package may have finished downloading this shared file
        # while we waited for the lock.
        if os.path.exists(dest) and not force:
            have_dest = os.path.getsize(dest)
            if size is None or int(size) == 0 or have_dest == int(size):
                print(f"    already present ({human(have_dest)}), skip", flush=True)
                return
        part = dest + ".part"
        have = os.path.getsize(part) if os.path.exists(part) else 0
        if size and have > size:
            os.remove(part)
            have = 0

        headers = {"User-Agent": "zSDCPP-LF/2.2 (python-urllib)"}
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
            raise RuntimeError(f"HTTP {e.code}") from e
        except urllib.error.URLError as e:
            raise RuntimeError(str(e.reason)) from e

        os.replace(part, dest)
        if size and os.path.getsize(dest) != int(size):
            print(f"  warning: size mismatch, expected {size}, got {os.path.getsize(dest)}", flush=True)
        if sha256:
            print("    verifying sha256 ...", flush=True)
            got = sha256_file(dest)
            if got.lower() != sha256.lower():
                os.remove(dest)
                raise RuntimeError(f"sha256 mismatch\n  expected {sha256}\n  got      {got}")


def pick_urls(entry, source):
    ms = entry.get("url") or ""
    hf = entry.get("source_url") or ""
    ordered = [ms, hf] if source != "hf" else [hf, ms]
    out = []
    for u in ordered:
        if u and u not in out:
            out.append(u)
    if not out:
        raise RuntimeError("manifest entry has neither ModelScope url nor source_url")
    return out


def download_with_fallback(entry, source, dest, size=None, sha256=None, force=False):
    urls = pick_urls(entry, source)
    last = None
    for idx, url in enumerate(urls):
        label = "ModelScope" if "modelscope.cn" in url else "hf-mirror"
        print(f"    GET [{label}] {url}", flush=True)
        try:
            download_once(url, dest, size, sha256, force=force)
            return
        except RuntimeError as e:
            last = e
            if idx + 1 < len(urls):
                print(f"    {label} 失败（{e}），切换备用源重试 ...", flush=True)
            else:
                raise SystemExit(f"download failed: {e}\n  dest: {dest}")
    raise SystemExit(f"download failed: {last}\n  dest: {dest}")


def seed_catalog(dest_root, packages):
    """Stage every catalog descriptor under <dest>/_zsd_packages so the service
    lists models that have not been downloaded yet (status = 未下载, downloadable)."""
    pkg_root = os.path.join(dest_root, "_zsd_packages")
    os.makedirs(pkg_root, exist_ok=True)
    count = 0
    for pid, p in packages.items():
        dst_dir = os.path.join(pkg_root, pid)
        os.makedirs(dst_dir, exist_ok=True)
        dst_json = os.path.join(dst_dir, "zsd_model.json")
        src = os.path.join(PACKAGE_DIR, p.get("_file") or (pid + ".json"))
        try:
            if os.path.exists(dst_json) and os.path.getsize(dst_json) == os.path.getsize(src):
                continue
            tmp_json = dst_json + f".tmp{os.getpid()}"
            try:
                shutil.copyfile(src, tmp_json)
                os.replace(tmp_json, dst_json)
            finally:
                if os.path.exists(tmp_json):
                    try:
                        os.remove(tmp_json)
                    except OSError:
                        pass
            count += 1
        except OSError as e:
            print(f"  warning: cannot seed descriptor {pid}: {e}", flush=True)
    return count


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
        print(f"{'id':<28} {'kind':<10} {'files':>5} {'size':>10}  description")
        for pid, p in packages.items():
            paths = package_files(p)
            total = sum(int(files.get(pp, {}).get("size") or 0) for pp in paths)
            desc = (p.get("description") or "").replace("\n", " ")
            print(f"{pid:<28} {p.get('kind','image'):<10} {len(paths):>5} {human(total):>10}  {desc}")
        print(f"\n{len(packages)} packages, {len(files)} files in scripts/model_files.json")
        print("Aliases:")
        any_alias = False
        for pid, p in packages.items():
            if p.get("aliases"):
                any_alias = True
                print(f"  {pid}: {', '.join(p['aliases'])}")
        if not any_alias:
            print("  (none)")
        return 0

    # Resolve selection (ids + aliases).
    name_to_id = {}
    for pid, p in packages.items():
        name_to_id[pid.lower()] = pid
        for a in p.get("aliases") or []:
            name_to_id[str(a).lower()] = pid
    if args.models.strip().lower() == "all" or (args.check and not args.models.strip()):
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
    seeded = seed_catalog(dest_root, packages)
    if seeded:
        print(f"catalog seeded: {seeded} descriptor(s) -> {os.path.join(dest_root, '_zsd_packages')}")

    missing_total = 0
    failed_total = 0
    for pid in selected:
        p = packages[pid]
        comps = package_files(p)
        print(f"\n== {pid} ({p.get('name', pid)}) kind={p.get('kind', 'image')} files={len(comps)} ==")
        ok_all = True
        for rel in comps:
            entry = files.get(rel)
            if not entry:
                print(f"  {rel}: NOT in scripts/model_files.json — skip")
                ok_all = False
                continue
            dest = os.path.join(dest_root, rel.replace("/", os.sep))
            want = int(entry.get("size") or 0)
            have = os.path.getsize(dest) if os.path.exists(dest) else -1
            if have > 0 and (want == 0 or have == want) and not args.force:
                print(f"  {rel}: ok ({human(have)})", flush=True)
                continue
            state = "MISSING" if have < 0 else (
                "ok" if (have > 0 and (want == 0 or have == want)) else f"size mismatch ({have})")
            print(f"  {rel}: {state} ({human(have if have > 0 else want)})", flush=True)
            ok_all = False
            missing_total += 1
            if args.check:
                continue
            try:
                download_with_fallback(entry, args.source, dest, want, entry.get("sha256"), force=args.force)
            except SystemExit as e:
                print(f"  [失败] {rel}: {e}", flush=True)
                failed_total += 1
                continue
            print(f"  {rel}: 完成", flush=True)
            ok_all = True  # re-evaluated below if a later file fails
        if not args.check:
            # Exact final status: every required file must exist with the right size.
            ok_all = True
            for rel in comps:
                entry = files.get(rel)
                if not entry:
                    ok_all = False
                    continue
                dest = os.path.join(dest_root, rel.replace("/", os.sep))
                want = int(entry.get("size") or 0)
                have = os.path.getsize(dest) if os.path.exists(dest) else -1
                if not (have > 0 and (want == 0 or have == want)):
                    ok_all = False
                    break
        if args.check and not ok_all:
            print("  status: incomplete")
        elif not args.check:
            print("  status: " + ("ok" if ok_all else "incomplete"))

    if args.check:
        print(f"\n--check finished: {missing_total} file(s) missing across {len(selected)} package(s)")
        return 0 if missing_total == 0 else 2
    print(f"\ndone: {len(selected)} package(s), {missing_total} file(s) needed, {failed_total} failed into {dest_root}")
    return 0 if failed_total == 0 else 1


if __name__ == "__main__":
    sys.exit(main())