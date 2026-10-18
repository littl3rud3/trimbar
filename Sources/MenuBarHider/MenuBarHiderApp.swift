import Cocoa
import SwiftUI
import Combine

@main
struct MenuBarHiderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarManager: StatusBarManager!
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusBarManager = StatusBarManager()
    }
}

// MARK: - Core Menu Bar Manager
@MainActor
final class StatusBarManager: NSObject, ObservableObject, NSWindowDelegate {
    
    // Created in right-to-left order:
    // [Icons: Always Hide] | sepAlwaysHide | [Icons: Show] | sepCollapsible | btnToggle | [Icons: Always Show]
    private let btnToggle: NSStatusItem
    private let sepCollapsible: NSStatusItem
    private let sepAlwaysHide: NSStatusItem
    
    private var lastKnownHiddenLength: CGFloat = 10_000
    private var hiddenLength: CGFloat {
        if let widestScreen = NSScreen.screens.map({ $0.frame.width }).max() {
            lastKnownHiddenLength = widestScreen + 100
        }
        return lastKnownHiddenLength
    }
    private let expandedSpacerLength: CGFloat = 1
    
    private var autoHideWorkItem: DispatchWorkItem?
    private var settingsWindow: NSWindow?
    
    // Persists collapsed/expanded state across restarts
    @Published var isCollapsed: Bool {
        didSet {
            UserDefaults.standard.set(isCollapsed, forKey: "isCollapsed")
            applyState()
        }
    }
    
    // Setup / Edit mode is NEVER restored on launch — always starts in normal mode
    @Published var isSetupMode: Bool = false {
        didSet { applyState() }
    }
    
    @Published private(set) var hasSetupOrderWarning = false

