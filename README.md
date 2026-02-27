# ScreenGrab

A lightweight macOS menu-bar screen recorder built with ScreenCaptureKit and AVFoundation. No Electron, no subscriptions — just a native Swift app that lives in your menu bar.

## Features

- **Capture modes** — record a full display, a single window, or all windows of an application
- **Video presets** — Social Media (H.264 1080p), High Quality (HEVC 4K), Near Lossless (HEVC 4K)
- **System audio** — optional AAC 48 kHz stereo capture alongside the screen
- **Global hotkey** — start/stop with `⌃⌥⌘R` from any app
- **Social-ready output** — moov atom at the front of every MP4, so uploads start playing immediately on X, YouTube, and Instagram
- **Universal binary** — runs natively on Apple Silicon and Intel

## Requirements

- macOS 13.0 Ventura or later
- Xcode 15+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (to regenerate the Xcode project from `project.yml`)

## Getting started

```bash
# Install XcodeGen if you don't have it
brew install xcodegen

# Clone and set up
git clone <repo-url>
cd screengrab

# Generate the Xcode project
./build.sh regen

# Build (debug)
./build.sh

# Open in Xcode
./build.sh open
```

Grant **Screen Recording** permission when macOS prompts you, then click the menu-bar icon to start recording.

## Build script

```
./build.sh              # debug build
./build.sh release      # release build (universal binary, optimised)
./build.sh open         # open ScreenGrab.xcodeproj in Xcode
./build.sh regen        # regenerate ScreenGrab.xcodeproj from project.yml
```

## Architecture

| File | Role |
|------|------|
| `ScreenGrabApp.swift` | `@main` entry point, AppDelegate, hotkey wiring |
| `ScreenRecorder.swift` | Capture engine — ScreenCaptureKit + AVFoundation |
| `MenuBarView.swift` | Menu-bar UI and Settings panel |
| `RecordingSettings.swift` | `CaptureMode`, `VideoPreset`, UserDefaults persistence |
| `HotkeyManager.swift` | Global `⌃⌥⌘R` hotkey via `NSEvent` monitor |

**Thread model:** `AVAssetWriter` state lives exclusively on `writerQueue` (a serial `DispatchQueue`). All `@Published` properties are mutated on the main thread only.

## Settings

### Capture Target
| Mode | What it records |
|------|----------------|
| Display | The entire selected display |
| Window | A single window (follows it if moved or resized) |
| Application | All windows belonging to a chosen app |

### Video Presets
| Preset | Codec | Resolution | Use case |
|--------|-------|------------|----------|
| Social Media | H.264 | 1080p | Uploads to X, YouTube, Instagram |
| High Quality | HEVC | Native | Local archiving, editing |
| Near Lossless | HEVC | Native | Reference recordings |

## Permissions

ScreenGrab is **not sandboxed** so ScreenCaptureKit can access any display without entitlement juggling. Recordings are saved to `~/Movies/ScreenGrab/` by default (configurable in Settings).

Required TCC permission: **Screen Recording** (Privacy & Security → Screen Recording).
