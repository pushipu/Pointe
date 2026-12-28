#!/usr/bin/env python3
"""Provision pinned dkaraush/tinyasr runtime (libtinyasr.dylib) and support/model assets for Pointe."""
from __future__ import annotations

import argparse
import ctypes
import gzip
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ASSETS_ROOT = ROOT / "assets" / "tinyasr"
MANIFEST_PATH = ASSETS_ROOT / "manifest.json"
DEFAULT_CACHE_DIR = Path.home() / ".cache" / "pointe-tinyasr-src"


def run(cmd: list[str], cwd: Path | None = None, env: dict[str, str] | None = None) -> None:
    subprocess.run([str(c) for c in cmd], cwd=cwd, env=env, check=True)


def capture(cmd: list[str], cwd: Path | None = None) -> str:
    return subprocess.check_output([str(c) for c in cmd], cwd=cwd, text=True).strip()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def gunzip_file(src: Path, dst: Path) -> None:
    tmp = dst.with_suffix(dst.suffix + ".tmp")
    with gzip.open(src, "rb") as fin, tmp.open("wb") as fout:
        shutil.copyfileobj(fin, fout, length=1 << 20)
    tmp.replace(dst)


def ensure_upstream_checkout(repo_url: str, commit: str, cache_dir: Path, required_model_paths: list[str]) -> Path:
    cache_dir = cache_dir.expanduser().resolve()
    if not (cache_dir / ".git").exists():
        cache_dir.parent.mkdir(parents=True, exist_ok=True)
        run(["git", "clone", "--filter=blob:none", "--no-checkout", repo_url, str(cache_dir)])
    # Use sparse-checkout so git only fetches Rust source + required support/default model files
    # instead of downloading all 37 upstream language models (~1.6 GB).
    sparse_patterns = ["/*", "!/models/*"] + [f"/{p.lstrip('/')}" for p in required_model_paths]
    run(["git", "sparse-checkout", "set", "--no-cone", *sparse_patterns], cwd=cache_dir)
    current = ""
    try:
        current = capture(["git", "rev-parse", "HEAD"], cwd=cache_dir)
    except subprocess.CalledProcessError:
        pass
    if current != commit:
        run(["git", "fetch", "--depth", "1", "origin", commit], cwd=cache_dir)
        run(["git", "checkout", "--force", commit], cwd=cache_dir)
    return cache_dir


def build_dylib_for_target(src_dir: Path, rust_target: str, min_macos: str, out_path: Path) -> None:
    env = os.environ.copy()
    env["MACOSX_DEPLOYMENT_TARGET"] = min_macos
    # Ensure rustup/cargo from standard location are visible.
    cargo_bin = str(Path.home() / ".cargo" / "bin")
    if cargo_bin not in env.get("PATH", ""):
        env["PATH"] = f"{cargo_bin}:{env.get('PATH', '')}"

    run(
        [
            "cargo", "rustc", "--release",
            "--target", rust_target,
            "--features", "c-api",
            "--crate-type", "cdylib",
            "--",
            "-C", "link-arg=-Wl,-install_name,@rpath/libtinyasr.dylib",
        ],
        cwd=src_dir,
        env=env,
    )
    built = src_dir / "target" / rust_target / "release" / "libtinyasr.dylib"
    if not built.is_file():
        raise RuntimeError(f"Expected dylib missing at {built}")
    shutil.copy2(built, out_path)


