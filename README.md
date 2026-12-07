<p align="center">
  <img src="assets/readme/icon.png" alt="TrimBar app icon" width="128" height="128">
</p>

<p align="center">
  <img src="assets/readme/hero.svg" alt="TrimBar Hero Banner" width="100%">
</p>

<p align="center">
  <a href="#quick-start"><img src="https://img.shields.io/badge/macOS-13.0%2B-blue?style=flat-square&logo=apple" alt="macOS 13+"></a>
  <a href="#building-and-running"><img src="https://img.shields.io/badge/Architecture-Universal%20(arm64%20%2B%20x86__64)-informational?style=flat-square" alt="Universal Binary"></a>
  <a href="#permissions--privacy"><img src="https://img.shields.io/badge/Accessibility-Optional-success?style=flat-square" alt="Optional Accessibility access"></a>
  <a href="#event-driven-architecture"><img src="https://img.shields.io/badge/CPU%20Polling-0%25%20(Event--Driven)-success?style=flat-square" alt="0% CPU Polling"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-purple?style=flat-square" alt="License"></a>
</p>

---

## What is TrimBar?

**TrimBar** is a native, ultra-lightweight macOS menu bar manager. It uses AppKit `NSStatusItem` mechanics to hide, show, and remember sections across restarts. Optional **Accessibility** access lets it move new apps’ icons into the Show section. Screen Recording access is never required.

> [!NOTE]
> TrimBar was previously called **MenuBarHider**. The bundle identifier (`com.local.MenuBarHider`) is unchanged, so your sections, preferences and remembered icon zones carry over. After installing `TrimBar.app`, quit and delete the old `MenuBarHider.app`. If macOS lists TrimBar in **System Settings → Privacy & Security → Accessibility** but placement doesn't work, remove the entry and grant access again.

---

## Architectural Blueprint: The 3-Section Trick

<p align="center">
  <img src="assets/readme/architecture.svg" alt="TrimBar 3-Section Architecture Diagram" width="100%">
</p>

macOS arranges `NSStatusItem` instances in a right-to-left layout order and allows users to rearrange them by holding **⌘ (Command)** and dragging. macOS remembers these relative positions across app restarts using `NSStatusItem.autosaveName`.

TrimBar places three persistent status items to divide your menu bar into three functional zones:

```text
[macOS App Menus] ◄-- Off-screen when length = widest display + 100pt --
  | 1. Always Hide Zone      [Background daemons, quiet updaters]
  | [sepAlwaysHide: "⋮"]
  | 2. Show (Collapsible)    [VPN, Docker, Dropbox, audio tools]
  | [sepCollapsible: "|"]
  | [btnToggle: "<"]
  | 3. Always Show Zone      [Clock, Control Center, Battery, Wi-Fi]
```

### Zone Mechanics

1. **Always Show Zone** (Right of `<` `btnToggle`):
   - Items stay permanently visible beside your system clock and Control Center.
   - `btnToggle` remains at `NSStatusItem.variableLength` (~24pt) and never expands, keeping your toggle chevron anchored in place.
2. **Show / Collapsible Zone** (Between `⋮` and `|`):
   - **Expanded**: `sepCollapsible.length = 1pt` (invisible spacer), cleanly exposing your secondary icons; `sepAlwaysHide` holds the full-width spacer instead.
   - **Collapsed**: `sepCollapsible.length = widestScreen + 100pt`, pushing all icons to its left off-screen; `sepAlwaysHide` shrinks to 1pt.
3. **Always Hide Zone** (Left of `⋮` `sepAlwaysHide`):
   - Pushed off-screen during normal collapsed and expanded states by whichever divider currently holds the full-width spacer.
   - Visible in **Rearrange Mode** so you can organize background helpers you rarely need.

### Dynamic Multi-Display Adaptation

`hiddenLength` automatically tracks `NSScreen.screens.map { $0.frame.width }.max() + 100pt`. Whenever display arrangements or resolutions change (`didChangeScreenParametersNotification`), spacer lengths are instantly recalculated to ensure hidden items remain off-screen on all connected displays.

Only one divider is ever expanded to `hiddenLength`. Two full-width spacers make macOS spread status items across every display's menu bar, which on an external monitor leaves a divider stranded mid-bar with icons spread across the screen.

TrimBar lets macOS assign the dividers’ initial positions and preserves positions set by Command-dragging. Pre-seeding rightmost positions would force unarranged icons into the Always Hide zone.

---

## Permissions & Privacy

| Requirement | TrimBar | Typical Menu Bar Tools |
| :--- | :---: | :---: |
| **Screen Recording Permission** | **None (0%)** | Often required |
| **Accessibility API Permission** | **Optional for new icon placement** | Often required |
| **Background Polling Loop** | **None (`DispatchWorkItem`)** | Often runs 60Hz timers |
| **Memory Footprint** | **~15 MB** | 50–120 MB |

- Accessibility is used only to locate new apps’ status items and Command-drag them into the Show section. TrimBar does not use `CGWindowListCopyWindowInfo` or Screen Recording.
- Auto-collapse uses a single cancellable `DispatchWorkItem`. New-icon checks use a fixed, bounded set of delayed work items after an eligible app launches.

---

## Quick Start: How to Organize Icons

