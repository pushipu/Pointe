#!/usr/bin/env python3
"""Verify 100% key parity, valid syntax, and matching format specifiers across all 14 Pointe locales."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "Sources/PointeCore/Resources"
LOCALES = [
    "en", "ru", "es", "fr", "de", "it", "pt-BR", "pl", "tr",
    "zh-Hans", "zh-Hant", "ja", "ko", "ar",
]
SPEC_RE = re.compile(r"%(?:\d+\$)?(?:ld|d|@|f|\.\d+f)")


def load_strings(path: Path) -> dict[str, str]:
    raw = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", str(path)])
    data = plistlib.loads(raw)
    if not isinstance(data, dict):
        raise ValueError(f"{path} did not decode to a dictionary")
    return data


def spec_signature(value: str) -> list[str]:
    return sorted(SPEC_RE.findall(value))


def main() -> int:
    en_path = RES / "en.lproj/Localizable.strings"
    if not en_path.is_file():
        print(f"ERROR: missing canonical {en_path}", file=sys.stderr)
        return 1

    en = load_strings(en_path)
    expected_keys = set(en.keys())
    failed = False

    for locale in LOCALES:
        path = RES / f"{locale}.lproj/Localizable.strings"
        if not path.is_file():
            print(f"ERROR: missing {path}", file=sys.stderr)
            failed = True
            continue
        try:
            table = load_strings(path)
        except Exception as exc:
            print(f"ERROR: invalid {path}: {exc}", file=sys.stderr)
            failed = True
            continue

        keys = set(table.keys())
        missing = sorted(expected_keys - keys)
        extra = sorted(keys - expected_keys)
        if missing:
            print(f"ERROR: {locale} missing {len(missing)} keys: {missing[:10]}", file=sys.stderr)
            failed = True
        if extra:
            print(f"ERROR: {locale} has {len(extra)} extra keys: {extra[:10]}", file=sys.stderr)
            failed = True

        for key in sorted(expected_keys & keys):
            val = table[key]
            if not isinstance(val, str) or not val.strip():
                print(f"ERROR: {locale}.{key} is empty", file=sys.stderr)
                failed = True
            elif spec_signature(val) != spec_signature(en[key]):
                print(
                    f"ERROR: {locale}.{key} format specifier mismatch: {spec_signature(val)} vs en {spec_signature(en[key])}",
                    file=sys.stderr,
                )
                failed = True

    if failed:
        return 1
    print(f"Localization OK: {len(LOCALES)} locales × {len(expected_keys)} keys verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
