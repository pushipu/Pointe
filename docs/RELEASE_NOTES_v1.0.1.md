# Pointe v1.0.1

Patch release (`1.0.1`, build `14`, Universal `arm64 + x86_64`) fixing a macOS 27 screenshot-daemon interaction that could hide cursor effects indefinitely.

## What's Fixed

- **macOS 27 (Tahoe+) screenshot overlay lockup:** After taking a screenshot (`Cmd+Shift+4`) and dragging or dismissing its floating thumbnail, macOS 27's `com.apple.screencaptureui` can stay resident in the background for hours with a fullscreen invisible thumbnail-container window at `kCGMainMenuWindowLevel` (`layer 24`). Previously, Pointe treated any `layer > 0` window owned by `screencaptureui` as an active screenshot session, which kept trails, sparks, Shake-to-Locate waves, and magic gestures suppressed until `screencaptureui` exited.
  - `ScreenCaptureSuppressionPolicy` now distinguishes that idle background container (`ownerIsActive == false`, `layer <= 24`, fullscreen size) from real interactive captures (`/usr/sbin/screencapture`, active `screencaptureui`, `Cmd+Shift+5` HUD bars at `layer >= 25`, fullscreen capture/event-catcher overlays at `layer >= 1000`, and compact window-picker highlights).

## Installation

1. Download **`Pointe-1.0.1.dmg`** (or `Pointe-1.0.1.zip`) below.
2. Quit the running Pointe app (`pkill -x Pointe`) and replace **`/Applications/Pointe.app`**.
3. For ad-hoc signed builds on macOS 15+, if Gatekeeper prompts on first launch, open **System Settings → Privacy & Security → Open Anyway**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Pointe.app
   ```

## Checksums (SHA-256)

```text
9ef7191d48786cd7dc4b787ccb5e421a2e62c420766a0e128b8652605ddc75b1  Pointe-1.0.1.dmg
331d4aecec6a0b242037914696a73a7d1617c51fbfcb163c3d894863a9ab4b56  Pointe-1.0.1.zip
```
