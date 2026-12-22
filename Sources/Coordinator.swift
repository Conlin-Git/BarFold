import AppKit
import ServiceManagement
import SwiftUI
import os

let trace = Logger(subsystem: "com.conlin.BarFold", category: "state")

#if !BARFOLD_TESTING
@main @MainActor struct BarFold {
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = Coordinator()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}
#endif

@MainActor
final class Coordinator: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
  enum State { case expanded, closed, normal, floating, interacting, paused }
  @Published var state = State.expanded {
    didSet {
      guard oldValue != state else { return }
      if state != .normal { heldOpen = false }
      trace.notice("state \(String(describing: oldValue), privacy: .public) -> \(String(describing: self.state), privacy: .public)")
      schedulePointerCheck()
      if state == .closed {
        if oldValue != .floating && !pendingApps.isEmpty { refreshMembership() }
        schedulePinRestore()
        rememberPins()
        startBadges()
        if holdWanted { DispatchQueue.main.async { [weak self] in self?.openHeld() } }
        if let command = queuedCommand {
          // The bar can fail to fold. A link must not take effect much later.
          let waited = ProcessInfo.processInfo.systemUptime - queuedAt
          queuedCommand = nil
          if waited < 60 { DispatchQueue.main.async { [weak self] in self?.run(command) } }
        }
      } else if state != .floating {
        stopMembership()
        if heldOpen { refreshMembership() }
      }
      if state != .floating {
        if strip.numbered { strip.numbered = false }
        if strip.open != nil { strip.open = nil }
      }
      // Nothing acts on a condition while paused. Judge them again afterwards.
      if state == .paused {
        scheduleConditionPoll()
      } else if oldValue == .paused {
        resumedFromPause = true
        evaluateAutomation()
      }
    }
  }
  @Published var page = 0
  @Published var ax = false
  @Published var capture = false
  @Published var login = false
  @Published var message = ""
  @Published var layout = Layout() {
    didSet { refreshSearch() }
  }
  @Published var items = [Item]() {
    didSet {
      syncShortcuts()
      refreshSearch()
      startBadges()
    }
  }
  let strip = StripContent()
  let search = SearchContent()
  var searchPanel: SearchPanel?
  @Published var images = [String: NSImage]() {
    didSet {
      snapshotHashes = snapshotHashes.filter { images[$0.key] === oldValue[$0.key] }
      staleImages = staleImages.filter { images[$0] != nil && images[$0] === oldValue[$0] }
      strip.images = images
    }
  }
  @Published var busy = false
  private(set) var layoutReady = false
  @Published var moving = false
  @Published var undoStack = [LayoutUndo]()
  @Published var automation = Automation()
  var context: @MainActor (Set<ConditionContext.Sensor>) -> ConditionContext = {
    ConditionContext.current($0)
  }
  @Published var activeRules = Set<UUID>()
  @Published var holdReason: Condition?
  @Published var quietReason: Condition?
  var conditionTimer: Timer?, pollJob: Task<Void, Never>?
  var readMicrophone: @Sendable () async -> Bool = MediaUse.sampleMicrophone
  var cameraSeen: TimeInterval?, microphoneSeen: TimeInterval?
  var mediaGrace: TimeInterval = 8
  var automationJob: Task<Void, Never>?, holdJob: Task<Void, Never>?
  var proposeJob: Task<Void, Never>?
  var automationDelay = Duration.seconds(1)
  var powerSource: CFRunLoopSource?
  // A condition asks for the folded section to stay in the menu bar.
  @Published var quiet = false
  var quietWanted = false
  var holdWanted = false, holdDismissed = false, heldOpen = false
  var holdResumeAt: TimeInterval?
  // The conditions changed and are about to be judged again.
  var judging = false, resumedFromPause = false
  var moveRequest: MoveRequest?
  var promptPanel: NSPanel?
  var queuedCommand: Command? { didSet { queuedAt = ProcessInfo.processInfo.systemUptime } }
  var queuedAt: TimeInterval = 0
  var launchCommands = [Command]()
  var badgeJob: Task<Void, Never>?
  var badgeDelay = Duration.seconds(8)
  var readBadges: @Sendable ([String]) async -> [String: String] = Badges.read
  var dockApps: @MainActor () -> Set<String> = {
    Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
      .compactMap(\.bundleIdentifier))
  }
  private var positionTimer: Timer?
  private var positionJob: Task<Void, Never>?
  var monitorMask: NSEvent.EventTypeMask = []
  var snapshotHashes: [String: Int] = [:]
  var stripHover = false
  private var missedEntry = false
  let updates = UpdateService()
  let supported = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 13
  let defaults = UserDefaults.standard
  var autoRehide: Bool { defaults.object(forKey: "autoRehide") as? Bool ?? true }
  private let storage = URL.applicationSupportDirectory.appendingPathComponent(
    "BarFold/layout.json")
  let discovery = Discovery()
  var window: NSWindow?, panel: StripPanel?
  var a: NSStatusItem!, b: NSStatusItem!, entry: NSStatusItem!
  var scanJob: Task<Void, Never>?, snapshotJob: Task<Void, Never>?, actionJob: Task<Void, Never>?,
    rescanJob: Task<Void, Never>?
  var timer: Timer?, outsideSince: TimeInterval?
  var verifyJob: Task<Void, Never>?, hoverJob: Task<Void, Never>?, popupJob: Task<Void, Never>?
  var membershipJob: Task<Void, Never>?
  struct PendingApp {
    let process: ProcessInfoItem
    let pins: Set<String>
    // Only an observed launch may move an icon back.
    var restores = true
  }
  var pendingApps = [pid_t: PendingApp]()
  private var appObservation: NSKeyValueObservation?
  var pendingPins = [String: Item]()
  var pinJob: Task<Void, Never>?
  var restoringPin = false
  // A look at every app behind the folded markers, and when the last one ended.
  var lookJob: Task<Void, Never>?
  var lookedAt: TimeInterval = 0, lookInterval: TimeInterval = 60
  private var checkedLoginItems = false
  // Icons seen in this run whose rows were cleared since.
  var lastSeen = [Item](), pinsRemembered = false
  // Icons behind the fold in ordinary mode. They serve the unread badges only.
  var foldedItems = [Item](), foldedStale = true, foldedAt: TimeInterval?
  // Snapshots from before an appearance change.
  var staleImages = Set<String>(), outdatedTint = false
  var renewJob: Task<Void, Never>?
  var renewDelay = Duration.seconds(2), assumeIdle = false
  private(set) var announced = Set<String>()
  var presentHint: (Coordinator) -> (String) -> Void = Coordinator.showHint
  var menuOpen = false, layoutSession = false
  var monitorPopup = false, lastPopupCheck: TimeInterval = 0
  var clickedX: CGFloat?, openSince: TimeInterval?
  var windowsBefore: Task<Set<CGWindowID>, Never>?
  let menuProbe = Discovery()
  @Published private(set) var entryObstructed = false
  enum ToolbarAction { case preview, toggleAll }
  var previewButtonFrame = CGRect.zero
  enum PendingReveal { case entry, shortcut, preview }
  private(set) var pendingReveal: PendingReveal? {
    didSet { if state == .expanded { schedulePointerCheck() } }
  }
  private var resumeAfterGrant = false
  var dismissStripOnExit = false
  var lastStripAnchor: CGPoint?
  var closeWhenFinished = false
  var foldedBeforeSleep = false
  // The lock screen hides our status windows but still posts display, Space
  // and sleep changes. Leave the bar alone until unlock, then re-fold once the
  // menu bar is back; a scan behind the lock screen fails and drops the fold.
  private(set) var screenLocked = false
  private var foldedBeforeLock = false
  private(set) var changedWhileLocked = false
  // Apps came or went. That alone is no reason to unfold the bar after unlock.
  private var appsChangedWhileLocked = false
  var unlockDelay = Duration.milliseconds(800)
  private(set) var unlockJob: Task<Void, Never>?
  private(set) var foldAfterScan = false
  // The markers stayed unreadable, for example while a dock reconnects. Keep the
  // request to fold until they move again or the user decides otherwise.
  private(set) var foldWhenSettled = false
  // Entering full screen or resizing the Dock also reports new screen parameters.
  // Unfolding to measure the bar is only needed if a display really changed.
  struct DisplayShape: Equatable {
    var id: CGDirectDisplayID
    var frame: CGRect
    var scale: CGFloat
    var notch: CGFloat
  }
  static func currentDisplays() -> [DisplayShape] {
    NSScreen.screens.map {
      let id = $0.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID ?? 0
      return DisplayShape(
        id: id, frame: $0.frame, scale: $0.backingScaleFactor, notch: $0.safeAreaInsets.top)
    }
  }
  var displayShapes = Coordinator.currentDisplays
  private var knownDisplays = Coordinator.currentDisplays()
  private var displaysChangedAt = ProcessInfo.processInfo.systemUptime
  // The menu bar may still move for a moment after a real change or a wake.
  var displaySettle: TimeInterval = 5
  var serial = 0
  let dragToken = UUID().uuidString + ":"
  var localMonitor: Any?, globalMonitor: Any?
  var dwell = Dwell()
  var scroll = ScrollGesture()
  var cachedAt: TimeInterval = 0
  var cachedBand = CGRect.zero
  var activePID: pid_t?
  var blocked = [CGRect]()
  var expandedBounds: Boundaries?
  private let writes = DispatchQueue(label: "com.conlin.BarFold.layout", qos: .utility)
  private var queuedLayout: Layout?
  private var displayedSymbol: String?
  var visibleUntil: Date?
  var menuBand: CGRect? {
    guard NSMenu.menuBarVisible() else { return nil }
    return (entry?.button?.window?.screen ?? NSScreen.screens.first)?.quartzBand
  }
  var menuBands: [CGRect] {
    NSMenu.menuBarVisible() ? NSScreen.screens.map(\.quartzBand) : []
  }
  private let positionNote =
    L("菜单栏入口不可见，已展开图标。") + Coordinator.entryAdvice(L("请在系统设置中检查 BarFold 的显示位置。"))
  // System Settings has a switch for each menu bar app from macOS 26. Before
  // that an entry is only missing because the menu bar has no room for it.
  static func entryAdvice(
    _ settings: String,
    major: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
  ) -> String {
    major >= 26 ? settings : L("请退出部分菜单栏应用或减小图标间隙，为 BarFold 留出空间。")
  }

  var shortcuts = ShortcutHub()
  // Otoha is waiting for a key combination. Ours must not swallow it.
  var recordingInOtoha = false
  @Published var selection = Set<String>()
  var selectionAnchor: String?
  @Published var spacing = IconSpacing.current
  @Published var symbolName = "macwindow"
  @Published var menuFeedback = "" {
    didSet { if !menuFeedback.isEmpty { entry?.button?.toolTip = menuFeedback } }
  }
  @Published var metrics = L("正在测量菜单栏…")
  var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  }
  var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let args = CommandLine.arguments
    if args.count == 3 && args[1] == "--check-feed" {
      updates.probe = true
      updates.start(URL(fileURLWithPath: args[2]))
      DispatchQueue.main.asyncAfter(deadline: .now() + 22) {
        print("CHECK TIMEOUT")
        exit(3)
      }
      return
    }
    defaults.register(defaults: [
      "trigger": BarTrigger.icon.rawValue, "delay": 15.0, "gap": 4.0, "symbol": "macwindow",
    ])
    if args.contains("--render-settings") {
      renderSettings()
      return
    }
    if defaults.object(forKey: "hover") != nil && !defaults.bool(forKey: "hover") {
      defaults.set(BarTrigger.icon.rawValue, forKey: "trigger")
      defaults.removeObject(forKey: "hover")
    }
    defaults.set(timeout, forKey: "delay")
    updates.prepare = { [weak self] in self?.expand() }
    if !OtohaBridge.hosted {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.updates.start() }
    }
    if FileManager.default.fileExists(atPath: storage.path)
      || FileManager.default.fileExists(atPath: storage.appendingPathExtension("bak").path)
    {
      do { layout = try Layout.load(storage) } catch { message = L("配置读取失败，请核对布局。") }
    }
    loadAutomation()
    entry = make("BarFold.Entry", "BarFold", "chevron.down", #selector(toggle))
    updateSymbol()
    if supported {
      b = make("BarFold.B", L("B · 收纳区右边界"), "minus", #selector(toggle))
      a = make("BarFold.A", L("A · 始终隐藏区右边界"), "line.3.horizontal.decrease", #selector(layoutMenu))
    } else {
      state = .paused
      message = L("此系统版本仅启用设置和更新。")
    }
    if defaults.bool(forKey: "paused") { state = .paused }
    updatePermissions()
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for statusWindow in [entry, a, b].compactMap({ $0?.button?.window }) {
      NotificationCenter.default.addObserver(self, selector: #selector(entryMoved),
        name: NSWindow.didMoveNotification, object: statusWindow)
    }
    let wc = NSWorkspace.shared.notificationCenter
    wc.addObserver(self, selector: #selector(appSwitched(_:)),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
    wc.addObserver(self, selector: #selector(spaceChanged),
      name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    for event in [
      NSWorkspace.didWakeNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
    ] {
      wc.addObserver(self, selector: #selector(screenChanged), name: event, object: nil)
    }
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
    ] {
      wc.addObserver(self, selector: #selector(suspend), name: event, object: nil)
    }
    let dc = DistributedNotificationCenter.default()
    dc.addObserver(self, selector: #selector(themeChanged),
      name: .init("AppleInterfaceThemeChangedNotification"), object: nil)
    dc.addObserver(
      self, selector: #selector(lockScreen), name: .init("com.apple.screenIsLocked"), object: nil)
    dc.addObserver(
      self, selector: #selector(unlockScreen), name: .init("com.apple.screenIsUnlocked"),
      object: nil)
    // NSWorkspace launch/terminate notifications omit accessory-only apps.
    // Observe the indexed changes so menu-only utilities also get a lifecycle.
    appObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.old, .new]) {
      [weak self] _, change in
      let removed = change.oldValue ?? []
      let added = change.newValue ?? []
      Task { @MainActor in
        for app in removed where app.isTerminated { self?.appListChanged(app, quitting: true) }
        for app in added { self?.appListChanged(app, quitting: false) }
      }
    }
    if supported {
      shortcuts.start { [weak self] id in self?.useShortcut(id) }
      syncShortcuts()
    }
    // After this method, so that the first scan is under way.
    if !launchCommands.isEmpty {
      DispatchQueue.main.async { [weak self] in self?.runLaunchCommands() }
    }
    timer = Timer.scheduledTimer(withTimeInterval: Interaction.pointerPoll, repeats: true) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    schedulePointerCheck()
    if OtohaBridge.hosted { startHosted() }
    let first = !defaults.bool(forKey: "welcomed")
    if first || defaults.bool(forKey: "pending") || !message.isEmpty {
      resumeAfterGrant = first && aggregationPending && !defaults.bool(forKey: "pending")
        && message.isEmpty && state != .paused
      if defaults.bool(forKey: "pending") {
        message = L("上次操作未完成，请核对排列后再收起。")
        defaults.set(false, forKey: "pending")
      }
      defaults.set(true, forKey: "welcomed")
      // Defer the initial window presentation by one runloop turn so AppKit
      // finishes launch setup before switching activation policy and laying out SwiftUI.
      if !OtohaBridge.hosted {
        DispatchQueue.main.async { [weak self] in
          self?.show(0)
        }
      } else if OtohaBridge.launch() == .background {
        // Otoha started this quietly. Introduce the app the next time it is opened.
        if first { defaults.set(false, forKey: "welcomed") }
      } else {
        DispatchQueue.main.async { [weak self] in self?.hostedSettings() }
      }
    } else {
      if supported && state != .paused { rescanSoon(close: true) }
      if OtohaBridge.hosted { DispatchQueue.main.async { [weak self] in self?.presentHosted() } }
    }
  }
  private func make(_ id: String, _ name: String, _ symbol: String, _ action: Selector)
    -> NSStatusItem
  {
    let item = NSStatusBar.system.statusItem(
      withLength: id.hasSuffix("Entry") ? NSStatusItem.squareLength : 16)
    item.autosaveName = NSStatusItem.AutosaveName(id)
    item.isVisible = true
    item.button?.image =
      NSImage(systemSymbolName: symbol, accessibilityDescription: name)
      ?? NSImage(systemSymbolName: "minus", accessibilityDescription: name)
    item.button?.toolTip = name
    item.button?.setAccessibilityIdentifier(id)
    item.button?.target = self
    item.button?.action = action
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    return item
  }
  var entrySymbol: String {
    if ordinary { return state == .normal || state == .expanded ? "chevron.right" : "chevron.left" }
    return aggregationPending && symbolName == "transparent" ? "macwindow" : symbolName
  }
  func updateSymbol() {
    let choice = defaults.string(forKey: "symbol") ?? "macwindow"
    if symbolName != choice { symbolName = choice }
    let symbol = entrySymbol
    entry?.button?.sendAction(on: entryActionMask)
    let help = aggregationPending && state != .paused ? L("聚合模式等待辅助功能授权，点击查看权限") : "BarFold · " + (automationStatus ?? managementStatus)
    if entry?.button?.toolTip != help {
      entry?.button?.toolTip = help
      entry?.button?.setAccessibilityHelp(help)
    }
    let dot = entryDot
    let shown = dot ? symbol + "•" : symbol
    guard let button = entry?.button, displayedSymbol != shown else { return }
    displayedSymbol = shown
    let image = StatusIcon.image(symbol)
    button.image = dot ? image.map(StatusIcon.dotted) : image
    button.setAccessibilityLabel(dot ? L("BarFold，有未读提醒") : "BarFold")
  }
  func redrawEntry() {
    displayedSymbol = nil
    updateSymbol()
  }
  var entryActionMask: NSEvent.EventTypeMask {
    // Use the same edge for opening and closing so one gesture cannot toggle twice.
    ordinary && defaults.bool(forKey: "normalLeftMenu")
      ? [.leftMouseUp, .rightMouseUp] : [.leftMouseDown, .rightMouseUp]
  }
  func selectSymbol(_ name: String) {
    do {
      if name == "custom", try !StatusIcon.choose() { return }
      if name == "custom" {
        displayedSymbol = nil
        if symbolName == name { objectWillChange.send() }
      }
      defaults.set(name, forKey: "symbol")
      updateSymbol()
    } catch StatusIcon.ImportError.invisible {
      message = L("这张图片完全透明。请选择有图案的图片，或直接选择“透明图标”。")
    } catch { message = L("无法读取这张图片，请选择其他图片。") }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if OtohaBridge.hosted {
      openMenu(fromOtoha: true)
      return false
    }
    if let window, window.isVisible || window.isMiniaturized {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    } else {
      show(0)
    }
    return true
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard moving else { return .terminateNow }
    actionJob?.cancel()
    Task {
      try? await Task.sleep(for: .milliseconds(250))
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationWillTerminate(_ notification: Notification) {
    appObservation?.invalidate()
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    DistributedNotificationCenter.default().removeObserver(self)
    timer?.invalidate()
    positionTimer?.invalidate()
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    // expand() looks at all of these again. Removing a monitor twice crashes, and
    // without the timer nothing is installed or scheduled any more.
    localMonitor = nil
    globalMonitor = nil
    monitorMask = []
    timer = nil
    shortcuts.stop()
    stopPower()
    conditionTimer?.invalidate()
    badgeJob?.cancel()
    if entry != nil { expand() }
    panel?.contentView = nil
    searchPanel?.contentView = nil
    window?.contentView = nil
    writes.sync {}
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if entry != nil && window?.isVisible == true { updatePermissions() }
  }
  func updatePermissions(checkLogin: Bool = true) {
    applyPermissions(trusted: AXIsProcessTrusted(), captureAllowed: CGPreflightScreenCaptureAccess())
    if checkLogin {
      let enabled = SMAppService.mainApp.status == .enabled
      if enabled != login { login = enabled }
    }
  }
  func applyPermissions(trusted: Bool, captureAllowed: Bool) {
    let wasAX = ax
    let wasCapture = capture
    if trusted != ax { ax = trusted }
    if captureAllowed != capture { capture = captureAllowed }
    if wasAX != ax {
      dwell.reset()
      cachedAt = 0
      schedulePointerCheck()
      updateSymbol()
      if supported && timer != nil { syncShortcuts() }
    }
    if wasCapture != capture { layoutReady = false }
    if wasCapture && !capture {
      images = [:]
      snapshotJob?.cancel()
    }
    if wasAX && !ax {
      let managed = restoringPin || foldAfterScan || foldWhenSettled || foldedBeforeSleep
        || (state != .expanded && state != .paused)
      stopMembership(clear: true)
      clear()
      // Preserve an explicit "展开全部" as well as an ongoing layout edit.
      resumeAfterGrant = !ordinary && managed
      if ordinary && managed && !layoutSession { rescanSoon(close: true) }
      return
    }
    guard timer != nil, supported, !moving, state != .paused, ax else { return }
    if !wasAX && !ordinary && resumeAfterGrant && !layoutSession {
      resumeAfterGrant = false
      rescanSoon(close: true)
    } else if (!wasAX || (capture && !wasCapture)) && state == .expanded
      && layoutSession && !foldAfterScan && window?.isVisible == true
    {
      rescanSoon()
    } else if capture && !wasCapture && state == .floating {
      refreshStripImages(strip.items)
    }
  }
  func setLogin(_ value: Bool) {
    do {
      if value {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      updatePermissions()
      if SMAppService.mainApp.status == .requiresApproval {
        SMAppService.openSystemSettingsLoginItems()
      }
    } catch { message = error.localizedDescription }
  }
  func request(_ screen: Bool) {
    if screen && !capture { _ = CGRequestScreenCaptureAccess() }
    if !screen && !ax {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    let suffix = screen ? "ScreenCapture" : "Accessibility"
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + suffix)
    {
      NSWorkspace.shared.open(url)
    }
  }
  func actualBounds() -> Boundaries? {
    guard supported, let primary = NSScreen.screens.first else { return nil }
    func frame(_ item: NSStatusItem?) -> CGRect? {
      guard let button = item?.button, let window = button.window else { return nil }
      let f = window.convertToScreen(button.convert(button.bounds, to: nil))
      guard f.width > 0, f.width < 100, f.height > 0 else { return nil }
      return CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
    }
    guard let left = frame(a), let right = frame(b), let trigger = frame(entry) else { return nil }
    let result = Boundaries(a: left, b: right, entry: trigger)
    return result.valid ? result : nil
  }
  func bounds() -> Boundaries? {
    if let result = actualBounds() { return result }
    guard supported, let screen = entry?.button?.window?.screen ?? NSScreen.screens.first else { return nil }
    let offsets = [a, b, entry].compactMap { item -> CGFloat? in
      guard let name = item?.autosaveName else { return nil }
      return CGFloat(defaults.double(forKey: "NSStatusItem Preferred Position " + name))
    }
    return Interaction.fallbackBounds(
      width: screen.frame.width,
      height: max(NSStatusBar.system.thickness, screen.safeAreaInsets.top), offsets: offsets, origin: screen.quartzBand.origin)
  }
  func normalizeRoles() {
    guard state == .expanded, let a, let b, let entry else { return }
    let ordered = [a, b, entry].sorted {
      ($0.button?.window?.frame.midX ?? 0) < ($1.button?.window?.frame.midX ?? 0)
    }
    let xs = ordered.compactMap { $0.button?.window?.frame.midX }
    guard xs.count == 3, xs[1] - xs[0] > 8, xs[2] - xs[1] > 8, ordered[0] !== a || ordered[1] !== b
    else { return }
    self.a = ordered[0]
    self.b = ordered[1]
    self.entry = ordered[2]
    displayedSymbol = nil
    for (index, name) in [L("A · 始终隐藏区右边界"), L("B · 收纳区右边界"), "BarFold"].enumerated() {
      let status = ordered[index]
      status.button?.setAccessibilityIdentifier(["BarFold.A", "BarFold.B", "BarFold.Entry"][index])
      status.length = index == 2 ? NSStatusItem.squareLength : 16
      status.button?.toolTip = name
      status.button?.action = index == 0 ? #selector(layoutMenu) : #selector(toggle)
      if index != 2 {
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        status.button?.image = NSImage(
          systemSymbolName: index == 0 ? "line.3.horizontal.decrease" : "minus",
          accessibilityDescription: name)
      }
    }
    updateSymbol()
  }
  func save() {
    let snapshot = layout.persisted
    guard snapshot != queuedLayout else { return }
    queuedLayout = snapshot
    writes.async { [weak self, storage] in
      do { try snapshot.save(storage) } catch {
        DispatchQueue.main.async {
          guard let self, self.queuedLayout == snapshot else { return }
          self.queuedLayout = nil
          self.message = L("无法保存布局 · ") + error.localizedDescription
        }
      }
    }
  }
  func cancelJobs(fadeStrip: Bool = false) {
    serial += 1
    foldAfterScan = false
    foldWhenSettled = false
    if !menuFeedback.isEmpty { menuFeedback = "" }
    verifyJob?.cancel()
    hoverJob?.cancel()
    hoverJob = nil
    popupJob?.cancel()
    popupJob = nil
    scanJob?.cancel()
    actionJob?.cancel()
    snapshotJob?.cancel()
    rescanJob?.cancel()
    if busy { busy = false }
    if moving { moving = false }
    restoringPin = false
    closeWhenFinished = false
    moveRequest = nil
    pendingReveal = nil
    stripHover = false
    panel?.dismissStrip(animated: fadeStrip)
    outsideSince = nil
    visibleUntil = nil
    monitorPopup = false
    clickedX = nil
    openSince = nil
    windowsBefore = nil
    lastPopupCheck = 0
    cachedAt = 0
    if state == .interacting { entry?.button?.toolTip = "BarFold" }
  }
  func widen(_ item: NSStatusItem) {
    let width = NSScreen.screens.map { $0.frame.width }.max() ?? 3000
    if item.length != width + 64 { item.length = width + 64 }
    if item.button?.imagePosition != .noImage { item.button?.imagePosition = .noImage }
  }
  func narrow(_ item: NSStatusItem) {
    if item.length != 16 { item.length = 16 }
    if item.button?.imagePosition != .imageOnly { item.button?.imagePosition = .imageOnly }
  }
  func narrow() {
    if let a { narrow(a) }
    if let b { narrow(b) }
  }
  func expand() {
    resumeAfterGrant = false
    cancelJobs()
    stopMembership()
    narrow()
    if state != .paused && state != .expanded { state = .expanded }
    updateSymbol()
  }
  func pause() {
    guard supported, !moving else { return }
    missedEntry = false
    closeSearch()
    expand()
    stopMembership(clear: true)
    state = state == .paused && supported ? .expanded : .paused
    defaults.set(state == .paused, forKey: "paused")
    updateSymbol()
    syncShortcuts()
    if state == .expanded {
      layoutSession = window?.isVisible == true && page == 1
      rescanSoon(close: !layoutSession)
    }
  }
  func editLayout() {
    guard !moving else { return }
    let entering = page != 1 || window?.isVisible != true
    expand()
    show(1)
    layoutSession = state == .expanded
    if layoutSession {
      // A complete cached table can stay interactive while we verify the positions.
      rescanSoon(background: entering && !items.isEmpty && layoutReady, fresh: true)
    }
  }
  func leaveLayout() {
    guard layoutSession else { return }
    layoutSession = false
    for index in layout.rules.indices where layout.rules[index].isNew {
      layout.rules[index].isNew = false
    }
    if moving { closeWhenFinished = true } else if state == .expanded { collapse() }
  }
  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === window {
      if pendingReveal == .preview { pendingReveal = nil }
      leaveLayout()
      window?.contentView = nil
      schedulePositionCheck()
      NSApp.setActivationPolicy(.accessory)
    }
  }
  func navigate(_ tab: Int) {
    if tab != 1 { leaveLayout() }
    if page != tab {
      if pendingReveal == .preview { pendingReveal = nil }
      page = tab
    }
    if tab == 2 { updatePermissions(checkLogin: false) }
    schedulePositionCheck()
  }
  func refresh(
    thenClose: Bool = false, retries: Int = 2, background: Bool = false, fresh: Bool = false
  ) {
    guard !screenLocked else { return }
    guard ax, supported, state == .expanded, !moving else {
      if thenClose { finishCollapse() }
      return
    }
    // Saved offsets can help display an entry, but cannot establish ownership
    // of a group while AppKit is still arranging the status windows.
    guard let markers = actualBounds() else {
      retryLayoutScan(close: thenClose, retries: retries, background: background, fresh: fresh)
      return
    }
    serial += 1
    let generation = serial
    scanJob?.cancel()
    snapshotJob?.cancel()
    if !background { busy = true }
    let processes = ProcessInfoItem.running()
    scanJob = Task {
      var found = await discovery.scan(processes, y: markers.entry.midY, fresh: fresh)
      guard !screenLocked, !Task.isCancelled, serial == generation else { return }
      let scale = entry.button?.window?.backingScaleFactor ?? 2
      let isCapturing = capture
      // Stage row metadata and images together. Refresh the strip on collapse
      // without discarding cached pinned icons needed by the layout page.
      let cacheIDs = Layout.reusableIcons(previous: items, current: found)
      let capturing = isCapturing && !(thenClose && pendingReveal != nil)
      let stale = capturing ? staleImages.intersection(cacheIDs) : []
      var nextImages = images.filter { cacheIDs.contains($0.key) && !stale.contains($0.key) }
      var complete = !isCapturing
      if capturing {
        let targets = thenClose
          ? found.filter { nextImages[$0.id] == nil || markers.zone($0.frame.midX) == .folded }
          : found
        // An entry press can cancel just the expensive capture batch. Keep
        // the verified membership scan and fill in the strip images later.
        let job = Task { [discovery, menuBand] in
          let fresh = await Snapshots.collect(
            targets, scale: scale, visibleBand: menuBand, discovery: discovery,
            cachedIDs: Set(nextImages.keys))
          guard !Task.isCancelled else { return }
          let scales = snapshotScales(targets, fallback: scale)
          for (id, image) in fresh {
            let scale = scales[id] ?? scale
            nextImages[id] = NSImage(
              cgImage: image,
              size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
          }
        }
        snapshotJob = job
        await job.value
        guard !screenLocked, !Task.isCancelled, serial == generation else { return }
        complete = !job.isCancelled
        if complete {
          outdatedTint = false
        } else {
          for id in stale where nextImages[id] == nil { nextImages[id] = images[id] }
        }
      }
      if busy { busy = false }
      let now = actualBounds()
      let settled = now.map(markers.matches) == true
      // A pinned icon that keeps changing width moves the markers all the time.
      // After the last retry fold with the saved groups, and don't relearn them.
      guard settled || (thenClose && retries == 0 && now != nil && !layout.rules.isEmpty) else {
        retryLayoutScan(close: thenClose, retries: retries, background: background, fresh: fresh)
        return
      }
      guard !entryObstructed else {
        foldAfterScan = false
        return
      }
      // A termination notification may already have removed rows while the
      // scan was waiting on AX or ScreenCaptureKit. Never reinsert that owner.
      let live = Set(ProcessInfoItem.targets(found).map(\.pid))
      found.removeAll { !live.contains($0.pid) }
      let ids = Set(found.map(\.id))
      nextImages = nextImages.filter { ids.contains($0.key) }
      guard AXIsProcessTrusted() else {
        updatePermissions(checkLogin: false)
        return
      }
      if capture && !CGPreflightScreenCaptureAccess() { updatePermissions(checkLogin: false) }
      if !capture { nextImages.removeAll() }
      // An interrupted batch still has actionable rows and reusable icons.
      layoutReady = settled && complete && isCapturing == capture
      expandedBounds = settled ? markers : now
      var next = layout
      if settled {
        next.register(
          found, bounds: markers, previous: items + lastSeen, keepFolded: !ordinary)
        lastSeen = []
        pinsRemembered = true
        lookedAt = ProcessInfo.processInfo.systemUptime
        foldedItems = []
        foldedStale = false
      }
      if items != found { items = found }
      if layout != next { layout = next }
      if images != nextImages { images = nextImages }
      save()
      let summary = L("已识别 \(found.count) 个图标 · \(images.count) 个快照")
      if metrics != summary { metrics = summary }
      if settled { announceNewIcons(ids) }
      watchLoginItems(processes, found: found)
      if thenClose {
        finishCollapse()
        if !ordinary && state == .closed { prepareStrip(layout.strip(found)) }
      } else if moveRequest != nil {
        startMoves()
      }
    }
  }
  // Login items start together. Apps that were already running at the first scan
  // but had no icon yet get the same bounded checks as a new launch.
  private func watchLoginItems(_ processes: [ProcessInfoItem], found: [Item]) {
    guard !checkedLoginItems, !ordinary else { return }
    checkedLoginItems = true
    let owners = Set(found.map(\.pid))
    for process in processes
    where !owners.contains(process.pid) && pendingApps[process.pid] == nil && process.startedRecently {
      pendingApps[process.pid] = PendingApp(
        process: process, pins: layout.pinIDs(for: process.bundle), restores: false)
    }
  }
  // Say once where a new icon went. Otherwise it looks like the app has none.
  func announceNewIcons(_ ids: Set<String>) {
    guard !screenLocked, !quiet, !layoutSession else { return }
    let fresh = layout.rules.filter {
      $0.isNew && ids.contains($0.id) && !announced.contains($0.id)
    }
    guard let first = fresh.first else { return }
    announced.formUnion(fresh.map(\.id))
    let subject =
      fresh.count == 1 ? L("“\(first.name)”的新图标") : L("“\(first.name)”等 \(fresh.count) 个新图标")
    presentHint(self)(subject + L("在始终隐藏区，可在“菜单栏布局”中调整。"))
  }
  private func retryLayoutScan(close: Bool, retries: Int, background: Bool, fresh: Bool) {
    guard retries > 0 else {
      trace.notice("scan unstable, close=\(close)")
      pendingReveal = nil
      foldAfterScan = false
      // Without saved groups a moving marker would trigger one full scan after another.
      foldWhenSettled = close && !layout.rules.isEmpty
      finishMoves()
      message = L("分隔标记位置不稳定，已保留分组。请检查菜单栏布局后重新识别。")
      return
    }
    rescanSoon(
      close: close, forceScan: true, retries: retries - 1, background: background, fresh: fresh)
  }
  func collapse(force: Bool = false) {
    guard supported, state != .paused, state != .closed, !moving else { return }
    guard !entryObstructed else { return }
    if aggregationPending {
      resumeAfterGrant = true
      return
    }
    if state == .floating {
      if persistent && !force { return }
      dwell.suppress()
      cancelJobs(fadeStrip: !force)
      state = .closed
      return
    }
    // A normal reveal and a menu action don't change membership. AppKit may
    // still report transitional frames when a second click arrives.
    if (state == .normal || state == .interacting) && expandedBounds != nil {
      closeMarkers()
      return
    }
    expand()
    if ordinary, actualBounds() != nil {
      normalizeRoles()
      finishCollapse()
      return
    }
    rescanSoon(close: true)
  }
  private func finishCollapse() {
    foldAfterScan = false
    let revealRequest = pendingReveal
    pendingReveal = nil
    guard !aggregationPending, state == .expanded, let markers = bounds() else { return }
    guard !entryObstructed else { return }
    expandedBounds = markers
    if !message.isEmpty { message = "" }
    closeMarkers()
    if revealRequest == .entry { reveal() }
    if revealRequest == .shortcut { useShortcut("global") }
    if revealRequest == .preview && window?.isVisible == true { testEntry() }
  }
  // A user can click while a startup, mode or wake scan is still in flight.
  // Coalesce the gesture with that scan rather than starting the scan over.
  func queueRevealDuringScan(shortcut: Bool = false) -> Bool {
    guard state == .expanded, foldAfterScan, !aggregationPending else { return false }
    pendingReveal = pendingReveal == nil ? (shortcut ? .shortcut : .entry) : nil
    if pendingReveal != nil { snapshotJob?.cancel() }
    return true
  }
  func cancelQueuedEntry() {
    if pendingReveal != .preview { pendingReveal = nil }
  }
  func closeMarkers() {
    dwell.suppress()
    cancelJobs()
    widen(b)
    narrow(a)
    state = .closed
    updateSymbol()
    verifyEntry()
  }
  func verifyEntry() {
    missedEntry = false
    let ticket = serial
    verifyJob?.cancel()
    verifyJob = Task {
      for attempt in 0...2 {
        try? await Task.sleep(for: .milliseconds(attempt == 0 ? 240 : 300))
        guard !Task.isCancelled, serial == ticket, let f = entry.button?.window?.frame else {
          return
        }
        let visible = Interaction.entryVisible(f, on: NSScreen.screens.map(\.frame))
        if !items.isEmpty {
          let summary = L("已识别 \(items.count) 个图标 · \(images.count) 个快照")
          if metrics != summary { metrics = summary }
        }
        if visible != false || !NSMenu.menuBarVisible() {
          if persistent && state == .closed { reveal(hover: true) }
          return
        }
        // Shorten the marker that is wide now. It is B behind the strip as well.
        if attempt == 1, let expected = expandedBounds, state == .closed || !ordinary,
          let target = [b, a].compactMap({ $0 }).first(where: { $0.length > 16 })
        {
          let edge = target === b ? expected.b : expected.a
          target.length = max(64, edge.maxX - (entry.button?.window?.screen?.frame.minX ?? 0) + 4)
        }
      }
      guard serial == ticket, !screenLocked else { return }
      if heldOpen { abandonHold() } else { setEntryObstructed(true) }
    }
  }
  @objc private func clear() {
    missedEntry = false
    closeSearch()
    dropMoves()
    expand()
    expandedBounds = nil
    layoutReady = false
    images = [:]
    let ids = Set(items.map(\.id))
    lastSeen = items + lastSeen.filter { !ids.contains($0.id) }
    items = []
    strip.items = []
    foldedItems = []
    foldedStale = true
    foldedAt = nil
  }
  @objc func suspend(_ note: Notification? = nil) {
    foldedBeforeSleep = foldedBeforeSleep || resumeAfterGrant || foldAfterScan || foldWhenSettled
      || restoringPin || foldsAfterMoves || (state != .expanded && state != .paused)
    trace.notice("suspend \(note?.name.rawValue ?? "-", privacy: .public) locked=\(self.screenLocked) fold=\(self.foldedBeforeSleep)")
    if screenLocked {
      changedWhileLocked = true
      return
    }
    clear()
  }
  @objc func lockScreen() {
    // Relocking before the delayed re-fold keeps that work for the next unlock.
    let pending = unlockJob != nil
    unlockJob?.cancel()
    unlockJob = nil
    if !screenLocked {
      foldedBeforeLock = foldedBeforeSleep || resumeAfterGrant || foldAfterScan || foldWhenSettled
        || foldsAfterMoves || (state != .expanded && state != .paused)
      changedWhileLocked = pending
      appsChangedWhileLocked = false
    }
    screenLocked = true
    closeSearch()
    scheduleConditionPoll()
    if moving {
      actionJob?.cancel()
      changedWhileLocked = true
      foldedBeforeLock = foldedBeforeLock || restoringPin
    }
    stripHover = false
    snapshotJob?.cancel()
    snapshotJob = nil
    verifyJob?.cancel()
    stopMembership()
    positionJob?.cancel()
    if state == .interacting { changedWhileLocked = true }
    if state == .expanded && (busy || foldAfterScan) {
      changedWhileLocked = true
      scanJob?.cancel()
      rescanJob?.cancel()
      busy = false
    }
    schedulePointerCheck()
    missedEntry = false
    dwell.reset()
    hoverJob?.cancel()
    hoverJob = nil
    trace.notice("lock state=\(String(describing: self.state), privacy: .public) fold=\(self.foldedBeforeLock)")
  }
  @objc func unlockScreen() {
    guard screenLocked else { return }
    screenLocked = false
    let fold = foldedBeforeLock || foldedBeforeSleep
    let refresh = changedWhileLocked || (fold && state == .expanded)
    let changedApps = appsChangedWhileLocked
    trace.notice("unlock state=\(String(describing: self.state), privacy: .public) fold=\(fold) changed=\(self.changedWhileLocked)")
    foldedBeforeLock = false
    changedWhileLocked = false
    appsChangedWhileLocked = false
    schedulePointerCheck()
    evaluateAutomation()
    startBadges()
    if !refresh {
      if state == .floating { refreshStripImages(strip.items) }
      if !pendingApps.isEmpty { refreshMembership() }
      schedulePinRestore()
    }
    guard refresh || changedApps, supported, state != .paused else { return }
    // The menu bar slides back in after unlock. Measure it once it settles.
    unlockJob = Task {
      try? await Task.sleep(for: unlockDelay)
      guard !Task.isCancelled, !screenLocked else { return }
      unlockJob = nil
      guard refresh else {
        // An app with a pin started behind a section that is kept open.
        if pendingApps.values.contains(where: { !$0.pins.isEmpty }) { suspendHold() }
        entryMoved()
        return
      }
      foldedBeforeSleep = foldedBeforeSleep || fold
      screenChanged()
    }
  }
  @objc func spaceChanged() {
    cachedAt = 0
    guard !screenLocked, supported, state == .closed || state == .normal || state == .floating,
      NSMenu.menuBarVisible(), entry != nil else { return }
    verifyEntry()
  }
  var coveredNotice: String? {
    guard state == .expanded, let notch = NSScreen.screens.first?.notchRect,
      let bounds = expandedBounds else { return nil }
    let covered = Interaction.covered(items, by: notch, bounds: bounds, folded: ordinary)
    guard let first = covered.first else { return nil }
    let subject = covered.count == 1
      ? "“\(layout.title(first))”" : L("“\(layout.title(first))”等 \(covered.count) 个图标")
    return subject + L("被刘海遮挡，请收起几个常驻图标或减小间隙。")
  }
  @objc func appSwitched(_ note: Notification) {
    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    guard defaults.bool(forKey: "foldOnSwitch"), app != .current, !menuOpen, !moving,
      (state == .floating && !persistent) || (state == .normal && !heldOpen && !monitorPopup)
    else { return }
    collapse()
  }
  @objc func themeChanged() {
    snapshotJob?.cancel()
    // Folded icons may not be capturable right now. Keep the old snapshots until
    // new ones replace them, instead of showing app icons until the next scan.
    staleImages.formUnion(images.keys)
    outdatedTint = outdatedTint || !images.isEmpty
    guard !screenLocked else {
      changedWhileLocked = changedWhileLocked || outdatedTint
      return
    }
    if state == .floating { refreshStripImages(strip.items) }
    if layoutSession && !busy && !moving { rescanSoon(background: true) }
    renewSnapshots()
  }
  @objc private func entryMoved() {
    guard !screenLocked, timer != nil else { return }
    positionJob?.cancel()
    positionJob = Task {
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      checkEntryPosition()
      if missedEntry && !screenLocked { verifyEntry() }
      if foldWhenSettled && !screenLocked { rescanSoon(close: true) }
    }
  }
  func schedulePositionCheck() {
    let watch = supported && !screenLocked && timer != nil &&
      (aggregationPending || entryObstructed || (page == 2 && window?.contentView != nil))
    if !watch {
      positionTimer?.invalidate()
      positionTimer = nil
    } else if positionTimer == nil {
      positionTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.checkEntryPosition() }
      }
      positionTimer?.tolerance = 0.6
    }
  }
  @objc func screenChanged(_ note: Notification? = nil) {
    trace.notice("screen \(note?.name.rawValue ?? "-", privacy: .public) locked=\(self.screenLocked) state=\(String(describing: self.state), privacy: .public)")
    let shapes = displayShapes()
    let now = ProcessInfo.processInfo.systemUptime
    let reported = note?.name == NSApplication.didChangeScreenParametersNotification
    if !reported || shapes != knownDisplays { displaysChangedAt = now }
    knownDisplays = shapes
    if screenLocked {
      changedWhileLocked = true
      return
    }
    evaluateAutomation()
    guard supported, state != .paused else {
      foldedBeforeSleep = false
      return
    }
    let unfinished = foldedBeforeSleep || resumeAfterGrant || foldAfterScan || foldWhenSettled
      || restoringPin || busy
    if reported && !unfinished && now - displaysChangedAt > displaySettle {
      spaceChanged()
      return
    }
    // Wake and display notifications often arrive as a burst.
    // The first callback expands the markers temporarily to measure them.
    let closed =
      foldedBeforeSleep || resumeAfterGrant || foldAfterScan || foldWhenSettled || restoringPin
      || foldsAfterMoves
      || state == .closed || state == .floating || state == .normal || state == .interacting
    foldedBeforeSleep = false
    clear()
    // A scan right after a wake can catch icons in transit. Only a later scan may
    // read a new position as a manual move.
    if !ordinary || !closed { lastSeen = [] }
    rescanSoon(close: closed)
  }
  func performToolbarAction(_ action: ToolbarAction) {
    guard supported, !busy, !moving, state != .paused, !aggregationPending else { return }
    guard !entryObstructed else { return }
    switch action {
    case .preview:
      if state == .expanded && !ordinary && !layoutReady {
        pendingReveal = .preview
        rescanSoon(close: true)
      } else {
        testEntry()
      }
    case .toggleAll:
      if state == .expanded { collapse() } else { expand() }
    }
  }
  // Only our own status window is relevant. A hidden menu bar is not a lost entry.
  private func checkEntryPosition() {
    guard !screenLocked else { return }
    // System Settings may grant or revoke access while our window is closed.
    // Reuse the low-frequency timer. Never poll login items on this path.
    if !moving && (!ordinary || ax || layoutSession || page == 2 && window?.isVisible == true) {
      let trusted = AXIsProcessTrusted()
      let captureAllowed =
        (page == 2 && window?.isVisible == true) ? CGPreflightScreenCaptureAccess() : capture
      if trusted != ax || captureAllowed != capture {
        applyPermissions(trusted: trusted, captureAllowed: CGPreflightScreenCaptureAccess())
      }
    }
    guard supported, state != .paused, !moving, !busy, state != .interacting, !screenLocked,
      NSMenu.menuBarVisible(), let frame = entry?.button?.window?.frame
    else {
      missedEntry = false
      return
    }
    observeEntryVisibility(Interaction.entryVisible(frame, on: NSScreen.screens.map(\.frame)))
  }
  func observeEntryVisibility(_ visible: Bool?) {
    let missedTwice = missedEntry && visible == false
    missedEntry = visible == false
    if visible == true || missedTwice { setEntryObstructed(missedTwice) }
  }
  private func setEntryObstructed(_ obstructed: Bool) {
    guard obstructed != entryObstructed else { return }
    trace.notice("obstructed \(obstructed)")
    entryObstructed = obstructed
    schedulePositionCheck()
    syncShortcuts()
    if entryObstructed {
      expand()
      message = positionNote
      if window?.isVisible != true { showHint(positionNote) }
    } else {
      // Leave the bar expanded to avoid repeated fold/unfold cycles on a crowded display.
      if message == positionNote { message = "" }
      rescanSoon(close: false)
    }
    updateSymbol()
  }
  func appListChanged(_ app: NSRunningApplication, quitting: Bool) {
    guard app != .current else { return }
    entryMoved()
    if automation.rules.contains(where: { rule in
      if case .app(let bundle, _) = rule.condition { return bundle == app.bundleIdentifier }
      return false
    }) { evaluateAutomation() }
    if quitting {
      AppIcons.clear(app.processIdentifier)
      pendingApps.removeValue(forKey: app.processIdentifier)
      pendingPins = pendingPins.filter { $0.value.pid != app.processIdentifier }
      foldedItems.removeAll { $0.pid == app.processIdentifier }
      if items.contains(where: { $0.pid == app.processIdentifier }) {
        items.removeAll { $0.pid == app.processIdentifier }
        let ids = Set(items.map(\.id))
        images = images.filter { ids.contains($0.key) }
        refreshVisibleStrip()
      } else if !shortcuts.conflict.isEmpty && !screenLocked {
        syncShortcuts()
      }
    } else if state != .paused, ax, let process = ProcessInfoItem.process(app) {
      foldedStale = true
      // A transient first observation must not authorize a future drag.
      let pins = layout.pinIDs(for: process.bundle)
      if !ordinary || !pins.isEmpty || layout.isUnknown(process.bundle) {
        pendingApps[process.pid] = PendingApp(process: process, pins: pins)
      }
    }
    // Some process starts or quits with every lock. The new apps noted above are
    // looked for after unlock, and only an unfolded bar is read again as a whole.
    guard !screenLocked else {
      if state == .expanded { changedWhileLocked = true } else { appsChangedWhileLocked = true }
      return
    }
    if !quitting, pendingApps[app.processIdentifier]?.pins.isEmpty == false { suspendHold() }
    if state == .expanded && !moving && !busy && !foldAfterScan
      && page == 1 && window?.isVisible == true
    {
      rescanSoon(background: layoutReady && !items.isEmpty)
    } else if !quitting, pendingApps[app.processIdentifier] != nil,
      state == .closed || state == .floating || heldOpen {
      refreshMembership()
    }
  }
  func rescanSoon(
    close: Bool = false, forceScan: Bool = false, retries: Int = 2, background: Bool = false,
    fresh: Bool = false
  ) {
    guard supported, state == .expanded, !moving, !entryObstructed else { return }
    if aggregationPending {
      if close { resumeAfterGrant = true }
      return
    }
    resumeAfterGrant = false
    foldAfterScan = close
    foldWhenSettled = false
    rescanJob?.cancel()
    if !close && ax && !background { busy = true }
    rescanJob = Task {
      // AppKit can report saved positions while the actual marker windows
      // are still sliding in. Only a full scan needs stable geometry.
      let scan = !close || !ordinary || forceScan
      try? await Task.sleep(for: .milliseconds(scan ? 175 : 100))
      guard !screenLocked, !Task.isCancelled, state == .expanded else { return }
      if scan { updatePermissions(checkLogin: false) }
      guard !screenLocked, !Task.isCancelled, state == .expanded else { return }
      normalizeRoles()
      var previous = actualBounds()
      for _ in 0..<6 {
        if !scan && previous != nil { break }
        try? await Task.sleep(for: .milliseconds(45))
        guard !screenLocked, !Task.isCancelled, state == .expanded else { return }
        if previous == nil { normalizeRoles() }
        let current = actualBounds()
        if let current, previous?.matches(current) == true { break }
        previous = current
      }
      normalizeRoles()
      if busy { busy = false }
      if entryObstructed {
        foldAfterScan = false
        moveRequest = nil
        message = positionNote
        return
      }
      guard bounds() != nil else {
        trace.notice("scan found no markers, close=\(close)")
        foldAfterScan = false
        foldWhenSettled = close || foldsAfterMoves
        pendingReveal = nil
        dropMoves()
        message =
          L("未检测到分隔标记，") + Self.entryAdvice(L("请在系统设置 → 菜单栏中允许显示 BarFold。"))
        return
      }
      if !message.isEmpty { message = "" }
      if close && ordinary && !forceScan {
        finishCollapse()
        return
      }
      refresh(thenClose: close, retries: retries, background: background, fresh: fresh)
    }
  }
  func show(_ tab: Int) {
    // Only the settings window owns a Dock presence. A floating strip is an accessory.
    // Opened from Otoha, a Dock icon and another menu bar would only flash past.
    let becameRegular = !OtohaBridge.hosted && NSApp.activationPolicy() != .regular
    if becameRegular { NSApp.setActivationPolicy(.regular) }
    navigate(tab)
    if window == nil {
      let w = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
        styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
        defer: false)
      w.title = "BarFold"
      w.delegate = self
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.isMovableByWindowBackground = true
      w.isReleasedWhenClosed = false
      w.center()
      window = w
    }
    if !(window?.contentView is NSHostingView<Preferences>) {
      let host = NSHostingView(rootView: Preferences(model: self))
      host.frame = NSRect(x: 0, y: 0, width: 860, height: 660)
      host.autoresizingMask = [.width, .height]
      if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
      host.sizingOptions = []
      window?.contentView = host
      window?.setContentSize(NSSize(width: 860, height: 660))
      host.layoutSubtreeIfNeeded()
    }
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil)
    schedulePositionCheck()
    if #available(macOS 14, *), !OtohaBridge.hosted {
      NSApp.activate()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
    if becameRegular {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window, window.isVisible else { return }
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) {
          NSApp.activate()
        } else {
          NSApp.activate(ignoringOtherApps: true)
        }
      }
    }
  }
  @objc func toggle(_ sender: NSStatusBarButton) {
    // A click means the session is unlocked even if the unlock post was missed.
    if screenLocked { unlockScreen() }
    if NSApp.currentEvent?.modifierFlags.contains(.command) == true { return }
    if NSApp.currentEvent?.type == .rightMouseUp
      || NSApp.currentEvent?.modifierFlags.contains(.control) == true
    {
      openMenu()
      return
    }
    if !supported {
      show(0)
      return
    }
    if entryObstructed {
      checkEntryPosition()
      if entryObstructed { show(0) }
      return
    }
    // An accessibility press may have no current mouse event at all.
    let onEntry = sender === entry.button
    if state == .paused { show(0); return }
    if aggregationPending {
      updatePermissions(checkLogin: false)
      if aggregationPending { show(2); return }
    }
    if onEntry && NSApp.currentEvent?.modifierFlags.contains(.option) == true {
      if state == .expanded { collapse() } else { expand() }
      return
    }
    if ordinary && defaults.bool(forKey: "normalLeftMenu") && onEntry {
      openMenu()
      return
    }
    if state == .closed
      && !Interaction.permitsClick(normal: ordinary, trigger: trigger, onEntry: onEntry)
    {
      return
    }
    dwell.suppress()
    if onEntry && queueRevealDuringScan() { return }
    dismissHold()
    switch state {
    case .closed: reveal()
    case .paused: show(0)
    case .floating where persistent: openMenu()
    default: collapse()
    }
  }
  func openMenu(fromStrip: Bool = false, fromOtoha: Bool = false) {
    guard !menuOpen else { return }
    menuOpen = true
    defer {
      menuOpen = false
      outsideSince = nil
    }
    let menu = NSMenu()
    let tools = NSMenu()
    func add(_ text: String, _ action: Selector, _ key: String = "", to target: NSMenu? = nil) {
      // The titles below are also the keys of their translations.
      var title = localized(text)
      if action == #selector(updateMenu), let version = updates.available {
        title = L("有新版本 \(version)…")
      }
      let row = (target ?? menu).addItem(withTitle: title, action: action, keyEquivalent: key)
      row.target = self
    }
    if !fromOtoha { entry.button?.highlight(true) }
    defer { if !fromOtoha { entry.button?.highlight(false) } }
    if fromOtoha && supported { add("展开或收起图标", #selector(revealMenu)) }
    add("偏好设置", #selector(settings), ",")
    if supported {
      let more = menu.addItem(withTitle: "菜单栏管理", action: nil, keyEquivalent: "")
      more.submenu = tools
      more.title = L("菜单栏管理")
      add("菜单栏布局…", #selector(layoutMenu), to: tools)
      add("刷新图标", #selector(refreshIcons), "r", to: tools)
      add("展开全部", #selector(all), to: tools)
      if ordinary {
        add("普通模式下左键点击图标显示菜单", #selector(leftMenu), to: tools)
        tools.items.last?.state = defaults.bool(forKey: "normalLeftMenu") ? .on : .off
      } else if !aggregationPending {
        add("聚合模式下工具条始终显示", #selector(pinMenu), to: tools)
        tools.items.last?.state = persistent ? .on : .off
      }
      if let status = automationStatus {
        tools.addItem(withTitle: status, action: nil, keyEquivalent: "")
      }
      if holdWanted && state != .paused {
        add("按条件保持展开", #selector(holdMenu), to: tools)
        tools.items.last?.state = heldOpen ? .on : .off
      }
      tools.addItem(.separator())
      add(state == .paused ? "恢复管理" : "暂停管理", #selector(pauseMenu), to: tools)
      if !ordinary && !aggregationPending && state != .paused {
        add("搜索图标…", #selector(searchMenu))
      }
      if state != .paused {
        add("静默模式", #selector(quietMenu))
        menu.items.last?.state = quiet ? .on : .off
      }
      if !automation.profiles.isEmpty && state != .paused {
        let list = NSMenu()
        menu.addItem(withTitle: L("切换配置"), action: nil, keyEquivalent: "").submenu = list
        for profile in automation.profiles {
          add(profile.name, #selector(profileMenu(_:)), to: list)
          list.items.last?.title = profile.name
          list.items.last?.representedObject = profile.id
          list.items.last?.state = profile.id == automation.active ? .on : .off
        }
      }
    }
    menu.addItem(.separator())
    add("问题反馈", #selector(feedback))
    if !OtohaBridge.hosted {
      add(updates.available.map { "有新版本 " + $0 + "…" } ?? "检查更新…", #selector(updateMenu))
    }
    menu.addItem(.separator())
    add("退出 BarFold", #selector(quit), "q")
    if fromStrip, let view = panel?.contentView {
      menu.popUp(
        positioning: nil,
        at: NSPoint(
          x: view.bounds.maxX - 36,
          y: view.isFlipped ? view.bounds.maxY : 0), in: view)
    } else if fromOtoha {
      menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    } else if let button = entry.button {
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 3), in: button)
    }
  }
  @objc func refreshIcons() {
    guard supported, state != .paused, !moving else { return }
    if aggregationPending { show(2); return }
    let close = foldAfterScan || state != .expanded
    let request = pendingReveal
    expand()
    pendingReveal = request
    rescanSoon(close: close, forceScan: true, fresh: true)
  }
  @objc private func pinMenu() {
    setPinned(!persistent)
  }
  @objc private func leftMenu() {
    defaults.set(!defaults.bool(forKey: "normalLeftMenu"), forKey: "normalLeftMenu")
    updateSymbol()
  }
  @objc func feedback() {
    if let url = URL(string: "https://github.com/Conlin-Git/BarFold/issues/new") {
      NSWorkspace.shared.open(url)
    }
  }
  @objc private func all() { expand() }
  @objc private func revealMenu() { DispatchQueue.main.async { self.useShortcut("global") } }
  @objc private func pauseMenu() { pause() }
  // The entry menu is still closing here, and it would take the key window back.
  @objc private func quietMenu() { DispatchQueue.main.async { self.setQuiet(!self.quiet) } }
  @objc private func holdMenu() { DispatchQueue.main.async { self.toggleHold() } }
  @objc private func profileMenu(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? UUID else { return }
    DispatchQueue.main.async { self.applyProfile(id) }
  }
  @objc private func searchMenu() { DispatchQueue.main.async { self.toggleSearch() } }
  @objc private func settings() { show(0) }
  @objc private func layoutMenu() { editLayout() }
  @objc private func updateMenu() {
    show(3)
    updates.check()
  }
  @objc private func quit() { NSApp.terminate(nil) }
}
