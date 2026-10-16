<p align="center">
  <img src="assets/readme/hero.svg" alt="MenuBarHider Hero Banner" width="100%">
</p>

<p align="center">
  <a href="#quick-start"><img src="https://img.shields.io/badge/macOS-13.0%2B-blue?style=flat-square&logo=apple" alt="macOS 13+"></a>
  <a href="#building-and-running"><img src="https://img.shields.io/badge/Architecture-Universal%20(arm64%20%2B%20x86__64)-informational?style=flat-square" alt="Universal Binary"></a>
  <a href="#permissions--privacy"><img src="https://img.shields.io/badge/Permissions-Zero%20(No%20Screen%20%2F%20AX)-success?style=flat-square" alt="Zero Permissions"></a>
  <a href="#event-driven-architecture"><img src="https://img.shields.io/badge/CPU%20Polling-0%25%20(Event--Driven)-success?style=flat-square" alt="0% CPU Polling"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-purple?style=flat-square" alt="License"></a>
</p>

---

## What is MenuBarHider?

**MenuBarHider** is a native, ultra-lightweight macOS menu bar manager that keeps your status bar clean without asking for intrusive system permissions.

Unlike legacy utilities that require **Screen Recording** or **Accessibility (AX)** permissions to monitor off-screen windows and take screenshots of the status bar, MenuBarHider works entirely through native AppKit `NSStatusItem` mechanics. It introduces zero background polling, zero CPU overhead at idle, and full persistence across system restarts.

---

## Architectural Blueprint: The 3-Section Trick

<p align="center">
  <img src="assets/readme/architecture.svg" alt="MenuBarHider 3-Section Architecture Diagram" width="100%">
</p>

macOS arranges `NSStatusItem` instances in a right-to-left layout order and allows users to rearrange them by holding **⌘ (Command)** and dragging. macOS remembers these relative positions across app restarts using `NSStatusItem.autosaveName`.

MenuBarHider places three persistent status items to divide your menu bar into three functional zones:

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
   - **Expanded**: `sepCollapsible.length = 1pt` (invisible spacer), cleanly exposing your secondary icons.
   - **Collapsed**: `sepCollapsible.length = widestScreen + 100pt`, pushing all icons to its left off-screen.
3. **Always Hide Zone** (Left of `⋮` `sepAlwaysHide`):
   - Permanently pushed off-screen during normal collapsed and expanded states.
   - Only revealed in **Rearrange Mode** so you can stash persistent background helpers you never need to see.

### Dynamic Multi-Display Adaptation

`hiddenLength` automatically tracks `NSScreen.screens.map { $0.frame.width }.max() + 100pt`. Whenever display arrangements or resolutions change (`didChangeScreenParametersNotification`), spacer lengths are instantly recalculated to ensure hidden items remain off-screen on all connected displays.

---

## Permissions & Privacy

| Requirement | MenuBarHider | Typical Menu Bar Tools |
| :--- | :---: | :---: |
| **Screen Recording Permission** | **None (0%)** | Often required |
| **Accessibility API Permission** | **None (0%)** | Often required |
| **Background Polling Loop** | **None (`DispatchWorkItem`)** | Often runs 60Hz timers |
| **Sandbox / Private APIs** | **Pure Public AppKit** | Often relies on private symbols |
| **Memory Footprint** | **~15 MB** | 50–120 MB |

- **Zero Inspection**: MenuBarHider never inspects other apps' window hierarchies or reads status item contents. All layout is handled by the macOS Window Server.
- **Event-Driven**: Auto-collapse uses a single cancellable `DispatchWorkItem` scheduled on `DispatchQueue.main`. When the menu bar is idle, MenuBarHider consumes 0.0% CPU.

---

## Quick Start: How to Organize Icons

1. **Launch the App**: On first run, MenuBarHider starts collapsed, showing a single `<` chevron in your menu bar.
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
> MenuBarHider validates divider ordering before saving. If dividers are accidentally dragged out of sequence, the Settings window alerts you before locking.

---

## Building and Running

### Prerequisites
- macOS 13.0 (Ventura) or later
- Swift toolchain (`swiftc` / Xcode Command Line Tools)

### Fast Build via Shell Script

MenuBarHider includes an optimized build script that compiles a **universal binary** (native for both Apple Silicon `arm64` and Intel `x86_64`) and ad-hoc signs the application bundle:

```bash
# Clone the repository
git clone git@github.com:littl3rud3/MenuBarHider.git
cd MenuBarHider

# Build local MenuBarHider.app
./build_app.sh

# Launch the application
open MenuBarHider.app
```

To build and install directly to `/Applications`:

```bash
./build_app.sh /Applications
open /Applications/MenuBarHider.app
```

### Build via Swift Package Manager

```bash
swift build -c release
```

### Xcode Setup

1. Open Xcode and select **File > New > Project...** &rarr; **macOS > App**.
2. Interface: **SwiftUI**, Language: **Swift**.
3. Replace the entry point with [`Sources/MenuBarHider/MenuBarHiderApp.swift`](Sources/MenuBarHider/MenuBarHiderApp.swift).
4. In target settings &rarr; **Info**, ensure `Application is agent (UIElement)` (`LSUIElement`) is set to `YES`.
5. Press **⌘R** to run.

---

## Settings & Customization

Right-click `<` and select **Settings & Instructions...** to configure:

- **Auto-Hide Toggle**: Automatically collapse the collapsible section after expansion.
- **Auto-Hide Delay**: Choose 5s, 10s, 15s, 30s, or 60s timer duration.
- **Rearrange Mode Toggle**: Safely switch into divider edit mode.

---

## Project Structure

```text
MenuBarHider/
├── .gitignore
├── AGENTS.md                  # Comprehensive AI agent & contributor blueprint
├── Info.plist                 # Agent bundle metadata (LSUIElement = true)
├── Package.swift              # Swift Package Manager definition
├── README.md                  # Visual documentation & architecture
├── Resources/
│   └── AppIcon.icns           # High-resolution application icon
├── Sources/
│   └── MenuBarHider/
│       └── MenuBarHiderApp.swift  # Complete AppKit + SwiftUI implementation
├── assets/
│   └── readme/
│       ├── architecture.svg   # 3-Zone RTL mechanics diagram
│       └── hero.svg           # High-contrast hero banner
└── build_app.sh               # Universal compilation & installation script
```

---

## License

MenuBarHider is open-source software licensed under the [MIT License](LICENSE).
