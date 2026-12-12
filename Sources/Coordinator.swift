import AppKit
import ServiceManagement
import SwiftUI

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
      schedulePointerCheck()
      if state == .closed && (oldValue == .interacting || oldValue == .expanded)
        && !pendingApps.isEmpty { refreshMembership() }
    }
  }
  @Published var page = 0
  @Published var ax = false
  @Published var capture = false
  @Published var login = false
  @Published var message = ""
  @Published var layout = Layout()
  @Published var items = [Item]() {
    didSet { syncShortcuts() }
  }
  let strip = StripContent()
  @Published var images = [String: NSImage]() {
    didSet { strip.images = images }
  }
  @Published var busy = false
  private(set) var layoutReady = false
  @Published var moving = false
  private var positionTimer: Timer?
  private var missedEntry = false
  let updates = UpdateService()
  let supported = ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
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
  var pendingApps = [pid_t: ProcessInfoItem]()
  var menuOpen = false, layoutSession = false
  var monitorPopup = false, lastPopupCheck: TimeInterval = 0
  let menuProbe = Discovery()
  @Published private(set) var entryObstructed = false
  enum ToolbarAction { case preview, toggleAll }
  var previewButtonFrame = CGRect.zero
  private var previewAfterScan = false
  var dismissStripOnExit = false
  var lastStripAnchor: CGPoint?
  var closeWhenFinished = false
  var foldedBeforeSleep = false
  private(set) var foldAfterScan = false
  var serial = 0
  let dragToken = UUID().uuidString + ":"
  var localMonitor: Any?, globalMonitor: Any?
  var dwell = Dwell()
  var cachedAt: TimeInterval = 0
  var cachedBand = CGRect.zero
  var activePID: pid_t?
  var blocked = [CGRect]()
  var expandedBounds: Boundaries?
  private var markerSettlesAt: TimeInterval = 0
  private let writes = DispatchQueue(label: "com.conlin.BarFold.layout", qos: .utility)
  private var queuedLayout: Layout?
  private var displayedSymbol: String?
  var visibleUntil: Date?
  var menuBand: CGRect? {
    guard let main = NSScreen.screens.first, NSMenu.menuBarVisible() else { return nil }
    return CGRect(
      x: 0, y: 0, width: main.frame.width,
      height: max(main.safeAreaInsets.top, NSStatusBar.system.thickness))
  }
  private let positionNote = "菜单栏入口不可见，已展开图标。请在系统设置中检查 BarFold 的显示位置。"

  var shortcuts = ShortcutHub()
  @Published var selectedID: String?
  @Published var spacing = IconSpacing.current
  @Published var symbolName = "macwindow"
  @Published var menuFeedback = ""
  @Published var metrics = "正在测量菜单栏…"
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
    updates.start()
    if FileManager.default.fileExists(atPath: storage.path)
      || FileManager.default.fileExists(atPath: storage.appendingPathExtension("bak").path)
    {
      do { layout = try Layout.load(storage) } catch { message = "配置读取失败，请核对布局。" }
    }
    entry = make("BarFold.Entry", "BarFold", "chevron.down", #selector(toggle))
    updateSymbol()
    if supported {
      b = make("BarFold.B", "B · 收纳区右边界", "minus", #selector(toggle))
      a = make("BarFold.A", "A · 始终隐藏区右边界", "line.3.horizontal.decrease", #selector(layoutMenu))
    } else {
      state = .paused
      message = "此系统版本仅启用设置和更新。"
    }
    if defaults.bool(forKey: "paused") { state = .paused }
    updatePermissions()
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    let wc = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
    ] {
      wc.addObserver(self, selector: #selector(screenChanged), name: event, object: nil)
    }
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
    ] {
      wc.addObserver(self, selector: #selector(suspend), name: event, object: nil)
    }
    for event in [
      NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
    ] {
      wc.addObserver(self, selector: #selector(appListChanged), name: event, object: nil)
    }
    if supported {
      installObservers()
      shortcuts.start { [weak self] id in self?.useShortcut(id) }
      syncShortcuts()
    }
    timer = Timer.scheduledTimer(withTimeInterval: Interaction.pointerPoll, repeats: true) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    if supported {
      positionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.checkEntryPosition() }
      }
      positionTimer?.tolerance = 0.35
    }
    schedulePointerCheck()
    let first = !defaults.bool(forKey: "welcomed")
    if first || defaults.bool(forKey: "pending") || !message.isEmpty {
      if defaults.bool(forKey: "pending") {
        message = "上次操作未完成，请核对排列后再收起。"
        defaults.set(false, forKey: "pending")
      }
      show(0)
      defaults.set(true, forKey: "welcomed")
    } else if supported && state != .paused {
      rescanSoon(close: true)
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
  func updateSymbol() {
    let choice = defaults.string(forKey: "symbol") ?? "macwindow"
    if symbolName != choice { symbolName = choice }
    let regular = ordinary
    // The strip responds on mouse-down. Keep menu and ordinary clicks on release.
    entry?.button?.sendAction(
      on: regular ? [.leftMouseUp, .rightMouseUp] : [.leftMouseDown, .rightMouseUp])
    let symbol =
      regular
      ? ((state == .normal || state == .expanded) ? "chevron.right" : "chevron.left") : symbolName
    guard let button = entry?.button, displayedSymbol != symbol else { return }
    displayedSymbol = symbol
    button.image = StatusIcon.image(symbol)
    button.setAccessibilityLabel("BarFold")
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
      message = "这张图片完全透明。请选择有图案的图片，或直接选择“透明图标”。"
    } catch { message = "无法读取这张图片，请选择其他图片。" }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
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
    NotificationCenter.default.removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    timer?.invalidate()
    positionTimer?.invalidate()
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    shortcuts.stop()
    if entry != nil { expand() }
    panel?.contentView = nil
    window?.contentView = nil
    writes.sync {}
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if entry != nil && window?.isVisible == true { updatePermissions() }
  }
  func updatePermissions(checkLogin: Bool = true) {
    let wasAX = ax
    let wasCapture = capture
    let trusted = AXIsProcessTrusted()
    let allowed = CGPreflightScreenCaptureAccess()
    let enabled = checkLogin ? SMAppService.mainApp.status == .enabled : login
    if trusted != ax { ax = trusted }
    if allowed != capture { capture = allowed }
    if enabled != login { login = enabled }
    if wasAX != ax {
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
      clear()
      message = "辅助功能不可用，已切换为手动分组。"
    }
    if timer != nil, supported, !moving, state != .paused {
      if ax && !wasAX && !ordinary && (state == .normal || state == .closed) {
        // A permission grant can change the effective mode without changing
        // the stored radio button. Populate the strip before the next click.
        switchMode()
      } else if ax && (!wasAX || (capture && !wasCapture)) && state == .expanded
        && layoutSession && !foldAfterScan && window?.isVisible == true
      {
        rescanSoon()
      }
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
    guard supported, let screen = NSScreen.screens.first else { return nil }
    let offsets = [a, b, entry].compactMap { item -> CGFloat? in
      guard let name = item?.autosaveName else { return nil }
      return CGFloat(defaults.double(forKey: "NSStatusItem Preferred Position " + name))
    }
    return Interaction.fallbackBounds(
      width: screen.frame.width,
      height: max(NSStatusBar.system.thickness, screen.safeAreaInsets.top), offsets: offsets)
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
    for (index, name) in ["A · 始终隐藏区右边界", "B · 收纳区右边界", "BarFold"].enumerated() {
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
          self.message = "无法保存布局 · " + error.localizedDescription
        }
      }
    }
  }
  func cancelJobs(fadeStrip: Bool = false) {
    serial += 1
    foldAfterScan = false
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
    closeWhenFinished = false
    previewAfterScan = false
    panel?.dismissStrip(animated: fadeStrip)
    outsideSince = nil
    visibleUntil = nil
    monitorPopup = false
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
  private func restoreMarker() {
    guard !b.isVisible else { return }
    b.isVisible = true
    // Only a layout scan needs to wait for the native insertion to finish.
    markerSettlesAt = ProcessInfo.processInfo.systemUptime + 0.55
  }
  func narrow() {
    if let a { narrow(a) }
    if let b {
      narrow(b)
      restoreMarker()
    }
  }
  func expand() {
    cancelJobs()
    membershipJob?.cancel()
    pendingApps.removeAll()
    narrow()
    if state != .paused && state != .expanded { state = .expanded }
    updateSymbol()
  }
  func pause() {
    guard supported, !moving else { return }
    missedEntry = false
    expand()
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
      rescanSoon(background: entering && !items.isEmpty && layoutReady)
    }
  }
  func leaveLayout() {
    guard layoutSession else { return }
    layoutSession = false
    if moving { closeWhenFinished = true } else if state == .expanded { collapse() }
  }
  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === window {
      previewAfterScan = false
      leaveLayout()
      window?.contentView = nil
      NSApp.setActivationPolicy(.accessory)
    }
  }
  func navigate(_ tab: Int) {
    if tab != 1 { leaveLayout() }
    if page != tab {
      previewAfterScan = false
      page = tab
    }
    if tab == 2 { updatePermissions(checkLogin: false) }
  }
  func refresh(thenClose: Bool = false, retries: Int = 2, background: Bool = false) {
    guard ax, supported, state == .expanded, !moving, let markers = bounds() else {
      if thenClose { finishCollapse() }
      return
    }
    serial += 1
    let generation = serial
    scanJob?.cancel()
    snapshotJob?.cancel()
    if !background { busy = true }
    let processes = ProcessInfoItem.running()
    scanJob = Task {
      var found = await discovery.scan(processes, y: markers.entry.midY)
      guard !Task.isCancelled, serial == generation else { return }
      let scale = entry.button?.window?.backingScaleFactor ?? 2
      let isCapturing = capture
      // Stage row metadata and images together. Refresh the strip on collapse
      // without discarding cached pinned icons needed by the layout page.
      let cacheIDs = Layout.reusableIcons(previous: items, current: found)
      var nextImages = images.filter { cacheIDs.contains($0.key) }
      if isCapturing {
        let targets = thenClose
          ? found.filter { nextImages[$0.id] == nil || markers.zone($0.frame.midX) == .folded }
          : found
        let fresh = await Snapshots.collect(
          targets, scale: scale, visibleBand: menuBand, discovery: discovery,
          cachedIDs: Set(nextImages.keys))
        guard !Task.isCancelled, serial == generation else { return }
        for (id, image) in fresh {
          nextImages[id] = NSImage(
            cgImage: image,
            size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        }
      }
      if busy { busy = false }
      guard let now = bounds(), markers.matches(now) else {
        if retries > 0 {
          rescanSoon(close: thenClose, forceScan: true, retries: retries - 1, background: background)
          return
        }
        message = "布局已变化，请重新识别。"
        foldAfterScan = false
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
      // Publish only after the last await. The first frame has real icons and
      // usable controls, and subsequent scans keep the previous frame intact.
      layoutReady = isCapturing == capture
      if items != found { items = found }
      expandedBounds = markers
      var next = layout
      next.register(found, bounds: markers, manual: true)
      if layout != next { layout = next }
      if images != nextImages { images = nextImages }
      save()
      let summary = "已识别 \(found.count) 个图标 · \(images.count) 个快照"
      if metrics != summary { metrics = summary }
      if thenClose {
        finishCollapse()
        if !ordinary && state == .closed { prepareStrip(layout.strip(found)) }
      }
    }
  }
  func collapse(force: Bool = false) {
    guard supported, state != .paused, state != .closed, !moving else { return }
    guard !entryObstructed else { return }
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
    guard state == .expanded, let markers = bounds() else { return }
    guard !entryObstructed else { return }
    expandedBounds = markers
    if !message.isEmpty { message = "" }
    let preview = previewAfterScan
    closeMarkers()
    if preview && window?.isVisible == true { testEntry() }
  }
  private func closeMarkers() {
    dwell.suppress()
    cancelJobs()
    widen(b)
    restoreMarker()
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
          let summary = "已识别 \(items.count) 个图标 · \(images.count) 个快照"
          if metrics != summary { metrics = summary }
        }
        if visible != false || !NSMenu.menuBarVisible() {
          if persistent && state == .closed { reveal(hover: true) }
          return
        }
        if attempt == 1, let expected = expandedBounds, state == .closed || !ordinary {
          let target = state == .closed ? b : a
          let edge = state == .closed ? expected.b : expected.a
          target?.length = max(64, edge.maxX - (NSScreen.screens.first?.frame.minX ?? 0) + 4)
        }
      }
      guard serial == ticket else { return }
      setEntryObstructed(true)
    }
  }
  @objc private func clear() {
    missedEntry = false
    expand()
    expandedBounds = nil
    layoutReady = false
    images = [:]
    items = []
    strip.items = []
  }
  @objc func suspend() {
    foldedBeforeSleep = foldedBeforeSleep || foldAfterScan || (state != .expanded && state != .paused)
    clear()
  }
  @objc func screenChanged() {
    guard supported, state != .paused else {
      foldedBeforeSleep = false
      return
    }
    // Wake, active Space and display notifications often arrive as a burst.
    // The first callback expands the markers temporarily to measure them.
    let closed =
      foldedBeforeSleep || foldAfterScan || state == .closed || state == .floating
      || state == .normal || state == .interacting
    foldedBeforeSleep = false
    clear()
    rescanSoon(close: closed)
  }
  func performToolbarAction(_ action: ToolbarAction) {
    guard supported, !busy, !moving, state != .paused else { return }
    guard !entryObstructed else { return }
    switch action {
    case .preview:
      if state == .expanded && !ordinary && !layoutReady {
        previewAfterScan = true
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
    guard supported, state != .paused, !moving, !busy, state != .interacting,
      ProcessInfo.processInfo.systemUptime >= markerSettlesAt,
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
    entryObstructed = obstructed
    syncShortcuts()
    if entryObstructed {
      expand()
      message = positionNote
    } else {
      // Leave the bar expanded to avoid repeated fold/unfold cycles on a crowded display.
      if message == positionNote { message = "" }
      rescanSoon(close: false)
    }
  }
  @objc private func appListChanged(_ notification: Notification) {
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    else { return }
    let quitting = notification.name == NSWorkspace.didTerminateApplicationNotification
    if quitting {
      pendingApps.removeValue(forKey: app.processIdentifier)
      if items.contains(where: { $0.pid == app.processIdentifier }) {
        items.removeAll { $0.pid == app.processIdentifier }
        let ids = Set(items.map(\.id))
        images = images.filter { ids.contains($0.key) }
        refreshVisibleStrip()
      }
    }
    if state == .expanded && !moving && !busy && !foldAfterScan
      && page == 1 && window?.isVisible == true
    {
      rescanSoon(background: layoutReady && !items.isEmpty)
    } else if !quitting, !ordinary,
      state == .floating || state == .closed || state == .interacting || foldAfterScan,
      let process = ProcessInfoItem.process(app)
    {
      pendingApps[process.pid] = process
      if state == .closed || state == .floating { refreshMembership() }
    }
  }
  func rescanSoon(
    close: Bool = false, forceScan: Bool = false, retries: Int = 2, background: Bool = false
  ) {
    guard supported, state == .expanded, !moving, !entryObstructed else { return }
    foldAfterScan = close
    rescanJob?.cancel()
    if !close && ax && !background { busy = true }
    rescanJob = Task {
      // AppKit can report saved positions while the actual marker windows
      // are still sliding in. Only a full scan needs stable geometry.
      let scan = !close || !ordinary || forceScan
      let settling = markerSettlesAt - ProcessInfo.processInfo.systemUptime
      try? await Task.sleep(for: .seconds(max(scan ? 0.175 : 0.1, settling)))
      guard !Task.isCancelled, state == .expanded else { return }
      if scan { updatePermissions(checkLogin: false) }
      guard !Task.isCancelled, state == .expanded else { return }
      var previous = actualBounds()
      for _ in 0..<6 {
        if !scan && previous != nil { break }
        try? await Task.sleep(for: .milliseconds(45))
        guard !Task.isCancelled, state == .expanded else { return }
        let current = actualBounds()
        if let current, previous?.matches(current) == true { break }
        previous = current
      }
      normalizeRoles()
      if busy { busy = false }
      if entryObstructed {
        foldAfterScan = false
        message = positionNote
        return
      }
      guard bounds() != nil else {
        foldAfterScan = false
        message = "未检测到分隔标记，请在系统设置 → 菜单栏中允许显示 BarFold。"
        return
      }
      if !message.isEmpty { message = "" }
      if close && ordinary && !forceScan {
        finishCollapse()
        return
      }
      refresh(thenClose: close, retries: retries, background: background)
    }
  }
  func show(_ tab: Int) {
    // Only the settings window owns a Dock presence. A floating strip is an accessory.
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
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
      w.isReleasedWhenClosed = false
      w.center()
      window = w
    }
    if !(window?.contentView is NSHostingView<Preferences>) {
      let host = NSHostingView(rootView: Preferences(model: self))
      host.safeAreaRegions = []
      host.sizingOptions = []
      window?.contentView = host
      window?.setContentSize(NSSize(width: 860, height: 660))
    }
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
  @objc func toggle(_ sender: NSStatusBarButton) {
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
    switch state {
    case .closed: reveal()
    case .paused: show(0)
    case .floating where persistent: openMenu()
    default: collapse()
    }
  }
  func openMenu(fromStrip: Bool = false) {
    guard !menuOpen else { return }
    menuOpen = true
    defer {
      menuOpen = false
      outsideSince = nil
    }
    let menu = NSMenu()
    let tools = NSMenu()
    func add(_ title: String, _ action: Selector, _ key: String = "", to target: NSMenu? = nil) {
      let row = (target ?? menu).addItem(withTitle: title, action: action, keyEquivalent: key)
      row.target = self
    }
    entry.button?.highlight(true)
    defer { entry.button?.highlight(false) }
    add("偏好设置", #selector(settings), ",")
    if supported {
      let more = menu.addItem(withTitle: "菜单栏管理", action: nil, keyEquivalent: "")
      more.submenu = tools
      add("菜单栏布局…", #selector(layoutMenu), to: tools)
      add("刷新图标", #selector(refreshIcons), "r", to: tools)
      add("展开全部", #selector(all), to: tools)
      if ordinary {
        add("普通模式下左键点击图标显示菜单", #selector(leftMenu), to: tools)
        tools.items.last?.state = defaults.bool(forKey: "normalLeftMenu") ? .on : .off
      } else {
        add("聚合模式下工具条始终显示", #selector(pinMenu), to: tools)
        tools.items.last?.state = persistent ? .on : .off
      }
      tools.addItem(.separator())
      add(state == .paused ? "恢复管理" : "暂停管理", #selector(pauseMenu), to: tools)
    }
    menu.addItem(.separator())
    add("问题反馈", #selector(feedback))
    add("更多免费 Apps", #selector(freeApps))
    add(updates.available.map { "有新版本 " + $0 + "…" } ?? "检查更新…", #selector(updateMenu))
    menu.addItem(.separator())
    add("退出 BarFold", #selector(quit), "q")
    if fromStrip, let view = panel?.contentView {
      menu.popUp(
        positioning: nil,
        at: NSPoint(
          x: view.bounds.maxX - 36,
          y: view.isFlipped ? view.bounds.maxY : 0), in: view)
    } else if let button = entry.button {
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 3), in: button)
    }
  }
  @objc func refreshIcons() {
    guard supported, state != .paused, !moving else { return }
    let close = state != .expanded
    expand()
    rescanSoon(close: close, forceScan: true)
  }
  @objc private func pinMenu() {
    setPinned(!persistent)
  }
  @objc private func leftMenu() {
    defaults.set(!defaults.bool(forKey: "normalLeftMenu"), forKey: "normalLeftMenu")
  }
  @objc func feedback() {
    if let url = URL(string: "https://github.com/Conlin-Git/BarFold/issues/new") {
      NSWorkspace.shared.open(url)
    }
  }
  @objc func freeApps() {
    if let url = URL(string: "https://apps.apple.com/cn/mac/charts/36?chart=top-free") {
      NSWorkspace.shared.open(url)
    }
  }
  @objc private func all() { expand() }
  @objc private func pauseMenu() { pause() }
  @objc private func settings() { show(0) }
  @objc private func layoutMenu() { editLayout() }
  @objc private func updateMenu() {
    show(3)
    updates.check()
  }
  @objc private func quit() { NSApp.terminate(nil) }
}
