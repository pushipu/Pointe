<p align="center">
  <img src="docs/screenshots/icon.png" width="120" height="120" alt="Pointe app icon" />
</p>

<h1 align="center">Pointe</h1>

<p align="center">
  <strong>Living cursors for macOS.</strong><br />
  Handcrafted 24 fps hardware cursor packs paired with 120 Hz velocity-scaled trails, sparks, and kinetic gestures.
</p>

<p align="center">
  <a href="https://github.com/pushipu/Pointe/releases/latest"><img src="https://img.shields.io/github/v/release/pushipu/Pointe?style=flat-square&color=6d5efc" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-111318?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.2+" />
  <img src="https://img.shields.io/badge/Arch-Universal%20(arm64%20%2B%20x86__64)-2563eb?style=flat-square" alt="Universal binary" />
  <img src="https://img.shields.io/badge/Swift-5.9%20%C2%B7%20Zero%20Deps-f05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9" />
  <img src="https://img.shields.io/badge/Languages-14%20%2B%20RTL-0d9488?style=flat-square" alt="14 Languages" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-22c55e?style=flat-square" alt="MIT License" /></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/studio-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/studio-light.png" />
    <img src="docs/screenshots/studio-dark.png" width="900" alt="Pointe Studio" />
  </picture>
</p>

Pointe is a lightweight, native Swift/SwiftUI macOS app that replaces the real **hardware system cursor** with **24 fps animated pointer packs** and pairs them with **120 Hz volumetric light trails, tangential sparks, anchored Shake-to-Locate radar waves, kinetic magic gestures, and window-drag comets**.

It stays tucked quietly in your menu bar and opens into a fast, opaque **Pointe Studio** window whenever you want to browse packs, tune motion effects, switch optical sizes, or import your own cursors.

---

## Highlights

- **14 Built-in Cursor Packs (24 fps, 9 roles):**
  - **Winter Drop 2027 (4 packs):** *Frost Crystal*, *Winter Pine*, *Peppermint Swirl*, *Midnight Sparkler*.
  - **Signature & Minimal (10 packs):** *Magic Amanita*, *Cyberpunk RGB*, *Liquid Glass*, *Aurora Prism*, *Pixel Blade*, *Starlight Comet*, *Cat Paw*, *Neon Origami*, *Sakura Petal*, *Swiss Mono*.
- **Zero-Lag Hardware Pointers:** Registers animated sprites directly with macOS WindowServer (no lagging overlay pretending to be your cursor). Supports macOS 14.2+ including Tahoe / 27 alias keys (`ArrowS`, `IBeamS`).
- **3 Optical Cursor Sizes (`1×` / `2×` / `4×`):** Switch between `24 pt` (Standard), `48 pt` (Large), and `96 pt` (Giant) from the menu bar, Gallery hero stage, or Settings. All 4 Winter Drop packs ship dedicated simplified bold `1×` sprites alongside balanced `2×` and high-detail `4×` artwork.
- **Adaptive Contrast Rims & Stationary Spinner Lighting:**
  - Automatically evaluates perimeter and body luminance to apply a crisp frosted-white contour on dark sprites, an obsidian contour on light sprites, or a dual-contrast keyline on mid-tones.
  - Spinning `wait` cursors use flat-front artwork with world-space relighting and a stationary drop shadow so the light source stays fixed while the spinner rotates.
- **Crash-Safe Backup & Restore:** Saves your original Apple cursor sprites per boot session and automatically restores them on pause, reset, quit, or `SIGTERM`.
- **Volumetric Light & Kinetic Motion** *(every effect toggleable; respects macOS Reduce Motion)*:
  - **120 Hz Speed-Responsive Silk Trail:** Silhouette-projected volumetric ribbon tuned to your active pack's palette (with adaptive contrast for monochrome packs) that stays compact during slow aiming (`10–25 pt`), glides smoothly at everyday speeds (`~55–95 pt`), stretches up to `290 pt` on fast sweeps, and surges to `360 pt` on sharp whips.
  - **Flashes & Sparks:** Brisk sweeps shed rotated mini-cursor sparks; sharp turns fling bursts tangentially along your incoming momentum vector; ordinary clicks stay clean and distraction-free.
  - **World-Anchored Shake to Locate:** Converging radar waves lock onto the screen coordinate where you shook the cursor and collapse calmly into that fixed point with an arrival ping instead of jumping around with the pointer.
  - **Kinetic Magic Gestures** (*Portal*, *Infinity*, *Lightning*, *Star*) drawn without clicking — driven by closed-form 2D physics (inertial drift, spring-overshoot pop-in, velocity stretch, rotational inertia, ballistic sparks, unique procedural seeds per trigger, and lightning snapping onto the actual `Z`-bolt you draw).
  - **Window Drag Trail:** Soft volumetric comet glowing behind dragged macOS windows.
  - **Screen Recording Privacy:** Toggle to hide overlays and suspend custom cursors during captures or recordings.
