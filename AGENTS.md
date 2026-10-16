# MenuBarHider — Agent Guidelines & Architecture

## Overview

MenuBarHider is an ultra-lightweight, native macOS menu bar manager written in Swift (AppKit + SwiftUI). It organizes the macOS status bar into three distinct zones using native `NSStatusItem` mechanics, requiring **zero Screen Recording or Accessibility permissions**.

This document serves as the guide for AI agents and developers modifying, extending, or debugging MenuBarHider.

---

## Architectural Blueprint: The 3-Section Trick

macOS places `NSStatusItem` instances in right-to-left layout order along the menu bar. Users can rearrange status items within the menu bar by holding `⌘` (Command) and dragging them. macOS persists these relative positions across reboots via `NSStatusItem.autosaveName`.

MenuBarHider exploits this by placing three status items in the menu bar:

```text
[macOS App Menus] <-- Pushed off-screen when length = widest attached screen + 100pt --
  | 1. Always Hide Zone
  | [sepAlwaysHide: "┃ 👈 Always Hide"]
  | 2. Show (Collapsible) Zone
  | [sepCollapsible: "┃ 👈 Show"]
  | [btnToggle: "<" / ">" / "✓ Done"]
  | 3. Always Show Zone
[Control Center / Clock]
```

### The 3 Zones

1. **Always Show Zone** (Right of `btnToggle`):
   - Items remain permanently visible (e.g., Clock, Battery, Control Center).
   - `btnToggle` remains at `NSStatusItem.variableLength` (~24pt) and never expands, keeping the chevron pinned in place.
2. **Show / Collapsible Zone** (Between `sepAlwaysHide` and `sepCollapsible`):
   - **Expanded**: `sepCollapsible.length = 1` (1pt spacer), exposing toggleable icons.
   - **Collapsed**: `sepCollapsible.length = widestScreen + 100pt`, pushing all icons to its left off-screen.
3. **Always Hide Zone** (Left of `sepAlwaysHide`):
   - Permanently pushed off-screen during normal operation (`sepAlwaysHide.length = widestScreen + 100pt`).
   - Only revealed in **Setup / Rearrange Mode**, where both dividers and the toggle button switch to `NSStatusItem.variableLength` with descriptive labels.

### Multi-Display Geometry

`hiddenLength` is dynamically calculated as the widest attached screen width (`NSScreen.screens.map { $0.frame.width }.max()`) plus a 100pt buffer. Whenever macOS posts `NSApplication.didChangeScreenParametersNotification`, `hiddenLength` is automatically recalculated and re-applied.

---

## Non-Negotiable Invariants

When proposing or implementing changes, agents must uphold the following architectural rules:

1. **Zero Permissions Requirement**:
   - **Never** introduce dependencies on `CGWindowListCopyWindowInfo`, Accessibility APIs (`AXUIElement`), or Screen Recording entitlements.
   - All visibility management must be achieved via native `NSStatusItem` lengths and the macOS Window Server.
2. **No Polling Loops**:
   - Do **not** use `Timer.scheduledTimer` or continuous runloop polling to check mouse position or window states.
   - Auto-hide must remain strictly event-driven via a cancellable `DispatchWorkItem` scheduled on `DispatchQueue.main`.
3. **Setup Mode Ephemerality**:
   - Setup/Rearrange mode must **never** be persisted across app launches. On launch, the app must always initialize into normal mode.
4. **Order Validation**:
   - Before exiting setup mode, divider positions must be validated (`sepAlwaysHide.x <= sepCollapsible.x <= btnToggle.x`). If invalid, the user must be alerted and prevented from locking an inverted configuration.
5. **Universal Binary Support**:
   - Build scripts and SPM configurations must maintain universal binary compilation (`arm64` Apple Silicon + `x86_64` Intel) targeting macOS 13.0+.

---

## Codebase Map

- [`Sources/MenuBarHider/MenuBarHiderApp.swift`](Sources/MenuBarHider/MenuBarHiderApp.swift):
  - `MenuBarHiderApp`: SwiftUI `@main` entry point with `Settings` scene.
  - `AppDelegate`: Sets activation policy to `.accessory` (`LSUIElement`).
  - `StatusBarManager`: Core coordinator for status items, state transitions (`applyState`), auto-hide dispatch timers, multi-monitor notifications, and context menu actions.
  - `SettingsView`: SwiftUI sheet providing interactive setup instructions, setup toggle, and auto-hide delay duration options (5s, 10s, 15s, 30s, 60s).
- [`Package.swift`](Package.swift): Swift Package Manager definition targeting macOS 13+.
- [`Info.plist`](Info.plist): Application configuration defining `LSUIElement = true` (agent app without Dock presence) and bundle identifiers.
- [`build_app.sh`](build_app.sh): High-performance build script that compiles universal binaries with `swiftc`, combines architectures with `lipo`, copies resources, and applies ad-hoc codesigning.
- [`Resources/AppIcon.icns`](Resources/AppIcon.icns): Multi-resolution macOS application icon.

---

## Build & Test Commands

### Fast Build via Shell Script
```bash
# Compile universal app bundle in current directory
./build_app.sh

# Compile and install directly to /Applications
./build_app.sh /Applications
```

### Build via Swift Package Manager
```bash
swift build -c release
```

### Launching the Application
```bash
open MenuBarHider.app
```

---

## State Management Keys (UserDefaults)

- `"isCollapsed"` (`Bool`): Persisted collapse state (default: `true`).
- `"isAutoHideEnabled"` (`Bool`): Whether auto-collapse activates after expansion (default: `true`).
- `"autoHideDelay"` (`Double`): Delay in seconds before auto-hiding (default: `10.0`).
- Status item autosave names:
  - `MBH_Toggle_v2`: Chevron toggle button.
  - `MBH_SepShow_v2`: Collapsible section divider.
  - `MBH_SepAlwaysHide_v2`: Always-hide section divider.
