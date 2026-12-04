# MenuBarHider — Agent Guidelines & Architecture

## Overview

MenuBarHider is an ultra-lightweight, native macOS menu bar manager written in Swift (AppKit + SwiftUI). It organizes the macOS status bar into three zones using `NSStatusItem`. Optional Accessibility access is used only for new icon placement. The app requires no Screen Recording access.

This document serves as the guide for AI agents and developers modifying, extending, or debugging MenuBarHider.

---

## Architectural Blueprint: The 3-Section Trick

macOS places `NSStatusItem` instances in right-to-left layout order along the menu bar. Users can rearrange status items within the menu bar by holding `⌘` (Command) and dragging them. macOS persists these relative positions across reboots via `NSStatusItem.autosaveName`. New status items are always inserted at the far left of the status area, so they land in the leftmost zone.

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
   - **Expanded**: `sepCollapsible.length = 1` (1pt spacer), exposing toggleable icons. `sepAlwaysHide` carries the full-width spacer instead, keeping zone 3 hidden.
   - **Collapsed**: `sepCollapsible.length = widestScreen + 100pt`, pushing all icons to its left off-screen. `sepAlwaysHide` shrinks to 1pt.
3. **Always Hide Zone** (Left of `sepAlwaysHide`):
   - Pushed off-screen during normal operation by whichever divider currently holds the full-width spacer.
   - Visible in **Setup / Rearrange Mode**, where both dividers and the toggle button switch to `NSStatusItem.variableLength` with descriptive labels.

Automatic placement runs for newly discovered apps with status items when **Settings → New Apps → Move new app icons to the Show section** is enabled and Accessibility access is granted. Placement temporarily sizes both dividers to their visible `┃` titles, moves eligible Always Hide items one at a time, and restores normal layout. Rearrange Mode takes precedence.

### Multi-Display Geometry

`hiddenLength` is dynamically calculated as the widest attached screen width (`NSScreen.screens.map { $0.frame.width }.max()`) plus a 100pt buffer. Whenever macOS posts `NSApplication.didChangeScreenParametersNotification`, `hiddenLength` is automatically recalculated and re-applied.

Only **one** divider is expanded to `hiddenLength` at a time. Expanding both simultaneously produces roughly two screen widths of spacers, which makes macOS distribute status items across every display's menu bar instead of cleanly pushing them off-screen; on an external monitor this shows up as a divider stranded mid-bar with icons spread across the screen.

Status-item preferred positions are **never** pre-seeded. Seeding the toggle and dividers at positions 0/1/2 claims the rightmost slots and forces every unarranged icon into the leftmost (hidden) zone.

---

## Non-Negotiable Invariants

When proposing or implementing changes, agents must uphold the following architectural rules:

1. **Optional Accessibility for new icon placement**:
   - Use Accessibility only to find new apps’ status items for Command-dragging into the Show zone.
   - Keep `CGWindowListCopyWindowInfo` and Screen Recording out of the app.
   - All visibility management must be achieved via native `NSStatusItem` lengths and the macOS Window Server.
2. **No Polling Loops**:
   - Do **not** use `Timer.scheduledTimer` or continuous runloop polling to check mouse position or window states.
   - Auto-hide must remain strictly event-driven via a cancellable `DispatchWorkItem` scheduled on `DispatchQueue.main`.
   - Status-item discovery uses a fixed, bounded set of delayed work items per eligible launched app.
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
  - `NewIconPlacer` discovers new apps’ status items through Accessibility and serializes their placement.
  - `SettingsView` provides setup instructions, a setup toggle, New Apps and Accessibility controls, and auto-hide delay options (5s, 10s, 15s, 30s, 60s).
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
- `"moveNewIconsToShow"` (`Bool`) enables automatic placement in the Show zone and defaults to `true`.
- `"knownStatusItemApps"` (`[String]`) stores bundle IDs seeded from running apps on first use and records eligible apps that launch while placement is off or Accessibility access is unavailable. During discovery and placement, an app becomes known if its icons are found in Rearrange Mode, all discovered icons are verified in Show or were already right of Always Hide, or the bundle reaches the failure limit.
- `"statusItemPlacementFailures"` (`[String: Int]`) counts failed placement launches per bundle ID. Discovery without icons does not count. The third failure marks the app known, and marking an app known clears its counter.
- `"hasRequestedAccessibilityAccess"` (`Bool`) records whether the app has requested access so launch prompts happen at most once.
- Status item autosave names:
  - `MBH_Toggle_v2`: Chevron toggle button.
  - `MBH_SepShow_v2`: Collapsible section divider.
  - `MBH_SepAlwaysHide_v2`: Always-hide section divider.
