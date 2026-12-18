# Pointe v1.0.0 — Living Cursors for macOS

First public release of **Pointe** (`1.0.0`, build `13`) — a lightweight, native Swift/SwiftUI macOS app that replaces the real hardware cursor with handcrafted **24 fps animated pointer packs** and pairs them with **120 Hz kinetic light effects**.

## Highlights

- **14 Built-in Cursor Packs (24 fps, 9 roles):**
  - **Winter Drop 2027 (4 packs):** *Frost Crystal*, *Winter Pine*, *Peppermint Swirl*, *Midnight Sparkler* — with dedicated optical-size artwork for `1×`, `2×`, and `4×`.
  - **Signature & Minimal (10 packs):** *Magic Amanita*, *Cyberpunk RGB*, *Liquid Glass*, *Aurora Prism*, *Pixel Blade*, *Starlight Comet*, *Cat Paw*, *Neon Origami*, *Sakura Petal*, *Swiss Mono*.
- **Zero-Lag Hardware Pointers:** Registers animated sprites directly with macOS WindowServer (`SkyLight`/`HIServices`), including macOS Tahoe / 27 alias keys (`ArrowS`, `IBeamS`).
- **3 Optical Sizes (`1×` / `2×` / `4×`):** `24 pt`, `48 pt`, and `96 pt`, plus adaptive contrast rims and stationary lighting/shadows on spinning `wait` cursors.
- **Crash-Safe Backup & Restore:** Saves your original Apple cursor sprites per boot session and automatically restores them on pause, reset, quit, or `SIGTERM`.
- **120 Hz Volumetric Light & Kinetic Motion** *(all toggleable, respects Reduce Motion)*:
  - **Speed-responsive silk trail** (`10–360 pt` velocity + acceleration curve, silhouette-projected width, adaptive contrast for monochrome packs).
  - **Flashes & sparks** on brisk sweeps, sharp turns (tangential-inertia corner bursts), and fast whips — ordinary clicks stay calm.
  - **World-anchored Shake to Locate** radar waves that lock onto the shake centroid and collapse into that fixed screen coordinate with an arrival ping.
  - **Kinetic magic gestures** (*Portal*, *Infinity*, *Lightning*, *Star*) with inertial drift, spring pop-in, velocity stretch, rotational inertia, ballistic sparks, unique procedural seeds, and lightning snapping to the drawn `Z`-bolt.
  - **Window drag trail** and **screen-recording privacy** toggle.
- **Create Your Own Packs (No API Key):** Built-in prompt generator for ChatGPT/Gemini/Claude + drag-and-drop import for `.zip`, folders, or `2×2` sprite sheets.
- **14 Languages + RTL Arabic:** Instant switching without restarting.
- **Zero External Dependencies:** Pure Swift 5.9, SwiftUI, AppKit, CoreGraphics, QuartzCore.

## Requirements

- **macOS 14.2** or newer (Universal binary: **Apple Silicon `arm64` + Intel `x86_64`**, `minos 14.0`).

## Installation

1. Download **`Pointe-1.0.0.dmg`** (or `Pointe-1.0.0.zip`) below.
2. Drag **`Pointe.app`** into **`/Applications`**.
3. This release is **ad-hoc signed** (no Apple Developer ID notarization yet), so on first launch macOS Gatekeeper will warn you. Open it once, then go to **System Settings → Privacy & Security → Open Anyway**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Pointe.app
   ```
4. If you previously enabled custom pointer colors in **System Settings → Accessibility → Display → Pointer**, click **Reset Colors** so macOS does not periodically reset Pointe's cursor.

## Checksums (SHA-256)

```text
6db2d0164edfeb5496a64f348ca6a4012abf9ef8af71543038aa9ca59394e66f  Pointe-1.0.0.dmg
21f7d1f88dba83c282d74df2cba61447aa114e238245ae81b3a62b5a88b2d7b1  Pointe-1.0.0.zip
```
