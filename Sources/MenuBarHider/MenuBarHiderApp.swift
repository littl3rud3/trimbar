import Cocoa
import ApplicationServices
import SwiftUI
import Combine
import os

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

// MARK: - Menu Bar Icon Spacing
/// The system-wide gap between menu bar icons. On displays with a camera
/// housing, status items that don't fit right of it are not drawn at all, so
/// tighter spacing is the only way to fit more of them without Screen Recording.
/// The values live in the current host's global domain, where every app reads
/// them when it creates its status items.
enum MenuBarSpacing: String, CaseIterable, Identifiable {
    case system, compact, tight, custom

    static let spacingKey = "NSStatusItemSpacing"
    static let paddingKey = "NSStatusItemSelectionPadding"
    static let selectable: [MenuBarSpacing] = [.system, .compact, .tight]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Default"
        case .compact: return "Compact"
        case .tight: return "Tight"
        case .custom: return "Custom"
        }
    }

    private var values: (spacing: Int, padding: Int)? {
        switch self {
        case .compact: return (10, 8)
        case .tight: return (6, 6)
        case .system, .custom: return nil
        }
    }

    static var current: MenuBarSpacing {
        let spacing = read(spacingKey)
        let padding = read(paddingKey)
        if spacing == nil && padding == nil { return .system }
        return selectable.first { $0.values?.spacing == spacing && $0.values?.padding == padding } ?? .custom
    }

    func apply() {
        guard self != .custom else { return }
        Self.write(values.map { $0.spacing as NSNumber }, for: Self.spacingKey)
        Self.write(values.map { $0.padding as NSNumber }, for: Self.paddingKey)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }

    private static func read(_ key: String) -> Int? {
        (CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication,
                                kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? NSNumber)?.intValue
    }

    private static func write(_ value: NSNumber?, for key: String) {
        CFPreferencesSetValue(key as CFString, value, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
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
    
    private lazy var newIconPlacer = NewIconPlacer(manager: self)
    fileprivate private(set) var isPlacingNewIcon = false

    // Persists collapsed/expanded state across restarts
    @Published var isCollapsed: Bool {
        willSet {
            // Command-drags made while expanded are only visible before collapsing.
            if newValue, !isCollapsed, !isSetupMode, !isPlacingNewIcon {
                newIconPlacer.recordZones(authoritative: false)
            }
        }
        didSet {
            UserDefaults.standard.set(isCollapsed, forKey: "isCollapsed")
            applyState()
            if !isCollapsed { newIconPlacer.scheduleZoneSnapshot() }
        }
    }
    
    // Setup / Edit mode is NEVER restored on launch — always starts in normal mode
    @Published private(set) var isSetupMode: Bool = false {
        didSet {
            if isSetupMode { isPlacingNewIcon = false }
            applyState()
        }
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
    
    @Published private(set) var hasAccessibilityAccess = AXIsProcessTrusted()

    @Published var moveNewIconsToShow: Bool {
        didSet {
            UserDefaults.standard.set(moveNewIconsToShow, forKey: "moveNewIconsToShow")
            if !moveNewIconsToShow { newIconPlacer.cancelPendingWork() }
        }
    }

    @Published var menuBarSpacing = MenuBarSpacing.current {
        didSet {
            guard menuBarSpacing != oldValue else { return }
            menuBarSpacing.apply()
        }
    }

    /// True when an attached display has a camera housing in its menu bar.
    var hasNotchedDisplay: Bool {
        NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
    }

    private static let accessibilityPromptKey = "hasRequestedAccessibilityAccess"

    override init() {
        // 1. Restore all saved user preferences across restarts
        let savedCollapsed = UserDefaults.standard.object(forKey: "isCollapsed") as? Bool ?? true
        let savedAutoHide = UserDefaults.standard.object(forKey: "isAutoHideEnabled") as? Bool ?? true
        let savedDelay = UserDefaults.standard.object(forKey: "autoHideDelay") as? Double ?? 10.0
        let savedMoveNewIcons = UserDefaults.standard.object(forKey: "moveNewIconsToShow") as? Bool ?? true
        
        self.isCollapsed = savedCollapsed
        self.isAutoHideEnabled = savedAutoHide
        self.autoHideDelay = savedDelay
        self.moveNewIconsToShow = savedMoveNewIcons
        
        // 2. Use the persistent autosave keys preserving user's configured positions.
        //    Never pre-seed these positions: doing so claims the rightmost slots and
        //    forces every unarranged icon into the hidden zone.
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
        
        // 3. Apply state cleanly without opening setup mode or settings window
        applyState()
        newIconPlacer.startObserving()
        if moveNewIconsToShow, !hasAccessibilityAccess,
           !UserDefaults.standard.bool(forKey: Self.accessibilityPromptKey) {
            requestAccessibilityAccess()
        }
    }
    
    @objc private func screenParametersDidChange(_ notification: Notification) {
        guard !isSetupMode else { return }
        applySpacerLengths()
    }

    private func requestAccessibilityAccess() {
        UserDefaults.standard.set(true, forKey: Self.accessibilityPromptKey)
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        hasAccessibilityAccess = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }

    func openAccessibilitySettings() {
        requestAccessibilityAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    fileprivate func beginNewIconPlacement() {
        isPlacingNewIcon = true
        applyState()
    }

    fileprivate func endNewIconPlacement() {
        guard isPlacingNewIcon else { return }
        isPlacingNewIcon = false
        applyState()
    }

    fileprivate var dividerFrames: (alwaysHide: CGRect, collapsible: CGRect, toggle: CGRect)? {
        guard let alwaysHide = sepAlwaysHide.button?.window?.frame,
              let collapsible = sepCollapsible.button?.window?.frame,
              let toggle = btnToggle.button?.window?.frame,
              !alwaysHide.isEmpty, !collapsible.isEmpty, !toggle.isEmpty,
              alwaysHide.minX < collapsible.minX, collapsible.minX < toggle.minX
        else { return nil }
        return (alwaysHide, collapsible, toggle)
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
            btnToggle.button?.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Expand")
        } else {
            btnToggle.button?.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Collapse")
        }
        if isPlacingNewIcon {
            // Narrow blank dividers: wide enough to aim a drop at, but with
            // nothing drawn, so a move doesn't look like Rearrange Mode.
            sepCollapsible.button?.image = nil
            sepCollapsible.button?.title = " "
            sepCollapsible.length = NSStatusItem.variableLength
            sepAlwaysHide.button?.image = nil
            sepAlwaysHide.button?.title = " "
            sepAlwaysHide.length = NSStatusItem.variableLength
            return
        }

        // A non-empty title makes AppKit honor a large length. Small spacers use
        // an empty title so they stay truly 1pt wide.
        sepCollapsible.button?.image = nil
        sepCollapsible.button?.title = isCollapsed ? " " : ""
        sepAlwaysHide.button?.image = nil
        sepAlwaysHide.button?.title = isCollapsed ? "" : " "

        applySpacerLengths()

        if !isCollapsed {
            resetAutoHideTimer()
        }
    }

    /// Exactly one divider is ever expanded to the hidden width. Expanding both at
    /// once makes macOS lay status items out across every display's menu bar, which
    /// spreads icons across the screen on multi-monitor setups. One full-width
    /// spacer still hides everything to its left, on every attached display.
    private func applySpacerLengths() {
        guard !isSetupMode, !isPlacingNewIcon else { return }

        if isCollapsed {
            sepAlwaysHide.length = expandedSpacerLength
            sepCollapsible.length = hiddenLength
        } else {
            sepCollapsible.length = expandedSpacerLength
            sepAlwaysHide.length = hiddenLength
        }
    }
    
    private func resetAutoHideTimer() {
        autoHideWorkItem?.cancel()
        guard !isCollapsed, !isSetupMode, !isPlacingNewIcon, isAutoHideEnabled else { return }
        
        let workItem = DispatchWorkItem { [weak self] in
            self?.isCollapsed = true
        }
        autoHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHideDelay, execute: workItem)
    }
    
    @objc private func onToggleClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent,
              event.cgEvent?.getIntegerValueField(.eventSourceUserData) != NewIconPlacer.dragEventTag
        else { return }
        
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
            // Every zone is on screen in Rearrange Mode, so this is the one
            // reliable moment to remember where the user put each app.
            newIconPlacer.recordZones(authoritative: true)
            isSetupMode = false
            isCollapsed = true
        } else {
            hasSetupOrderWarning = false
            isSetupMode = true
        }
    }
    
    @objc func openSettingsWindow() {
        hasAccessibilityAccess = AXIsProcessTrusted()
        if settingsWindow == nil {
            let rootView = SettingsView(manager: self)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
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

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        hasAccessibilityAccess = AXIsProcessTrusted()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        window.contentView = nil
        settingsWindow = nil
    }
}

