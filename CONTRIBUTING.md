# Contributing to Pointe

Thanks for your interest in contributing to **Pointe**!

## Development Setup

- macOS **14.2+**
- Xcode / Swift **5.9+** (no external packages or CocoaPods needed)
- Python 3 (for packaging and localization checks; optional Pillow for regenerating `AppIcon.icns`)

```bash
make build           # debug build
make test-headless   # 14-locale parity check + unit tests + isolated --check-standalone
make dist            # release dist/Pointe.app (ad-hoc signed)
make dmg             # release .app + .dmg + .zip + .sha256 (host arch)
make dmg-universal   # universal arm64 + x86_64 release bundle
```

> **Note:** Launching `Pointe.app` replaces your active macOS cursor until you pause or quit it. Use `make test-headless` (and `.build/debug/Pointe --render-snapshots <dir>`) for automated checks without touching the system cursor.

## Making Changes

- Keep commits small, focused, and clearly described (`feat:`, `fix:`, `perf:`, `docs:`, `refactor:`, `test:`).
- Always run `make test-headless` before opening a pull request.
- Keep `Pointe` free of third-party dependencies and personal signing identifiers or secrets.
- Respect `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` in all new visual effects.

## Translations

Localization tables live in `Sources/PointeCore/Resources/<locale>.lproj/Localizable.strings` (14 locales, including RTL Arabic `ar`).

After editing strings, verify key and format-specifier parity across all locales:

```bash
make test-l10n
```

## Reporting Bugs & Suggesting Packs

Please use the GitHub issue templates so reports include your macOS version, chip architecture, and reproduction steps.
