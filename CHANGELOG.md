# Changelog

All notable changes to **Pointe** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.1] - 2026-12-21

### Fixed
- **macOS 27 (Tahoe+) screenshot overlay lockup:** Fixed an issue where trails, sparks, Shake-to-Locate radar waves, and magic gestures could stop rendering indefinitely after taking a screenshot and dragging its floating thumbnail. On macOS 27, `com.apple.screencaptureui` can remain resident in the background with a fullscreen invisible thumbnail-container window at `kCGMainMenuWindowLevel` (`layer 24`); `ScreenCaptureSuppressionPolicy` now ignores that idle background container while continuing to suppress overlays during genuine interactive captures (`/usr/sbin/screencapture`, active `screencaptureui`, `Cmd+Shift+5` HUD `layer >= 25`, fullscreen capture overlays `layer >= 1000`, and compact window highlights).

## [1.0.0] - 2026-12-18

Initial public release of **Pointe** — living animated cursors and kinetic 120 Hz light effects for macOS 14.2+.

### Added
- **14 built-in 24 fps cursor packs** (9 roles each):
  - *Winter Drop 2027* (4 packs): Frost Crystal, Winter Pine, Peppermint Swirl, Midnight Sparkler — each with dedicated simplified `1×`, balanced `2×`, and detailed `4×` optical-size sprites.
  - *Signature & Minimal* (10 packs): Magic Amanita, Cyberpunk RGB, Liquid Glass, Aurora Prism, Pixel Blade, Starlight Comet, Cat Paw, Neon Origami, Sakura Petal, Swiss Mono.
- **Native hardware cursor replacement** via `SkyLight`/`HIServices` with macOS 14.2+ and Tahoe / 27 alias key support (`ArrowS`, `IBeamS`).
- **3 optical cursor sizes** (`1×` / `2×` / `4×` — `24 pt`, `48 pt`, `96 pt`) switchable from the menu bar, Gallery hero stage, and Settings.
- **Adaptive contrast rims** and **stationary lighting on spinning wait cursors** (flat-front sprites with cached polar-arc decomposition and stationary drop shadow so highlights stay anchored while rotating).
- **Crash-safe backup & restore** saving original Apple cursor sprites per boot session and automatically restoring them on pause, reset, quit, or `SIGTERM`.
- **Volumetric light & kinetic motion** (all toggleable, respects macOS Reduce Motion):
  - **120 Hz speed-responsive silk light trail** (`10–360 pt` convex velocity + acceleration curve, silhouette-projected width, adaptive contrast for monochrome packs, and intensity slider).
  - **Flashes & sparks** on brisk sweeps, sharp turns (tangential-inertia corner bursts), and fast whips — leaving ordinary clicks calm.
  - **World-anchored Shake-to-Locate** radar waves that lock onto the shake centroid and collapse into that fixed screen coordinate with an arrival ping instead of jumping with the live cursor.
  - **Kinetic magic gestures** (*Portal*, *Infinity*, *Lightning*, *Star*) driven by closed-form 2D physics (inertial drift, underdamped spring pop-in, velocity stretch, rotational inertia, ballistic sparks, unique deterministic seeds, and lightning snapping to the drawn `Z`-bolt).
  - **Window drag trail** glowing behind dragged macOS windows.
  - **Screen-recording privacy** toggle to hide overlays and suspend custom cursors during captures.
- **Create & import custom packs** with no API key required: prompt generator for ChatGPT/Gemini/Claude plus drag-and-drop import of `.zip`, folders, or `2×2` sprite sheets (`PNG`, `JPG`, `WebP`) with background removal, hotspot calibration, and automatic synthesis of auxiliary roles.
- **14 localizations** with instant switching and full RTL layout for Arabic: `en`, `ru`, `es`, `fr`, `de`, `it`, `pt-BR`, `pl`, `tr`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `ar`.
- **Native Pointe Studio** window with a pinned compact Gallery header and low-overhead opaque rendering for smooth 120 Hz motion.
- **Zero external dependencies** (pure Swift 5.9, SwiftUI, AppKit, CoreGraphics, QuartzCore) and standalone `.app` / `.dmg` / `.zip` packaging (`make dmg`, `make dmg-universal`).