// MARK: - New Icon Placement
fileprivate enum MenuBarZone: String, Comparable {
    case alwaysHide, show, alwaysShow

    private var rank: Int {
        switch self {
        case .alwaysHide: return 0
        case .show: return 1
        case .alwaysShow: return 2
        }
    }

    static func < (lhs: MenuBarZone, rhs: MenuBarZone) -> Bool { lhs.rank < rhs.rank }
}

/// Finds status items of launched apps through Accessibility and Command-drags
/// them out of Always Hide. New apps go to Show; relaunched apps return to the
/// zone they were last seen in, because macOS drops a relaunched app's icon at
/// the left end of the status area, which is the Always Hide zone.
@MainActor
private final class NewIconPlacer: NSObject {
    private struct Placement {
        let bundleID: String
        let app: NSRunningApplication
        let items: [AXUIElement]
        let target: MenuBarZone
        let isNewApp: Bool
    }

    private enum ItemPlacementResult {
        case resolved
        case failed
        case mouseBusy
        case interrupted
    }

    private struct ZoneFrames {
        let alwaysHide: CGRect
        let collapsible: CGRect
        let toggle: CGRect

        func zone(of point: CGPoint) -> MenuBarZone? {
            if point.x < alwaysHide.minX { return .alwaysHide }
            if point.x > toggle.maxX { return .alwaysShow }
            if point.x >= alwaysHide.maxX && point.x <= collapsible.minX { return .show }
            return nil
        }
    }