def verify_dylib(dylib_path: Path, expected_abi: int, required_symbols: list[str], expected_arches: list[str]) -> None:
    lipo_info = capture(["lipo", "-info", str(dylib_path)])
    for arch in expected_arches:
        if arch not in lipo_info:
            raise RuntimeError(f"{dylib_path} missing expected arch '{arch}': {lipo_info}")

    otool_out = capture(["otool", "-L", str(dylib_path)])
    for line in otool_out.splitlines():
        stripped = line.strip()
        if not stripped or stripped.endswith(":"):
            continue
        dep = stripped.split(" ", 1)[0]
        if dep and dep != "@rpath/libtinyasr.dylib" and not dep.startswith("/usr/lib/"):
            raise RuntimeError(f"Unexpected non-system dynamic dependency in {dylib_path}: {dep}")

    host_arch = platform.machine()
    if host_arch in expected_arches:
        lib = ctypes.CDLL(str(dylib_path))
        for sym in required_symbols:
            if not hasattr(lib, sym):
                raise RuntimeError(f"Missing required symbol '{sym}' in {dylib_path}")
        lib.tinyasr_version.restype = ctypes.c_uint32
        abi = int(lib.tinyasr_version())
        if abi != expected_abi:
            raise RuntimeError(f"ABI mismatch: got {abi}, expected {expected_abi}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Provision pinned dkaraush/tinyasr runtime and assets for Pointe.")
    parser.add_argument("--universal", action="store_true", help="Build universal arm64 + x86_64 libtinyasr.dylib via lipo.")
    parser.add_argument("--runtime-only", action="store_true", help="Provision libtinyasr.dylib + VAD + tinypar only (omit default .tzf).")
    parser.add_argument("--cache-dir", type=Path, default=DEFAULT_CACHE_DIR, help="Cached git checkout directory for dkaraush/tinyasr.")
    parser.add_argument("--reuse-prebuilt", type=Path, default=None, help="Reuse an already-provisioned directory matching manifest.json.")
    parser.add_argument("--check", action="store_true", help="Verify already-provisioned artifacts without rebuilding.")
    args = parser.parse_args()

    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    version = manifest["version"]
    abi = int(manifest["abiVersion"])
    repo_url = manifest["upstream"]["repo"]
    commit = manifest["upstream"]["commit"]
    required_symbols = list(manifest["library"]["requiredSymbols"])
    out_dir = ASSETS_ROOT / version
    dylib_dst = out_dir / manifest["library"]["name"]

    host_arch = platform.machine()
    expected_arches = ["arm64", "x86_64"] if args.universal else [host_arch]

    if args.check:
        if not dylib_dst.is_file():
            raise RuntimeError(f"Missing {dylib_dst}. Run 'make provision-tinyasr' first.")
        verify_dylib(dylib_dst, abi, required_symbols, expected_arches)
        for name, meta in manifest["supportFiles"].items():
            target = out_dir / name
            if not target.is_file():
                if meta.get("optional"):
                    continue
                raise RuntimeError(f"Missing support file {target}")
            actual = sha256_file(target)
            if actual != meta["sha256"]:
                raise RuntimeError(f"SHA-256 mismatch for {target}: {actual} != {meta['sha256']}")
        if not args.runtime_only:
            dm = manifest["defaultModel"]
            model_path = out_dir / dm["fileName"]
            if model_path.is_file():
                actual = sha256_file(model_path)
                if actual != dm["sha256"]:
                    raise RuntimeError(f"SHA-256 mismatch for {model_path}: {actual} != {dm['sha256']}")
        print(f"Verified tinyasr artifacts in {out_dir.relative_to(ROOT)} (ABI v{abi}, arches={','.join(expected_arches)})")
        return 0

    out_dir.mkdir(parents=True, exist_ok=True)

    # Optional fast reuse from an existing locally built artifact directory (host-arch only unless universal matches).
    if args.reuse_prebuilt is not None:
        src_prebuilt = args.reuse_prebuilt.expanduser().resolve()
        src_dylib = src_prebuilt / "libtinyasr.dylib"
        if not src_dylib.is_file():
            raise RuntimeError(f"--reuse-prebuilt missing {src_dylib}")
        shutil.copy2(src_dylib, dylib_dst)
        verify_dylib(dylib_dst, abi, required_symbols, expected_arches)
        for name, meta in manifest["supportFiles"].items():
            src_f = src_prebuilt / name
            if src_f.is_file():
                dst_f = out_dir / name
                shutil.copy2(src_f, dst_f)
                actual = sha256_file(dst_f)
                if actual != meta["sha256"]:
                    raise RuntimeError(f"SHA-256 mismatch for {dst_f}: {actual} != {meta['sha256']}")
        if not args.runtime_only:
            dm = manifest["defaultModel"]
            src_m = src_prebuilt / dm["fileName"]
            if src_m.is_file():
                dst_m = out_dir / dm["fileName"]
                shutil.copy2(src_m, dst_m)
                actual = sha256_file(dst_m)
                if actual != dm["sha256"]:
                    raise RuntimeError(f"SHA-256 mismatch for {dst_m}: {actual} != {dm['sha256']}")
    else:
        required_paths = [meta["sourcePath"] for meta in manifest["supportFiles"].values()]
        if not args.runtime_only:
            required_paths.append(manifest["defaultModel"]["sourcePath"])
        src_dir = ensure_upstream_checkout(repo_url, commit, args.cache_dir, required_paths)

        with tempfile.TemporaryDirectory(prefix="pointe-tinyasr-build-") as tmp:
            tmp_dir = Path(tmp)
            if args.universal:
                arm_dylib = tmp_dir / "libtinyasr-arm64.dylib"
                x64_dylib = tmp_dir / "libtinyasr-x86_64.dylib"
                build_dylib_for_target(src_dir, "aarch64-apple-darwin", "14.0", arm_dylib)
                build_dylib_for_target(src_dir, "x86_64-apple-darwin", "14.0", x64_dylib)
                run(["lipo", "-create", str(arm_dylib), str(x64_dylib), "-output", str(dylib_dst)])
            else:
                rust_target = "aarch64-apple-darwin" if host_arch == "arm64" else "x86_64-apple-darwin"
                build_dylib_for_target(src_dir, rust_target, "14.0", dylib_dst)

        verify_dylib(dylib_dst, abi, required_symbols, expected_arches)

        for name, meta in manifest["supportFiles"].items():
            src_gz = src_dir / meta["sourcePath"]
            dst_f = out_dir / name
            gunzip_file(src_gz, dst_f)
            actual = sha256_file(dst_f)
            if actual != meta["sha256"]:
                raise RuntimeError(f"SHA-256 mismatch for {dst_f}: {actual} != {meta['sha256']}")

        if not args.runtime_only:
            dm = manifest["defaultModel"]
            src_gz = src_dir / dm["sourcePath"]
            dst_m = out_dir / dm["fileName"]
            gunzip_file(src_gz, dst_m)
            actual = sha256_file(dst_m)
            if actual != dm["sha256"]:
                raise RuntimeError(f"SHA-256 mismatch for {dst_m}: {actual} != {dm['sha256']}")

    receipt = {
        "version": version,
        "commit": commit,
        "abiVersion": abi,
        "architectures": expected_arches,
        "runtimeOnly": args.runtime_only,
    }
    (out_dir / "build-receipt.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    print(f"Provisioned tinyasr {version} into {out_dir.relative_to(ROOT)} (arches={','.join(expected_arches)}, runtimeOnly={args.runtime_only})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