- **Create Your Own Packs (No API Key Needed):**
  - Copy a tailored prompt straight into ChatGPT, Gemini, or Claude.
  - Drop a `.zip` archive, folder of PNGs, or a single `2×2` sprite sheet (`PNG`, `JPG`, `WebP`). Pointe removes uniform backgrounds, calibrates hotspots, extracts a trail palette, and synthesizes the remaining 5 auxiliary roles automatically.
- **14 Languages + Full RTL:** English, Русский, Español, Français, Deutsch, Italiano, Português (Brasil), Polski, Türkçe, 简体中文, 繁體中文, 日本語, 한국어, and العربية — instant switching without restarting.
- **Zero External Dependencies:** Pure Swift 5.9, SwiftUI, AppKit, CoreGraphics, and QuartzCore.

---

## Showcase

### All 14 Built-in Packs (Dark & Light)

<p align="center">
  <img src="docs/screenshots/packs-showcase.png" width="880" alt="All 14 Pointe cursor packs on dark and light backgrounds" />
</p>

### Velocity-Scaled Trail & Kinetic Gestures

<table>
  <tr>
    <td align="center" width="52%">
      <img src="docs/screenshots/trail-speeds.png" alt="Speed-responsive cursor trail from slow aiming to fast whip" /><br />
      <sub>Slow aiming (120 pt/s) → medium (800 pt/s) → fast (2400 pt/s) → whip boost (3600 pt/s)</sub>
    </td>
    <td align="center" width="48%">
      <img src="docs/screenshots/kinetics.png" alt="Unique kinetic gesture variants and anchored Shake-to-Locate radar" /><br />
      <sub>Three distinct seeded triggers per gesture + world-anchored Shake-to-Locate</sub>
    </td>
  </tr>
</table>

---

## Requirements

- **macOS 14.2** or newer (Universal binary: Apple Silicon & Intel).
- Because Pointe replaces the real system-wide macOS cursor via `SkyLight`/`HIServices` (similar to *Mousecape*), it is distributed outside the Mac App Store as a standalone `.dmg`.
- If you enabled custom pointer colors in **System Settings → Accessibility → Display → Pointer**, macOS periodically resets custom cursors — click **Reset Colors** there for the best experience.

---

## Installation

1. Download the latest `Pointe-<version>.dmg` (or `.zip`) from [**GitHub Releases**](https://github.com/pushipu/Pointe/releases/latest).
2. Drag **Pointe.app** into **Applications**.
3. Launch **Pointe** — it opens **Pointe Studio** and stays accessible from your menu bar.

### First Launch (Ad-Hoc / Unsigned Build)

Releases without an Apple Developer ID signature are ad-hoc signed, so macOS Gatekeeper will warn on first launch. To allow Pointe:

1. Try opening **Pointe.app** once, then open **System Settings → Privacy & Security** and click **Open Anyway**, **or**
2. Clear the quarantine attribute in Terminal after copying to `/Applications`:

```bash
xattr -dr com.apple.quarantine /Applications/Pointe.app
```

---

## Building from Source

```bash
git clone https://github.com/pushipu/Pointe.git
cd Pointe

make test-headless   # 14-locale parity + debug build + unit tests + isolated --check-standalone
make dist            # release dist/Pointe.app for host architecture (ad-hoc signed by default)
make dmg             # release dist/Pointe.app + .dmg + .zip + .sha256 (host architecture)
make dmg-universal   # universal (arm64 + x86_64) .app + .dmg + .zip + .sha256
```

### Signing & Notarizing a Public Release

```bash
export POINTE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export POINTE_BUNDLE_ID="io.pointe.mac"
export NOTARY_PROFILE="your-notarytool-profile"

make dmg-universal
make notarize
```

Regenerating `Resources/AppIcon.icns` from `Resources/AppIcon-source.png` requires Python 3 + Pillow:

```bash
make icon
```

---

## Custom Pack Format

Drop either:
- A **`.zip`** archive or **folder** containing `arrow.png`, `pointingHand.png`, `iBeam.png`, `wait.png` (plus optional `manifest.json`, `openHand.png`, `closedHand.png`, `resizeH.png`, `resizeV.png`, `crosshair.png`, and optional optical-size variants in `1x/` / `2x/` / `4x/` folders or suffixed `_1x.png` / `_4x.png`), **or**
- A single square **`2×2` sprite sheet** (top-left `arrow`, top-right `pointingHand`, bottom-left `iBeam`, bottom-right `wait`) on a transparent or flat solid background.

---

## Contributing & Support

- See [CONTRIBUTING.md](CONTRIBUTING.md) for development and translation guidelines, and [CHANGELOG.md](CHANGELOG.md) for release history.
- Found a bug or have a pack idea? Open an [issue](https://github.com/pushipu/Pointe/issues).
- Pointe is free and open source under the [MIT License](LICENSE). If it makes your Mac feel a little more joyful, consider starring the repository, sharing a custom cursor pack, or supporting future seasonal drops *(donation links coming soon — see `.github/FUNDING.yml` and [`Sources/Pointe/PointeLinks.swift`](Sources/Pointe/PointeLinks.swift))*.