    private struct PlacementGeometry {
        let center: CGPoint
        let frames: ZoneFrames
        let targetZone: MenuBarZone

        var zone: MenuBarZone? { frames.zone(of: center) }
        var isInAlwaysHide: Bool { zone == .alwaysHide }
        var isOutsideAlwaysHide: Bool { center.x > frames.alwaysHide.maxX }
        var isInTarget: Bool { zone == targetZone }
        var targetFrame: CGRect { targetZone == .alwaysShow ? frames.toggle : frames.collapsible }
        var target: CGPoint {
            targetZone == .alwaysShow
                ? CGPoint(x: frames.toggle.maxX - 2, y: center.y)
                : CGPoint(x: frames.collapsible.minX + 2, y: center.y)
        }
    }

    static let dragEventTag: Int64 = 0x4D424844
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "MenuBarHider", category: "placement")
    private static let knownAppsKey = "knownStatusItemApps"
    private static let placementFailuresKey = "statusItemPlacementFailures"
    private static let zonesKey = "statusItemZones"
    private static let positionsKey = "statusItemPositions"
    private static let positionKeyPrefix = "NSStatusItem Preferred Position "
    private static let positionRestoreDelay: TimeInterval = 0.5
    private static let positionCaptureDelay: TimeInterval = 1
    private static let discoveryDelays: [TimeInterval] = [1.5, 4, 10]
    private static let startupRestoreDelay: TimeInterval = 3
    private static let zoneSnapshotDelay: TimeInterval = 0.5
    private static let accessibilityTimeout: Float = 0.1
    private weak var manager: StatusBarManager?
    private var knownApps: Set<String>
    private var placementFailures: [String: Int]
    private var savedZones: [String: MenuBarZone]
    private var savedPositions: [String: [String: Double]]
    private var runningBundleIDs: [pid_t: String] = [:]
    private var discoveryWorkItems: [String: [DispatchWorkItem]] = [:]
    private var pendingPlacements: [Placement] = []
    private var activeBundleID: String?
    private var placementTask: Task<Void, Never>?
    private var launchObservation: NSKeyValueObservation?
    private var runningPIDs: Set<pid_t> = []
    private var zoneSnapshotWorkItem: DispatchWorkItem?
    private var commandDragMonitor: Any?

    init(manager: StatusBarManager) {
        self.manager = manager
        if let saved = UserDefaults.standard.stringArray(forKey: Self.knownAppsKey) {
            knownApps = Set(saved)
        } else {
            knownApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            UserDefaults.standard.set(knownApps.sorted(), forKey: Self.knownAppsKey)
        }
        placementFailures = UserDefaults.standard.dictionary(forKey: Self.placementFailuresKey) as? [String: Int] ?? [:]
        let zones = UserDefaults.standard.dictionary(forKey: Self.zonesKey) as? [String: String] ?? [:]
        savedZones = zones.compactMapValues(MenuBarZone.init(rawValue:))
        savedPositions = UserDefaults.standard.dictionary(forKey: Self.positionsKey) as? [String: [String: Double]] ?? [:]
        super.init()
    }

    /// Watches `runningApplications` through KVO. Unlike
    /// `didLaunchApplicationNotification`, it also reports agent (LSUIElement)
    /// apps, which is what most menu bar apps are.
    func startObserving() {
        let apps = NSWorkspace.shared.runningApplications
        runningPIDs = Set(apps.map(\.processIdentifier))
        runningBundleIDs = Dictionary(apps.compactMap { app in app.bundleIdentifier.map { (app.processIdentifier, $0) } },
                                      uniquingKeysWith: { first, _ in first })
        // Apps that quit while MenuBarHider wasn't running lost their positions too.
        let runningIDs = Set(runningBundleIDs.values)
        for bundleID in savedPositions.keys where !runningIDs.contains(bundleID) {
            restorePositions(for: bundleID)
        }
        // A Command-drag in the menu bar is how users move icons between zones.
        // Re-read zones when one ends so the move is remembered.
        commandDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard event.modifierFlags.contains(.command),
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != NewIconPlacer.dragEventTag
            else { return }
            Self.log.notice("Command-drag ended; reading zones")
            Task { @MainActor in
                self?.scheduleZoneSnapshot()
            }
        }
        launchObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            Task { @MainActor in
                self?.runningApplicationsDidChange()
            }
        }
        // Apps started before MenuBarHider (for example at login) may already
        // have dropped their icons into Always Hide.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startupRestoreDelay) { [weak self] in
            self?.restoreRunningApps()
        }
    }

    func cancelPendingWork() {
        for workItem in discoveryWorkItems.values.joined() {
            workItem.cancel()
        }
        discoveryWorkItems.removeAll()
        pendingPlacements.removeAll()
        placementTask?.cancel()
        zoneSnapshotWorkItem?.cancel()
    }

    private func runningApplicationsDidChange() {
        let apps = NSWorkspace.shared.runningApplications
        let current = Set(apps.map(\.processIdentifier))
        let launched = apps.filter { !runningPIDs.contains($0.processIdentifier) }
        let terminated = runningPIDs.subtracting(current).compactMap { runningBundleIDs.removeValue(forKey: $0) }
        runningPIDs = current
        for app in launched {
            if let bundleID = app.bundleIdentifier { runningBundleIDs[app.processIdentifier] = bundleID }
        }
        // Wait for the quitting app's own preference writes to land first.
        for bundleID in Set(terminated) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.positionRestoreDelay) { [weak self] in
                self?.restorePositions(for: bundleID)
            }
        }
        launched.forEach(handleLaunch(of:))
    }

    private func restoreRunningApps() {
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier, let zone = savedZones[bundleID], zone > .alwaysHide,
                  !hasIntactPositions(bundleID)
            else { continue }
            handleLaunch(of: app)
        }
    }

    private var canDiscover: Bool {
        manager?.moveNewIconsToShow == true && AXIsProcessTrusted()
    }

    private func isEligible(_ app: NSRunningApplication) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return false }
        return app.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
            bundleID != Bundle.main.bundleIdentifier &&
            !bundleID.hasPrefix("com.apple.") &&
            app.activationPolicy != .prohibited
    }

    private func handleLaunch(of app: NSRunningApplication) {
        guard isEligible(app), let bundleID = app.bundleIdentifier else { return }
        let isNewApp = !knownApps.contains(bundleID)
        let target: MenuBarZone
        if let saved = savedZones[bundleID] {
            target = saved
        } else if isNewApp {
            target = .show
        } else {
            return
        }
        guard target > .alwaysHide else {
            if isNewApp { markKnown(bundleID) }
            return
        }
        Self.log.notice("Launch \(bundleID, privacy: .public): target \(target.rawValue, privacy: .public), new \(isNewApp), trusted \(AXIsProcessTrusted())")
        guard canDiscover else {
            if isNewApp { markKnown(bundleID) }
            stopDiscovery(for: bundleID)
            return
        }
        guard !app.isTerminated, activeBundleID != bundleID else { return }
        // Some apps (Electron ones such as OpenVPN Connect) relaunch themselves
        // right after starting. The newest process replaces any earlier one.
        stopDiscovery(for: bundleID)
        pendingPlacements.removeAll { $0.bundleID == bundleID }

        let delays = Self.discoveryDelays
        let launchTime = DispatchTime.now()
        discoveryWorkItems[bundleID] = delays.enumerated().map { index, delay in
            let workItem = DispatchWorkItem { [weak self] in
                self?.discoverItems(for: app, bundleID: bundleID, target: target, isNewApp: isNewApp,
                                    isLastCheck: index == delays.count - 1)
            }
            DispatchQueue.main.asyncAfter(deadline: launchTime + delay, execute: workItem)
            return workItem
        }
    }

    private func discoverItems(for app: NSRunningApplication, bundleID: String, target: MenuBarZone,
                               isNewApp: Bool, isLastCheck: Bool) {
        guard canDiscover, !app.isTerminated, !isNewApp || !knownApps.contains(bundleID) else {
            stopDiscovery(for: bundleID)
            return
        }
        let items = statusItems(for: app)
        guard !items.isEmpty else {
            if isLastCheck { stopDiscovery(for: bundleID) }
            return
        }

        stopDiscovery(for: bundleID)
        if manager?.isSetupMode == true {
            if isNewApp { markKnown(bundleID) }
            return
        }
        if !isNewApp, areVisiblyOutsideAlwaysHide(items) {
            Self.log.notice("\(bundleID, privacy: .public) already outside Always Hide")
            capturePositions(for: bundleID)
            return
        }
        Self.log.notice("Queueing \(items.count) item(s) of \(bundleID, privacy: .public) for \(target.rawValue, privacy: .public)")
        pendingPlacements.append(Placement(bundleID: bundleID, app: app, items: items,
                                           target: target, isNewApp: isNewApp))
        startPlacementQueue()
    }

    /// Skips the divider shuffle for a relaunched app whose icons are already on
    /// screen right of Always Hide. Off-screen icons can't be judged reliably.
    private func areVisiblyOutsideAlwaysHide(_ items: [AXUIElement]) -> Bool {
        guard let manager, let frames = zoneFrames(manager: manager) else { return false }
        let screens = NSScreen.screens.map { topLeftFrame($0.frame) }
        return items.allSatisfy { item in
            guard let center = itemCenter(item), screens.contains(where: { $0.contains(center) })
            else { return false }
            return center.x > frames.alwaysHide.maxX
        }
    }

    private func stopDiscovery(for bundleID: String) {
        discoveryWorkItems.removeValue(forKey: bundleID)?.forEach { $0.cancel() }
    }

    private func markKnown(_ bundleID: String) {
        if knownApps.insert(bundleID).inserted {
            UserDefaults.standard.set(knownApps.sorted(), forKey: Self.knownAppsKey)
        }
        if placementFailures.removeValue(forKey: bundleID) != nil {
            UserDefaults.standard.set(placementFailures, forKey: Self.placementFailuresKey)
        }
    }

    private func saveZone(_ zone: MenuBarZone, for bundleID: String) {
        guard savedZones[bundleID] != zone else { return }
        Self.log.notice("Saved zone \(zone.rawValue, privacy: .public) for \(bundleID, privacy: .public)")
        savedZones[bundleID] = zone
        UserDefaults.standard.set(savedZones.mapValues(\.rawValue), forKey: Self.zonesKey)
    }

    private func recordFailedPlacement(for bundleID: String) {
        let failures = placementFailures[bundleID, default: 0] + 1
        if failures >= 3 {
            markKnown(bundleID)
        } else {
            placementFailures[bundleID] = failures
            UserDefaults.standard.set(placementFailures, forKey: Self.placementFailuresKey)
        }
    }

    // MARK: Position memory

    // Every app keeps its status item positions in its own defaults under
    // "NSStatusItem Preferred Position <autosave name>", measured from the right
    // edge of the screen. Apps that remove their status item on quit (Electron
    // apps such as OpenVPN Connect do) make macOS delete that value, so the
    // next launch drops the icon at the far left, into Always Hide. Writing the
    // value back after the app quits lets macOS place the icon where it was,
    // with no visible move. Sandboxed apps keep defaults in their container,
    // which this can't reach; the drag below still covers them.

    private func capturePositions(for bundleID: String) {
        let appID = bundleID as CFString
        CFPreferencesAppSynchronize(appID)
        guard let keys = CFPreferencesCopyKeyList(appID, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        else { return }
        var positions: [String: Double] = [:]
        for key in keys where key.hasPrefix(Self.positionKeyPrefix) {
            if let value = CFPreferencesCopyAppValue(key as CFString, appID) as? NSNumber {
                positions[key] = value.doubleValue
            }
        }
        guard !positions.isEmpty, savedPositions[bundleID] != positions else { return }
        savedPositions[bundleID] = positions
        UserDefaults.standard.set(savedPositions, forKey: Self.positionsKey)
        Self.log.notice("Saved icon positions for \(bundleID, privacy: .public)")
    }

    /// The app still has the positions we last saw, so macOS placed its icons there.
    private func hasIntactPositions(_ bundleID: String) -> Bool {
        guard let positions = savedPositions[bundleID] else { return false }
        let appID = bundleID as CFString
        CFPreferencesAppSynchronize(appID)
        return positions.allSatisfy { key, value in
            (CFPreferencesCopyAppValue(key as CFString, appID) as? NSNumber)?.doubleValue == value
        }
    }

    private func restorePositions(for bundleID: String) {
        guard let positions = savedPositions[bundleID],
              let zone = savedZones[bundleID], zone > .alwaysHide
        else { return }
        let appID = bundleID as CFString
        CFPreferencesAppSynchronize(appID)
        var restored = false
        for (key, value) in positions where CFPreferencesCopyAppValue(key as CFString, appID) == nil {
            CFPreferencesSetAppValue(key as CFString, value as NSNumber, appID)
            restored = true
        }
        guard restored else { return }
        CFPreferencesAppSynchronize(appID)
        Self.log.notice("Restored icon positions for \(bundleID, privacy: .public)")
    }

    // MARK: Zone memory

    /// Records which zone each running app's icons are in.
    /// - Parameter authoritative: `true` right after the user finishes
    ///   rearranging, when every zone is on screen. Otherwise (the Show section
    ///   was just expanded) Always Hide is off screen, so only Show and Always
    ///   Show readings are trusted and an Always Hide reading never overwrites a
    ///   saved zone.
    func recordZones(authoritative: Bool) {
        guard AXIsProcessTrusted(), let manager, let frames = zoneFrames(manager: manager) else {
            Self.log.error("Zone snapshot skipped: trusted \(AXIsProcessTrusted()), frames \(self.manager?.dividerFrames != nil)")
            return
        }
        let screens = NSScreen.screens.map { topLeftFrame($0.frame) }
        for app in NSWorkspace.shared.runningApplications where isEligible(app) {
            guard let bundleID = app.bundleIdentifier,
                  activeBundleID != bundleID, discoveryWorkItems[bundleID] == nil,
                  !pendingPlacements.contains(where: { $0.bundleID == bundleID })
            else { continue }
            let zones = statusItems(for: app).compactMap { item -> MenuBarZone? in
                guard let center = itemCenter(item),
                      authoritative || screens.contains(where: { $0.contains(center) })
                else { return nil }
                return frames.zone(of: center)
            }
            guard let zone = zones.max() else { continue }
            if zone > .alwaysHide { capturePositions(for: bundleID) }
            Self.log.debug("Snapshot \(bundleID, privacy: .public): \(zone.rawValue, privacy: .public)")
            if authoritative {
                markKnown(bundleID)
                saveZone(zone, for: bundleID)
            } else if zone > .alwaysHide {
                saveZone(zone, for: bundleID)
            }
        }
    }

    /// Off-screen icons are ignored, so this is safe while collapsed too: only
    /// visible Always Show (and, when expanded, Show) icons are recorded.
    func scheduleZoneSnapshot() {
        zoneSnapshotWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let manager = self.manager,
                  !manager.isSetupMode, !manager.isPlacingNewIcon
            else { return }
            self.recordZones(authoritative: false)
        }
        zoneSnapshotWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.zoneSnapshotDelay, execute: workItem)
    }

    // MARK: Placement

    private func startPlacementQueue() {
        guard placementTask == nil, !pendingPlacements.isEmpty else { return }
        placementTask = Task { [weak self] in
            await self?.processPlacements()
        }
    }

    private func processPlacements() async {
        defer {
            placementTask = nil
            startPlacementQueue()
        }
        while !Task.isCancelled, !pendingPlacements.isEmpty {
            let placement = pendingPlacements.removeFirst()
            guard !placement.isNewApp || !knownApps.contains(placement.bundleID) else { continue }
            activeBundleID = placement.bundleID
            await placeItems(for: placement)
            activeBundleID = nil
        }
    }

    private func placeItems(for placement: Placement) async {
        var allResolved = true
        for item in placement.items {
            var result = await place(item, for: placement)
            // Wait out the user's own clicks and drags instead of giving up.
            for _ in 0..<10 where result == .mouseBusy {
                await wait(1)
                result = await place(item, for: placement)
            }
            Self.log.notice("Placement of \(placement.bundleID, privacy: .public): \(String(describing: result), privacy: .public)")
            if result == .resolved {
                // macOS records the new position shortly after the drag.
                let bundleID = placement.bundleID
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.positionCaptureDelay) { [weak self] in
                    self?.capturePositions(for: bundleID)
                }
            }
            switch result {
            case .resolved:
                break
            case .failed, .mouseBusy:
                allResolved = false
            case .interrupted:
                return
            }
        }
        // Relaunched apps are retried on their next launch; only new apps
        // count failures toward the limit.
        guard !Task.isCancelled, placement.isNewApp, !knownApps.contains(placement.bundleID) else { return }
        if allResolved {
            markKnown(placement.bundleID)
            if savedZones[placement.bundleID] == nil { saveZone(placement.target, for: placement.bundleID) }
        } else {
            recordFailedPlacement(for: placement.bundleID)
        }
    }

    private func canPlace(_ placement: Placement) -> Bool {
        !Task.isCancelled && canDiscover && !placement.app.isTerminated &&
            manager?.isSetupMode == false &&
            (!placement.isNewApp || !knownApps.contains(placement.bundleID))
    }

    private func place(_ item: AXUIElement, for placement: Placement) async -> ItemPlacementResult {
        guard let manager, canPlace(placement) else { return .interrupted }
        guard NSEvent.pressedMouseButtons == 0 else { return .mouseBusy }

        manager.beginNewIconPlacement()
        defer { manager.endNewIconPlacement() }
        await wait(0.2)

        guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
        guard let initial = placementGeometry(for: item, target: placement.target, manager: manager)
        else { return .failed }
        // Only icons stuck in Always Hide are moved; anything to its right is
        // where the user (or macOS) put it.
        if initial.isOutsideAlwaysHide { return .resolved }
        guard initial.isInAlwaysHide else { return .failed }

        var geometry = initial
        for attempt in 0..<2 {
            guard NSEvent.pressedMouseButtons == 0 else { return attempt == 0 ? .mouseBusy : .failed }
            let didDrag = await drag(from: geometry.center, to: geometry.target, for: placement)
            guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
            guard didDrag else { return .failed }

            await wait(0.3)
            guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
            guard let firstRead = placementGeometry(for: item, target: placement.target, manager: manager)
            else { return .failed }
            if firstRead.isInTarget { return .resolved }
            guard attempt == 0, firstRead.isInAlwaysHide else { return .failed }

            await wait(0.2)
            guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
            guard let secondRead = placementGeometry(for: item, target: placement.target, manager: manager)
            else { return .failed }
            if secondRead.isInTarget { return .resolved }
            guard secondRead.isInAlwaysHide else { return .failed }
            geometry = secondRead
        }
        return .failed
    }

    private func statusItems(for app: NSRunningApplication) -> [AXUIElement] {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, Self.accessibilityTimeout)
        guard let extras = attribute("AXExtrasMenuBar", of: application),
              CFGetTypeID(extras) == AXUIElementGetTypeID()
        else { return [] }
        let menuBar = extras as! AXUIElement
        AXUIElementSetMessagingTimeout(menuBar, Self.accessibilityTimeout)
        return attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement] ?? []
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success
        else { return nil }
        return value
    }

    private func itemCenter(_ item: AXUIElement) -> CGPoint? {
        AXUIElementSetMessagingTimeout(item, Self.accessibilityTimeout)
        guard let position = attribute(kAXPositionAttribute, of: item),
              let size = attribute(kAXSizeAttribute, of: item),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              dimensions.width > 0, dimensions.height > 0
        else { return nil }
        return CGPoint(x: origin.x + dimensions.width / 2, y: origin.y + dimensions.height / 2)
    }

    /// Converts a Cocoa (bottom-left origin) frame into the top-left global
    /// coordinates that Accessibility and CGEvent use.
    private func topLeftFrame(_ frame: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    private func zoneFrames(manager: StatusBarManager) -> ZoneFrames? {
        guard let frames = manager.dividerFrames else { return nil }
        return ZoneFrames(alwaysHide: topLeftFrame(frames.alwaysHide),
                          collapsible: topLeftFrame(frames.collapsible),
                          toggle: topLeftFrame(frames.toggle))
    }

    private func placementGeometry(for item: AXUIElement, target: MenuBarZone,
                                   manager: StatusBarManager) -> PlacementGeometry? {
        guard let center = itemCenter(item), let frames = zoneFrames(manager: manager) else { return nil }
        let geometry = PlacementGeometry(center: center, frames: frames, targetZone: target)
        let alwaysHideProbe = CGPoint(x: frames.alwaysHide.midX, y: center.y)
        // The dividers, the target and the icon must share a visible menu bar.
        guard frames.alwaysHide.contains(alwaysHideProbe),
              geometry.targetFrame.contains(geometry.target),
              NSScreen.screens.contains(where: {
                  let screen = topLeftFrame($0.frame)
                  return screen.contains(center) && screen.contains(geometry.target) &&
                      screen.contains(alwaysHideProbe)
              })
        else { return nil }
        return geometry
    }

    private func hitTest(_ point: CGPoint, expectedPID: pid_t) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, Self.accessibilityTimeout)
        defer { AXUIElementSetMessagingTimeout(systemWide, 0) }

        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success,
              let element
        else { return false }
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && pid == expectedPID
    }

    private func drag(from start: CGPoint, to target: CGPoint, for placement: Placement) async -> Bool {
        guard let cursor = CGEvent(source: nil)?.location,
              let source = CGEventSource(stateID: .hidSystemState)
        else { return false }

        func mouseEvent(_ type: CGEventType, at point: CGPoint) -> CGEvent? {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .left)
            else { return nil }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: Self.dragEventTag)
            return event
        }
        guard let down = mouseEvent(.leftMouseDown, at: start),
              let up = mouseEvent(.leftMouseUp, at: target)
        else { return false }
        let steps = 5
        let moves = (1..<steps).compactMap { step in
            let x = start.x + (target.x - start.x) * CGFloat(step) / CGFloat(steps)
            return mouseEvent(.leftMouseDragged, at: CGPoint(x: x, y: start.y))
        }
        guard moves.count == steps - 1, let lastMove = mouseEvent(.leftMouseDragged, at: target),
              canPlace(placement), manager?.isPlacingNewIcon == true,
              hitTest(start, expectedPID: placement.app.processIdentifier),
              NSEvent.pressedMouseButtons == 0
        else { return false }

        var dragLocation = start
        down.post(tap: .cghidEventTap)
        for move in moves + [lastMove] {
            await wait(0.025)
            guard !Task.isCancelled, manager?.isPlacingNewIcon == true else { break }
            dragLocation = move.location
            move.post(tap: .cghidEventTap)
        }
        await wait(0.025)
        up.location = dragLocation
        up.post(tap: .cghidEventTap)
        await wait(0.025)
        CGWarpMouseCursorPosition(cursor)
        return dragLocation == target
    }

    private func wait(_ delay: TimeInterval) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                continuation.resume()
            }
        }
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
            
            NewAppsSettingsSection(
                moveNewIconsToShow: $manager.moveNewIconsToShow,
                hasAccessibilityAccess: manager.hasAccessibilityAccess,
                grantAccess: manager.openAccessibilitySettings
            )

            MenuBarSpacingSection(spacing: $manager.menuBarSpacing,
                                  hasNotchedDisplay: manager.hasNotchedDisplay)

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
        .frame(width: 480, height: 560)
    }
}

