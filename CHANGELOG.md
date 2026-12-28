# Changelog

All notable changes to **Pointe** are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.1] - 2026-12-28

### Fixed
- **Stationary Shake-to-Locate wave panels (no more vertical clipping during vigorous shakes):** Moved world-anchored converging radar rings out of the cursor-following trail panel (`960 × 960`) into dedicated immobile `680 × 680` anchor panels (`MBNeonShakeWaveOverlay`) clamped strictly inside the active display, so rapid horizontal shaking and multi-monitor seams can never slice collapsing rings across a moving panel edge.
- **Zero-churn integral trail panel anchoring & frame sync:** Snapped `NeonTrailPanelAnchor` centers to integral points (eliminating redundant per-frame `setFrameOrigin` IPC and full-buffer redraws caused by fractional cursor centroid offsets), clamped the trail panel to the active display frame, flushed rare recenter transitions synchronously inside the same `CATransaction`, and widened the filament bloom clip margin in `drawConvergingWaves`.

## [1.1.0] - 2026-12-28

### Added
- **Private on-device offline dictation (`dkaraush/tinyasr`):** Dedicated **Dictation** tab in Pointe Studio + quick toggle in the menu-bar popover, powered by dynamically loaded `libtinyasr.dylib` (pinned commit `fe093cb`, C ABI v9) with Silero VAD and `tinypar` paragraph splitting. Audio never leaves your Mac.
- **In-app 75-language model manager:** Search, download directly from `dkaraush/tinyasr@fe093cb` (verified by exact Git blob SHA-1 and streamed via system `zlib`), hot-switch without restarting, filter active languages inside multi-language packs, and delete user-downloaded packs across all 37 upstream language packs.
- **Configurable dictation shortcuts:** Interactive shortcut recorder supporting modifier-only chords (**Hold to Speak**, default `⌃ ⌥`; **Hands-Free**, default `⌃ ⌥ ×2`), conventional Carbon global hotkeys (`⌘ ⇧ D`, `⌥ Space`, `F5` — working without Input Monitoring), `Esc` cancellation, and live typing with automatic clipboard fallback.
- **Metal-rendered Tactile Dictation HUDs & Live Streaming Insertion:** Three GPU-accelerated visual instruments (**Pocket Recorder**, **Ink & Slip**, and **Studio Aperture**) with cached dual-state previews (inside vs. outside a text field) right inside Settings, live cursor-side preview, trackpad haptics, and material-preserving color harmonization to the active cursor pack. Inside editable text fields (excluding password fields and sanitizing newlines in terminals), committed speech streams live via Unicode `CGEvent` alongside a compact whisper bar; outside text fields, a 3-line panel follows your pointer and copies the final text to your clipboard.
- **First-launch welcome onboarding:** Three-step setup window introducing live cursor packs (zero permissions), private local dictation with streamlined 2-permission setup (Microphone + Accessibility, auto-detecting grant status without restart), and a 5-second live dictation test sandbox. Re-openable anytime from **Settings → Welcome Guide**.
- **Third-party notices & upstream credits:** Added [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md), [`assets/tinyasr/README.md`](assets/tinyasr/README.md), and [`scripts/provision-tinyasr.py`](scripts/provision-tinyasr.py) crediting `dkaraush/tinyasr`, YODAS v3 (CC BY 3.0), Silero VAD (MIT), and `kotib.ai`.

### Changed
- **Calm static Light & Dark redesign:** Rebuilt Pointe Studio and the menu-bar popover around warm neutral graphite (Dark) and matte paper (Light) surfaces with monochrome controls, removing decorative gradients and icon clutter so cursors and Metal dictation instruments take center stage, accompanied by concise, human copy across all 14 locales.
- **World-anchored subtle trail waves:** Braided ribbon waves inside the light trail are now anchored in screen space along deposited travel distance so crests stay fixed on screen and fade in place with a subtler, silkier sheen instead of sliding along with the cursor.
- **License updated to GNU GPL-3.0-or-later:** Updated `LICENSE` and documentation to `GPL-3.0-or-later` to comply with bundling and dynamically loading `dkaraush/tinyasr`.

### Fixed
- **Multi-channel microphone downmix:** Explicit phase-aware downmix to mono Float32 before 16 kHz resampling fixes silent audio capture on MacBook Pro 3-channel microphone arrays (`DiscreteInOrder | 3`).
- **Dictation hold-timer & shortcut reliability:** Fixed sub-millisecond RunLoop hold-timer races, partial modifier releases, and monitor lifecycle churn.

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
