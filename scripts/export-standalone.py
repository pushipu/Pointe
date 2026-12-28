#!/usr/bin/env python3
"""Export Pointe as a clean standalone directory (and optionally initialize a fresh git repo)."""
from __future__ import annotations

import argparse
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
EXCLUDED_DIRS = {".git", ".build", ".swiftpm", "dist", "DerivedData", "__pycache__"}
EXCLUDED_FILES = {".DS_Store"}
EXCLUDED_SUFFIXES = {".dylib", ".tzf", ".onnx", ".tpar"}


def copy_clean_tree(src: Path, dst: Path, force: bool) -> int:
    if dst.exists():
        if not force:
            raise RuntimeError(f"Destination already exists: {dst} (pass --force to replace)")
        shutil.rmtree(dst)
    dst.mkdir(parents=True, exist_ok=True)

    copied = 0
    for item in sorted(src.rglob("*")):
        rel = item.relative_to(src)
        if any(part in EXCLUDED_DIRS for part in rel.parts):
            continue
        if len(rel.parts) >= 3 and rel.parts[0] == "assets" and rel.parts[1] == "tinyasr":
            if rel.parts[2] not in {"manifest.json", "README.md"}:
                continue
        if item.name in EXCLUDED_FILES or item.suffix in EXCLUDED_SUFFIXES:
            continue
        target = dst / rel
        if item.is_dir():
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(item, target)
            copied += 1
    return copied


def run(cmd: list[str], cwd: Path) -> None:
    subprocess.run(cmd, cwd=cwd, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Export clean standalone Pointe repo for GitHub.")
    parser.add_argument("destination", type=Path, help="Target directory, e.g. ~/Repos/Pointe")
    parser.add_argument("--force", action="store_true", help="Overwrite destination if it already exists")
    parser.add_argument("--init-git", action="store_true", help="Initialize a fresh git repo with an initial commit")
    parser.add_argument("--branch", default="main", help="Initial branch name (default: main)")
    parser.add_argument("--remote", default="https://github.com/pushipu/Pointe.git", help="Origin remote URL")
    parser.add_argument("--commit-message", default="feat: initial public release of Pointe v1.0.0")
    parser.add_argument("--tag", default=None, help="Optional annotated tag to create (e.g. v1.0.0)")
    parser.add_argument("--copy-release-to", type=Path, default=None,
                        help="Optional path to copy built dist/Pointe-*.{dmg,zip,sha256} artifacts")
    args = parser.parse_args()

    dst = args.destination.expanduser().resolve()
    if dst == ROOT or ROOT in dst.parents:
        raise RuntimeError(f"Refusing to export inside source tree: {dst}")

    count = copy_clean_tree(ROOT, dst, force=args.force)
    print(f"Exported {count} files to {dst}")

    if args.init_git:
        run(["git", "init", "-b", args.branch], cwd=dst)
        run(["git", "add", "-A"], cwd=dst)
        run(["git", "commit", "-m", args.commit_message], cwd=dst)
        if args.remote:
            run(["git", "remote", "add", "origin", args.remote], cwd=dst)
        if args.tag:
            run(["git", "tag", "-a", args.tag, "-m", f"Pointe {args.tag}"], cwd=dst)
        print(f"Initialized git repository on branch '{args.branch}' (origin -> {args.remote})")

    if args.copy_release_to:
        out = args.copy_release_to.expanduser().resolve()
        out.mkdir(parents=True, exist_ok=True)
        dist = ROOT / "dist"
        for pattern in ("Pointe-*.dmg", "Pointe-*.dmg.sha256", "Pointe-*.zip", "Pointe-*.zip.sha256"):
            for artifact in sorted(dist.glob(pattern)):
                shutil.copy2(artifact, out / artifact.name)
                print(f"Copied release artifact: {out / artifact.name}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