private struct MenuBarSpacingSection: View {
    @Binding var spacing: MenuBarSpacing
    let hasNotchedDisplay: Bool

    private var options: [MenuBarSpacing] {
        spacing == .custom ? MenuBarSpacing.selectable + [.custom] : MenuBarSpacing.selectable
    }

    var body: some View {
        Section("Icon Spacing") {
            Picker("Space between icons:", selection: $spacing) {
                ForEach(options) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            Text(hasNotchedDisplay
                 ? "Icons that don't fit beside the camera housing are hidden by macOS. Tighter spacing fits more of them. Apps pick up the change when they restart; log out and back in to apply it everywhere."
                 : "Tighter spacing fits more icons in the menu bar. Apps pick up the change when they restart; log out and back in to apply it everywhere.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct NewAppsSettingsSection: View {
    @Binding var moveNewIconsToShow: Bool
    let hasAccessibilityAccess: Bool
    let grantAccess: () -> Void

    var body: some View {
        Section("New Apps") {
            Toggle("Move new app icons to the Show section", isOn: $moveNewIconsToShow)
            HStack {
                if hasAccessibilityAccess {
                    Text("Accessibility access granted")
                } else {
                    Text("Accessibility access needed")
                }
                Spacer()
                Button("Grant Access…", action: grantAccess)
                    .disabled(hasAccessibilityAccess)
            }
        }
    }
}