1. **Launch the App**: On first run, TrimBar starts collapsed, showing a single `<` chevron in your menu bar.
2. **Enter Rearrange Mode**:
   - Right-click `<` and select **"Rearrange Icons (Show Section Dividers)"** (or toggle it in Settings).
   - Three divider tags will appear in your menu bar:
     - `[┃ 👈 Always Hide]`
     - `[┃ 👈 Show]`
     - `[✓ Done]`
3. **Organize via ⌘ + Drag**:
   - Hold **⌘ (Command)** and drag your menu bar icons into the appropriate sections:
     - **Right of `<`**: Always Show (Clock, Battery, Wi-Fi).
     - **Between `┃ 👈 Show` and `┃ 👈 Always Hide`**: Show / Collapsible (VPN, Docker, Dropbox).
     - **Left of `┃ 👈 Always Hide`**: Always Hide (Silent background utilities).
4. **Lock Layout**: Left-click **✓ Done** in your menu bar to lock positions and collapse.

> [!TIP]
> TrimBar validates divider ordering before saving. If dividers are accidentally dragged out of sequence, the Settings window alerts you before locking.

---

## Building and Running

### Prerequisites
- macOS 13.0 (Ventura) or later
- Swift toolchain (`swiftc` / Xcode Command Line Tools)

### Fast Build via Shell Script

TrimBar includes an optimized build script that compiles a **universal binary** (native for both Apple Silicon `arm64` and Intel `x86_64`) and ad-hoc signs the application bundle:

```bash
# Clone the repository
git clone git@github.com:littl3rud3/trimbar.git
cd trimbar

# Build local TrimBar.app
./build_app.sh

# Launch the application
open TrimBar.app
```

To build and install directly to `/Applications`:

```bash
./build_app.sh /Applications
open /Applications/TrimBar.app
```

### Build via Swift Package Manager

```bash
swift build -c release
```

### Xcode Setup

1. Open Xcode and select **File > New > Project...** &rarr; **macOS > App**.
2. Interface: **SwiftUI**, Language: **Swift**.
3. Replace the entry point with [`Sources/TrimBar/TrimBarApp.swift`](Sources/TrimBar/TrimBarApp.swift).
4. In target settings &rarr; **Info**, ensure `Application is agent (UIElement)` (`LSUIElement`) is set to `YES`.
5. Press **⌘R** to run.

---

## Settings & Customization

Right-click `<` and select **Settings & Instructions...** to configure:

- **New Apps** lets you move new app icons from Always Hide into Show. This setting defaults to on and requires Accessibility access. Check the current access status or choose **Grant Access…** in this section. During a move, the dividers briefly make room for a Command-drag, then return to the previous collapsed or expanded layout.
- **Relaunched apps** return to their section. TrimBar remembers which section each app's icons were in (read when you finish Rearrange Mode and whenever you expand the Show section). macOS drops a relaunched app's icon into Always Hide, so it is moved back to Show or Always Show; apps you put in Always Hide stay there. When the app stores its icon position in its own settings, TrimBar puts that position back after the app quits, so the icon reappears in place with no visible move; otherwise the icon is briefly dragged into place. This uses the same setting and Accessibility access as New Apps, and also runs a few seconds after TrimBar starts.
- **Icon Spacing** sets the system-wide gap between menu bar icons (Default, Compact, Tight). On a display with a camera housing, macOS doesn't draw icons that don't fit to its right, so tighter spacing shows more of them. Apps pick up the change when they restart; log out and back in to apply it everywhere.
- **Auto-Hide Toggle**: Automatically collapse the collapsible section after expansion.
- **Auto-Hide Delay**: Choose 5s, 10s, 15s, 30s, or 60s timer duration.
- **Rearrange Mode Toggle**: Safely switch into divider edit mode.

New-app placement stores these preferences in UserDefaults.

- `moveNewIconsToShow` records whether placement is enabled.
- `knownStatusItemApps` records running apps on first use and eligible apps that launch while placement is off or Accessibility access is unavailable. It also records apps whose icons are all verified in Show after a move or were already right of Always Hide, apps whose icons are discovered during Rearrange Mode, and apps that reach the placement failure limit. Known apps are not treated as new again.
- `statusItemZones` maps bundle IDs to the section their icons were last seen in (`alwaysHide`, `show`, or `alwaysShow`) so relaunched apps can be moved back.
- `statusItemPositions` caches other apps' saved icon positions so they can be written back after those apps quit.
- `statusItemPlacementFailures` counts unsuccessful placement launches by bundle ID. An app can retry on its next launch. After three failures it is marked known and its counter is cleared. Launches where discovery finds no icons do not count.
- `hasRequestedAccessibilityAccess` records whether the app has requested access, so the launch prompt appears at most once.

---

## Project Structure

```text
TrimBar/
├── .gitignore
├── AGENTS.md                  # Comprehensive AI agent & contributor blueprint
├── Info.plist                 # Agent bundle metadata (LSUIElement = true)
├── Package.swift              # Swift Package Manager definition
├── README.md                  # Visual documentation & architecture
├── Resources/
│   └── AppIcon.icns           # High-resolution application icon
├── Sources/
│   └── TrimBar/
│       └── TrimBarApp.swift  # Complete AppKit + SwiftUI implementation
├── assets/
│   └── readme/
│       ├── icon.png           # App icon shown at the top of this README
│       ├── architecture.svg   # 3-Zone RTL mechanics diagram
│       └── hero.svg           # High-contrast hero banner
└── build_app.sh               # Universal compilation & installation script
```

---

## License

TrimBar is open-source software licensed under the [MIT License](LICENSE).
