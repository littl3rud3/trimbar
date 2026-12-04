import Cocoa
import ApplicationServices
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
    
    private lazy var newIconPlacer = NewIconPlacer(manager: self)
    fileprivate private(set) var isPlacingNewIcon = false

    // Persists collapsed/expanded state across restarts
    @Published var isCollapsed: Bool {
        didSet {
            UserDefaults.standard.set(isCollapsed, forKey: "isCollapsed")
            applyState()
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

    fileprivate var placementDividerFrames: (alwaysHide: CGRect, collapsible: CGRect)? {
        guard let alwaysHide = sepAlwaysHide.button?.window?.frame,
              let collapsible = sepCollapsible.button?.window?.frame,
              let toggle = btnToggle.button?.window?.frame,
              !alwaysHide.isEmpty, !collapsible.isEmpty,
              alwaysHide.minX < collapsible.minX, collapsible.minX < toggle.minX
        else { return nil }
        return (alwaysHide, collapsible)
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
            sepCollapsible.button?.title = "┃"
            sepCollapsible.length = NSStatusItem.variableLength
            sepAlwaysHide.button?.title = "┃"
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
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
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
@MainActor
private final class NewIconPlacer: NSObject {
    private struct Placement {
        let bundleID: String
        let app: NSRunningApplication
        let items: [AXUIElement]
    }

    private enum ItemPlacementResult {
        case resolved
        case failed
        case mouseBusy
        case interrupted
    }

    private struct PlacementGeometry {
        let center: CGPoint
        let alwaysHide: CGRect
        let collapsible: CGRect

        var isInAlwaysHide: Bool { center.x < alwaysHide.minX }
        var isInShow: Bool { center.x >= alwaysHide.maxX && center.x <= collapsible.minX }
        var target: CGPoint { CGPoint(x: collapsible.minX + 2, y: center.y) }
    }

    static let dragEventTag: Int64 = 0x4D424844
    private static let knownAppsKey = "knownStatusItemApps"
    private static let placementFailuresKey = "statusItemPlacementFailures"
    private static let discoveryDelays: [TimeInterval] = [1.5, 4, 10]
    private static let accessibilityTimeout: Float = 0.1
    private weak var manager: StatusBarManager?
    private var knownApps: Set<String>
    private var placementFailures: [String: Int]
    private var discoveryWorkItems: [String: [DispatchWorkItem]] = [:]
    private var pendingPlacements: [Placement] = []
    private var activeBundleID: String?
    private var placementTask: Task<Void, Never>?

    init(manager: StatusBarManager) {
        self.manager = manager
        if let saved = UserDefaults.standard.stringArray(forKey: Self.knownAppsKey) {
            knownApps = Set(saved)
        } else {
            knownApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            UserDefaults.standard.set(knownApps.sorted(), forKey: Self.knownAppsKey)
        }
        placementFailures = UserDefaults.standard.dictionary(forKey: Self.placementFailuresKey) as? [String: Int] ?? [:]
        super.init()
    }

    func startObserving() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(applicationDidLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
    }

    func cancelPendingWork() {
        for workItem in discoveryWorkItems.values.joined() {
            workItem.cancel()
        }
        discoveryWorkItems.removeAll()
        pendingPlacements.removeAll()
        placementTask?.cancel()
    }

    @objc nonisolated private func applicationDidLaunch(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return }
        DispatchQueue.main.async { [weak self] in
            self?.handleLaunch(of: app)
        }
    }

    private var canDiscover: Bool {
        manager?.moveNewIconsToShow == true && AXIsProcessTrusted()
    }

    private func handleLaunch(of app: NSRunningApplication) {
        guard let bundleID = app.bundleIdentifier,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              bundleID != Bundle.main.bundleIdentifier,
              !bundleID.hasPrefix("com.apple."),
              !knownApps.contains(bundleID)
        else { return }
        guard canDiscover else {
            markKnown(bundleID)
            stopDiscovery(for: bundleID)
            return
        }
        guard !app.isTerminated, discoveryWorkItems[bundleID] == nil,
              activeBundleID != bundleID,
              !pendingPlacements.contains(where: { $0.bundleID == bundleID })
        else { return }

        let delays = Self.discoveryDelays
        let launchTime = DispatchTime.now()
        discoveryWorkItems[bundleID] = delays.enumerated().map { index, delay in
            let workItem = DispatchWorkItem { [weak self] in
                self?.discoverItems(for: app, bundleID: bundleID, isLastCheck: index == delays.count - 1)
            }
            DispatchQueue.main.asyncAfter(deadline: launchTime + delay, execute: workItem)
            return workItem
        }
    }

    private func discoverItems(for app: NSRunningApplication, bundleID: String, isLastCheck: Bool) {
        guard canDiscover, !app.isTerminated, !knownApps.contains(bundleID) else {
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
            markKnown(bundleID)
            return
        }
        pendingPlacements.append(Placement(bundleID: bundleID, app: app, items: items))
        startPlacementQueue()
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

    private func recordFailedPlacement(for bundleID: String) {
        let failures = placementFailures[bundleID, default: 0] + 1
        if failures >= 3 {
            markKnown(bundleID)
        } else {
            placementFailures[bundleID] = failures
            UserDefaults.standard.set(placementFailures, forKey: Self.placementFailuresKey)
        }
    }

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
            guard !knownApps.contains(placement.bundleID) else { continue }
            activeBundleID = placement.bundleID
            await placeItems(for: placement)
            activeBundleID = nil
        }
    }

    private func placeItems(for placement: Placement) async {
        var allResolved = true
        for item in placement.items {
            var result = await place(item, for: placement)
            if result == .mouseBusy {
                await wait(0.6)
                result = await place(item, for: placement)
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
        guard !Task.isCancelled, !knownApps.contains(placement.bundleID) else { return }
        if allResolved {
            markKnown(placement.bundleID)
        } else {
            recordFailedPlacement(for: placement.bundleID)
        }
    }

    private func canPlace(_ placement: Placement) -> Bool {
        !Task.isCancelled && canDiscover && !placement.app.isTerminated &&
            manager?.isSetupMode == false && !knownApps.contains(placement.bundleID)
    }

    private func place(_ item: AXUIElement, for placement: Placement) async -> ItemPlacementResult {
        guard let manager, canPlace(placement) else { return .interrupted }
        guard NSEvent.pressedMouseButtons == 0 else { return .mouseBusy }

        manager.beginNewIconPlacement()
        defer { manager.endNewIconPlacement() }
        await wait(0.4)

        guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
        guard let initial = placementGeometry(for: item, manager: manager) else { return .failed }
        if initial.isInShow || initial.center.x > initial.alwaysHide.maxX { return .resolved }
        guard initial.isInAlwaysHide else { return .failed }

        var geometry = initial
        for attempt in 0..<2 {
            guard NSEvent.pressedMouseButtons == 0 else { return attempt == 0 ? .mouseBusy : .failed }
            let didDrag = await drag(from: geometry.center, to: geometry.target, for: placement)
            guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
            guard didDrag else { return .failed }

            await wait(0.5)
            guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
            guard let firstRead = placementGeometry(for: item, manager: manager) else { return .failed }
            if firstRead.isInShow { return .resolved }
            guard attempt == 0, firstRead.isInAlwaysHide else { return .failed }

            await wait(0.2)
            guard canPlace(placement), manager.isPlacingNewIcon else { return .interrupted }
            guard let secondRead = placementGeometry(for: item, manager: manager) else { return .failed }
            if secondRead.isInShow { return .resolved }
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

    private func placementGeometry(for item: AXUIElement, manager: StatusBarManager) -> PlacementGeometry? {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height,
              let center = itemCenter(item),
              let frames = manager.placementDividerFrames
        else { return nil }

        func topLeftFrame(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        }
        let alwaysHide = topLeftFrame(frames.alwaysHide)
        let collapsible = topLeftFrame(frames.collapsible)
        let geometry = PlacementGeometry(center: center, alwaysHide: alwaysHide, collapsible: collapsible)
        // Both dividers and the icon must share a visible menu bar.
        guard alwaysHide.contains(CGPoint(x: alwaysHide.midX, y: center.y)),
              collapsible.contains(geometry.target),
              screens.contains(where: {
                  let screen = topLeftFrame($0.frame)
                  return screen.contains(center) && screen.contains(geometry.target) &&
                      screen.contains(CGPoint(x: alwaysHide.midX, y: center.y))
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
        .frame(width: 480, height: 420)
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
