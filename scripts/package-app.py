#!/usr/bin/env python3
"""Build, assemble, sign, and optionally archive Pointe.app (.zip + .dmg + .sha256)."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RESOURCES = ROOT / "Resources"
DIST = ROOT / "dist"


def run(*args, cwd=ROOT):
    subprocess.run([str(a) for a in args], cwd=cwd, check=True)


def capture(*args, cwd=ROOT) -> str:
    return subprocess.check_output([str(a) for a in args], cwd=cwd, text=True).strip()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    digest = h.hexdigest()
    path.with_suffix(path.suffix + ".sha256").write_text(f"{digest}  {path.name}\n", encoding="utf-8")
    return digest


def bundle_tinyasr_assets(contents: Path, runtime_only: bool, identity: str) -> bool:
    manifest_path = ROOT / "assets" / "tinyasr" / "manifest.json"
    if not manifest_path.is_file():
        return False
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    version = manifest.get("version", "")
    src_dir = ROOT / "assets" / "tinyasr" / version
    dylib_src = src_dir / "libtinyasr.dylib"
    if not dylib_src.is_file():
        print("Note: assets/tinyasr not provisioned; packaging Pointe.app without bundled tinyasr runtime.")
        return False

    frameworks = contents / "Frameworks"
    tinyasr_res = contents / "Resources" / "tinyasr"
    frameworks.mkdir(parents=True, exist_ok=True)
    tinyasr_res.mkdir(parents=True, exist_ok=True)

    dylib_dst = frameworks / "libtinyasr.dylib"
    shutil.copy2(dylib_src, dylib_dst)

    # Sign embedded dylib before outer bundle signing so hardened runtime validation succeeds.
    sign_dylib = ["codesign", "--force", "--sign", identity]
    if identity != "-":
        sign_dylib += ["--options", "runtime", "--timestamp"]
    sign_dylib.append(str(dylib_dst))
    run(*sign_dylib)

    bundled_files = ["libtinyasr.dylib"]
    for name in ("silero_vad.onnx", "tinypar.tpar"):
        src = src_dir / name
        if src.is_file():
            shutil.copy2(src, tinyasr_res / name)
            bundled_files.append(name)

    if not runtime_only:
        for tzf in sorted(src_dir.glob("*.tzf")):
            shutil.copy2(tzf, tinyasr_res / tzf.name)
            bundled_files.append(tzf.name)

    print(f"Embedded tinyasr {version}: {', '.join(bundled_files)}")
    return True


def build_app(config: str, version: str | None, build_num: str | None, bundle_id: str | None, identity: str, make_dmg: bool, make_zip: bool, skip_build: bool, universal: bool = False, runtime_only_asr: bool = False):
    swift_flags = ["swift", "build", "--disable-sandbox", "-c", config]
    if universal:
        swift_flags += ["--arch", "arm64", "--arch", "x86_64"]

    if not skip_build:
        run(*swift_flags, "--jobs", "2")

    build_dir = Path(capture(*swift_flags, "--show-bin-path"))
    executable = build_dir / "Pointe"
    if not executable.is_file():
        raise RuntimeError(f"Built executable missing at {executable}")

    DIST.mkdir(parents=True, exist_ok=True)
    app_path = DIST / "Pointe.app"
    with tempfile.TemporaryDirectory(prefix=".pointe-stage-", dir=DIST) as tmp:
        staged = Path(tmp) / "Pointe.app"
        contents = staged / "Contents"
        macos = contents / "MacOS"
        res = contents / "Resources"
        macos.mkdir(parents=True)
        res.mkdir(parents=True)

        shutil.copy2(executable, macos / "Pointe")

        # Copy SwiftPM resource bundles (Pointe_PointeCore.bundle, etc.)
        for bundle in sorted(build_dir.glob("Pointe_*.bundle")):
            shutil.copytree(bundle, res / bundle.name, symlinks=True)

        icns = RESOURCES / "AppIcon.icns"
        if icns.is_file():
            shutil.copy2(icns, res / "AppIcon.icns")

        preview = ROOT / "Sources/PointeCore/Resources/AppIconPreview.png"
        if preview.is_file():
            shutil.copy2(preview, res / "AppIconPreview.png")

        info = plistlib.loads((RESOURCES / "Info.plist").read_bytes())
        if version:
            info["CFBundleShortVersionString"] = version
        if build_num:
            info["CFBundleVersion"] = build_num
        if bundle_id:
            info["CFBundleIdentifier"] = bundle_id
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        (contents / "PkgInfo").write_bytes(b"APPL????")

        bundle_tinyasr_assets(contents, runtime_only=runtime_only_asr, identity=identity)

        # Sign application bundle (ad-hoc "-" for local builds, Developer ID + hardened runtime when provided).
        # libtinyasr.dylib is signed explicitly inside bundle_tinyasr_assets so app entitlements never leak onto it.
        entitlements = RESOURCES / "Pointe.entitlements"
        sign_cmd = ["codesign", "--force", "--sign", identity]
        if identity != "-":
            sign_cmd += ["--options", "runtime", "--timestamp", "--entitlements", str(entitlements)]
        sign_cmd.append(str(staged))
        run(*sign_cmd)
        run("codesign", "--verify", "--deep", "--strict", str(staged))

        if app_path.exists():
            shutil.rmtree(app_path)
        staged.rename(app_path)

    short_ver = plistlib.loads((app_path / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    print(f"Built {app_path.relative_to(ROOT)} (version {short_ver}, sign={identity})")

    if make_zip:
        zip_path = DIST / f"Pointe-{short_ver}.zip"
        if zip_path.exists():
            zip_path.unlink()
        run("ditto", "-c", "-k", "--keepParent", str(app_path), str(zip_path))
        digest = sha256_file(zip_path)
        print(f"Created {zip_path.relative_to(ROOT)} ({zip_path.stat().st_size // 1024} KB, sha256={digest[:12]}…)")

    if make_dmg:
        dmg_path = DIST / f"Pointe-{short_ver}.dmg"
        if dmg_path.exists():
            dmg_path.unlink()
        with tempfile.TemporaryDirectory(prefix=".pointe-dmg-", dir=DIST) as tmp:
            dmg_root = Path(tmp) / "Pointe"
            dmg_root.mkdir()
            shutil.copytree(app_path, dmg_root / "Pointe.app", symlinks=True)
            os.symlink("/Applications", dmg_root / "Applications")
            run(
                "hdiutil", "create",
                "-volname", "Pointe",
                "-srcfolder", str(dmg_root),
                "-ov", "-format", "UDZO",
                str(dmg_path),
            )
        digest = sha256_file(dmg_path)
        print(f"Created {dmg_path.relative_to(ROOT)} ({dmg_path.stat().st_size // 1024} KB, sha256={digest[:12]}…)")


def main() -> int:
    parser = argparse.ArgumentParser(description="Package Pointe.app for macOS.")
    parser.add_argument("--config", choices=["debug", "release"], default="release")
    parser.add_argument("--version", default=os.environ.get("POINTE_VERSION"))
    parser.add_argument("--build", default=os.environ.get("POINTE_BUILD"))
    parser.add_argument("--bundle-id", default=os.environ.get("POINTE_BUNDLE_ID"))
    parser.add_argument("--identity", default=os.environ.get("POINTE_SIGN_IDENTITY", "-"))
    parser.add_argument("--dmg", action="store_true")
    parser.add_argument("--zip", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--universal", action="store_true", help="Build a universal arm64 + x86_64 binary.")
    parser.add_argument("--runtime-only-asr", action="store_true", help="Embed libtinyasr.dylib + VAD + tinypar without bundling .tzf language packs.")
    args = parser.parse_args()
    build_app(args.config, args.version, args.build, args.bundle_id, args.identity, args.dmg, args.zip, args.skip_build, args.universal, args.runtime_only_asr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
