<p align="center">
  <img src="docs/app-icon.png" alt="GlassEasel App Icon" width="160" height="160" />
</p>

<h1 align="center">GlassEasel</h1>

**GlassEasel** is an open-source, native Swift **iPadOS + macOS pen display** built for digital illustration and photo editing on macOS — designed with **PhotoCraft** and other native macOS drawing tools in mind.

It streams your Mac display, a cropped canvas region, a specific app window (e.g. PhotoCraft), or an optional HiDPI virtual extended monitor to your iPad via hardware-accelerated **VideoToolbox** (H.264 / HEVC) and injects 240Hz **Apple Pencil** pressure, tilt, barrel roll, and hover directly into macOS as native CoreGraphics tablet events.

## Features

- **Flexible Display Modes (macOS):**
  - **Window Capture (`ScreenCaptureKit`):** Stream just PhotoCraft (or any drawing window) while keeping the rest of your Mac desktop private. Tracks live window movement and resizing automatically.
  - **Display & Custom Region Mirror:** Mirror any screen or drag-select just the canvas area.
  - **Optional Virtual Extended Display:** Create a Display P3 HiDPI virtual screen matching your iPad's aspect ratio so you can drag PhotoCraft onto the iPad as an independent second monitor.
- **Dual Transport (USB Priority + Wi-Fi Fallback):**
  - **Wired USB:** Pure-Swift `/var/run/usbmuxd` dual-port tunnel (`24860` control/stylus, `24861` video) for zero packet loss and zero input head-of-line blocking.
  - **Local Wi-Fi:** Bonjour (`_glasseasel._tcp`) auto-discovery with `TCP_NODELAY` for ordered stylus/key events and fragmented UDP datagrams for low-latency video with instant IDR keyframe recovery on packet loss.
- **High-Fidelity Apple Pencil Input:**
  - 240Hz coalesced `UITouch` capture with strict palm rejection, Apple Pencil Hover, pressure, altitude/azimuth → normalized macOS `tiltX`/`tiltY`, and Apple Pencil Pro barrel roll.
  - Synthesizes native macOS `CGEvent` `tabletProximity` + `tabletPoint` events with debounced proximity exit to prevent stroke fragmentation in `winit`/AppKit apps.
- **Customizable Express Keys Sidebar:**
  - Built-in **PhotoCraft** preset (`⌘Z` Undo, `⇧⌘Z` Redo, `B` Brush, `E` Eraser, momentary hold `Space` Pan, `⌥` Eyedropper, `⇧` Shift, `⌘` Cmd, `[` / `]` brush size) plus a **General Drawing** preset and live key editor.
  - Automatic modifier release on disconnect so keys never get stuck.

## Architecture

```text
Packages/GlassEaselProtocol/     Shared SwiftPM wire framing, binary stylus packets,
                                 UDP video chunker/reassembler, coordinate mapper, presets
MacHost/CGVirtualDisplayBridge/  Runtime-bound ObjC shim for optional HiDPI virtual displays
MacHost/GlassEaselMacCore/       ScreenCaptureKit, VideoToolbox encoder, CoreGraphics stylus
                                 & shortcut injectors, usbmuxd + Bonjour transport
MacHost/GlassEaselMac/           macOS 14+ SwiftUI Menu Bar & Control Panel app
iPadApp/GlassEaselPad/           iPadOS 17+ SwiftUI + UIKit + AVSampleBufferDisplayLayer app
```

## Quick Start

### 1. Build & Test the macOS Host (SwiftPM — No Xcode Required)

```bash
swift build
swift test
swift run GlassEaselMac
```

> **Note (Command Line Tools without Xcode):** If Xcode is not installed, pass the CLT Swift Testing plugin path when running tests:
> ```bash
> swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
> ```

### 2. Build & Install the iPadOS App (Xcode 16+)

1. Copy the local signing template (kept out of git via `.gitignore`):
   ```bash
   cp LocalSigning.xcconfig.example LocalSigning.xcconfig
   ```
2. Open `GlassEasel.xcodeproj` in Xcode (or regenerate with `xcodegen generate` using `project.yml`).
3. Select your Apple ID Development Team under **Signing & Capabilities** for `GlassEaselPad` (free Apple IDs work for local 7-day sideloading) and `GlassEaselMac`.
4. Connect your iPad via USB-C and run the **GlassEaselPad** scheme onto your iPad.

### 3. Grant macOS Permissions

When launching `GlassEaselMac`, grant two standard macOS permissions in **System Settings → Privacy & Security**:
- **Screen & System Audio Recording:** Required for `ScreenCaptureKit`.
- **Accessibility:** Required for `CGEventPost` stylus pressure/tilt and Express Key shortcut injection.

## Notes & Disclaimers

- **Direct Distribution vs. App Store:** `GlassEaselPad` (iPadOS) uses 100% public Apple APIs. `GlassEaselMac` (macOS) uses non-sandboxed `CGEventPost`, `/var/run/usbmuxd`, and an optional runtime-bound `CGVirtualDisplay` shim (isolated behind the `ENABLE_VIRTUAL_DISPLAY` Swift compilation flag), and is intended for direct/local macOS builds rather than Mac App Store distribution.
- **Trademarks:** GlassEasel is an independent open-source project and is not affiliated with or endorsed by Apple Inc. or the creators of PhotoCraft. Apple, iPad, iPadOS, Apple Pencil, macOS, and PhotoCraft are trademarks of their respective owners.

## License

Licensed under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) for full details.