    @Published var isAutoHideEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isAutoHideEnabled, forKey: "isAutoHideEnabled")
            resetAutoHideTimer()
        }
    }
    
    @Published var autoHideDelay: Double {
        didSet {
            UserDefaults.standard.set(autoHideDelay, forKey: "autoHideDelay")
            resetAutoHideTimer()
        }
    }
    
    override init() {
        // 1. Restore all saved user preferences across restarts
        let savedCollapsed = UserDefaults.standard.object(forKey: "isCollapsed") as? Bool ?? true
        let savedAutoHide = UserDefaults.standard.object(forKey: "isAutoHideEnabled") as? Bool ?? true
        let savedDelay = UserDefaults.standard.object(forKey: "autoHideDelay") as? Double ?? 10.0
        
        self.isCollapsed = savedCollapsed
        self.isAutoHideEnabled = savedAutoHide
        self.autoHideDelay = savedDelay
        
        // 2. Claim the right end of the status area on first launch so every icon that
        //    isn't arranged yet starts in the Always Hide zone. macOS drops new status
        //    items at the left end, so apps added later land there too.
        Self.seedPreferredPosition("MBH_Toggle_v2", 0)
        Self.seedPreferredPosition("MBH_SepShow_v2", 1)
        Self.seedPreferredPosition("MBH_SepAlwaysHide_v2", 2)

        // 3. Use the persistent autosave keys preserving user's configured positions
        btnToggle = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        sepCollapsible = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        sepAlwaysHide = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        btnToggle.autosaveName = "MBH_Toggle_v2"
        sepCollapsible.autosaveName = "MBH_SepShow_v2"
        sepAlwaysHide.autosaveName = "MBH_SepAlwaysHide_v2"
        
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        configureButtons()
        
        // 4. Apply state cleanly without opening setup mode or settings window
        applyState()
    }
    
    /// macOS stores each status item's position as its distance from the right edge
    /// under this key; lower sits further right. Seeds only when unset, so the
    /// user's own ⌘-drag arrangement always wins afterwards.
    private static func seedPreferredPosition(_ autosaveName: String, _ position: Int) {
        let key = "NSStatusItem Preferred Position \(autosaveName)"
        if UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(position, forKey: key)
        }
    }
    
    @objc private func screenParametersDidChange(_ notification: Notification) {
        let length = hiddenLength
        guard !isSetupMode else { return }
        sepAlwaysHide.length = length
        if isCollapsed {
            sepCollapsible.length = length
        }
    }

    private func configureButtons() {
        if let btn = btnToggle.button {
            btn.target = self
            btn.action = #selector(onToggleClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        
        if let sep1 = sepCollapsible.button {
            sep1.target = self
            sep1.action = #selector(onToggleClicked(_:))
            sep1.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        
        if let sep2 = sepAlwaysHide.button {
            sep2.target = self
            sep2.action = #selector(onToggleClicked(_:))
            sep2.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }
    
    var isOrderValid: Bool {
        guard
            let toggleX = btnToggle.button?.window?.frame.origin.x,
            let sep1X = sepCollapsible.button?.window?.frame.origin.x,
            let sep2X = sepAlwaysHide.button?.window?.frame.origin.x
        else { return true }
        
        return sep2X <= sep1X && sep1X <= toggleX
    }
    
    private func applyState() {
        autoHideWorkItem?.cancel()
        
        // 1. SETUP / REARRANGE MODE:
        // Only entered when user explicitly chooses "Rearrange Icons"
        if isSetupMode {
            btnToggle.button?.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")
            btnToggle.button?.title = " Done"
            btnToggle.length = NSStatusItem.variableLength
            
            sepCollapsible.button?.image = nil
            sepCollapsible.button?.title = "┃ 👈 Show"
            sepCollapsible.length = NSStatusItem.variableLength
            
            sepAlwaysHide.button?.image = nil
            sepAlwaysHide.button?.title = "┃ 👈 Always Hide"
            sepAlwaysHide.length = NSStatusItem.variableLength
            return
        }
        
        // In normal operating mode, clear all setup text
        btnToggle.button?.title = ""
        btnToggle.length = NSStatusItem.variableLength
        
        if isCollapsed {
            // 2. COLLAPSED MODE: Clean single chevron button (<)
            btnToggle.button?.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Expand")
            
            sepCollapsible.button?.image = nil
            sepCollapsible.button?.title = " " // Non-empty string forces AppKit to honor length
            sepCollapsible.length = hiddenLength
            
            sepAlwaysHide.button?.image = nil
            sepAlwaysHide.button?.title = " "
            sepAlwaysHide.length = hiddenLength
        } else {
            // 3. EXPANDED MODE: Reveal 'Show' zone, keep 'Always Hide' pushed off-screen
            btnToggle.button?.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Collapse")
            
            sepCollapsible.button?.image = nil
            sepCollapsible.button?.title = ""
            sepCollapsible.length = expandedSpacerLength
            
            sepAlwaysHide.button?.image = nil
            sepAlwaysHide.button?.title = " "
            sepAlwaysHide.length = hiddenLength
            
            resetAutoHideTimer()
        }
    }
    
    private func resetAutoHideTimer() {
        autoHideWorkItem?.cancel()
        guard !isCollapsed, !isSetupMode, isAutoHideEnabled else { return }
        
        let workItem = DispatchWorkItem { [weak self] in
            self?.isCollapsed = true
        }
        autoHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideDelay, execute: workItem)
    }
    
    @objc private func onToggleClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        
        // Right-click or Ctrl+click opens the context menu
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            presentContextMenu(on: sender)
            return
        }
        
        // Left-click:
        if isSetupMode {
            setSetupMode(false)
        } else {
            isCollapsed.toggle()
        }
    }
    
    private func presentContextMenu(on button: NSStatusBarButton) {
        let menu = NSMenu()
        
        let setupTitle = isSetupMode ? "Finish Rearranging (Lock & Hide)" : "Rearrange Icons (Show Section Dividers)"
        let setupItem = NSMenuItem(title: setupTitle, action: #selector(toggleSetupMode), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)
        
        menu.addItem(.separator())
        
        let prefsItem = NSMenuItem(title: "Settings & Instructions...", action: #selector(openSettingsWindow), keyEquivalent: "")
        prefsItem.target = self
        menu.addItem(prefsItem)
        
        menu.addItem(.separator())
        
        let quitItem = NSMenuItem(title: "Quit MenuBarHider", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
        
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }
    
    @objc private func toggleSetupMode() {
        setSetupMode(!isSetupMode)
    }

    func setSetupMode(_ enabled: Bool) {
        if !enabled {
            if !isOrderValid {
                objectWillChange.send()
                hasSetupOrderWarning = true
                openSettingsWindow()
                return
            }
            hasSetupOrderWarning = false
            isSetupMode = false
            isCollapsed = true
        } else {
            hasSetupOrderWarning = false
            isSetupMode = true
        }
    }
    
    @objc func openSettingsWindow() {
        if settingsWindow == nil {
            let rootView = SettingsView(manager: self)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "MenuBarHider Settings"
            window.center()
            window.contentView = NSHostingView(rootView: rootView)
            window.isReleasedWhenClosed = false
            window.delegate = self
            settingsWindow = window
        }
        
        settingsWindow?.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        window.contentView = nil
        settingsWindow = nil
    }
}

// MARK: - Settings & Instructions Window
@MainActor
struct SettingsView: View {
    @ObservedObject var manager: StatusBarManager
    private let delayOptions: [Double] = [5, 10, 15, 30, 60]
    
    var body: some View {
        Form {
            Section("How to Move Icons into the 3 Sections") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("To organize your menu bar icons:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Right-click the menu bar arrow and select **Rearrange Icons**.")
                        Text("2. Hold down the **⌘ (Command)** key on your keyboard.")
                        Text("3. Drag any menu bar icons between the visible `┃` dividers.")
                        Text("4. Click **✓ Done** in the menu bar when finished.")
                    }
                    .font(.caption)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    
                    Toggle("Rearrange Mode (Show Dividers in Menu Bar)", isOn: Binding(
                        get: { manager.isSetupMode },
                        set: { manager.setSetupMode($0) }
                    ))
                        .toggleStyle(.switch)
                        .fontWeight(.medium)

                    if manager.hasSetupOrderWarning {
                        Text("Dividers are out of order. Arrange Always Hide, Show, then Done from left to right and try again.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            
            Section("Auto-Hide Timer") {
                Toggle("Automatically collapse after opening", isOn: $manager.isAutoHideEnabled)
                
                if manager.isAutoHideEnabled {
                    Picker("Hide delay:", selection: $manager.autoHideDelay) {
                        ForEach(delayOptions, id: \.self) { seconds in
                            Text("\(Int(seconds))s").tag(seconds)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 360)
    }
}
