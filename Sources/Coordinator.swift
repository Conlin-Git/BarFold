import AppKit
import ServiceManagement
import SwiftUI

@main @MainActor struct BarFold {
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = Coordinator()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor final class Coordinator: NSObject, ObservableObject, NSApplicationDelegate {
  enum State { case expanded, closed, normal, floating, interacting, paused }
  @Published var state = State.expanded
  @Published var page = 0
  @Published var ax = false
  @Published var capture = false
  @Published var login = false
  @Published var message = ""
  @Published var layout = Layout()
  @Published var items = [Item]()
  @Published var images = [String: NSImage]()
  @Published var busy = false
  @Published var moving = false
  @Published var stripItems = [Item]()
  @Published var focused = 0
  let updates = UpdateService()
  let supported = ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
  let defaults = UserDefaults.standard
  private let storage = URL.applicationSupportDirectory.appendingPathComponent(
    "BarFold/layout.json")
  let discovery = Discovery()
  var window: NSWindow?, panel: StripPanel?
  var a: NSStatusItem!, b: NSStatusItem!, entry: NSStatusItem!
  var scanJob: Task<Void, Never>?, snapshotJob: Task<Void, Never>?, actionJob: Task<Void, Never>?,
    rescanJob: Task<Void, Never>?
  var timer: Timer?, insideSince: Date?, outsideSince: Date?
  var menuOpen = false, normalArmed = false
  var serial = 0
  var dragging: String?
  var localMonitor: Any?, globalMonitor: Any?
  var dwell = Dwell()
  var cachedAt: TimeInterval = 0
  var cachedBand = CGRect.zero
  var activePID: pid_t?
  var blocked = [CGRect]()
  var expandedBounds: Boundaries?
  var visibleUntil: Date?
  var menuBand: CGRect? {
    guard let main = NSScreen.screens.first, NSMenu.menuBarVisible() else { return nil }
    return CGRect(
      x: 0, y: 0, width: main.frame.width,
      height: max(main.safeAreaInsets.top, NSStatusBar.system.thickness))
  }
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
      "trigger": BarTrigger.hover.rawValue, "delay": 15.0, "gap": 4.0, "symbol": "macwindow",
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
    if FileManager.default.fileExists(atPath: storage.path) {
      do { layout = try Layout.load(storage) } catch { message = "配置读取失败，请核对布局。" }
    }
    entry = make("BarFold.Entry", "BarFold", "chevron.down", #selector(toggle))
    updateSymbol()
    if supported {
      b = make("BarFold.B", "B · 收纳区右边界", "line.vertical", #selector(toggle))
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
      wc.addObserver(self, selector: #selector(clear), name: event, object: nil)
    }
    for event in [
      NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
    ] {
      wc.addObserver(self, selector: #selector(appListChanged), name: event, object: nil)
    }
    if supported {
      installObservers()
      shortcuts.start { [weak self] id in self?.useShortcut(id) }
    }
    timer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    timer?.tolerance = 0.012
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
    item.button?.target = self
    item.button?.action = action
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    return item
  }
  func updateSymbol() {
    symbolName = defaults.string(forKey: "symbol") ?? "macwindow"
    let regular = defaults.bool(forKey: "normal")
    let symbol =
      regular
      ? ((state == .normal || state == .expanded) ? "chevron.right" : "chevron.left") : symbolName
    entry?.button?.image = StatusIcon.image(symbol)
    entry?.button?.setAccessibilityLabel("BarFold")
  }
  func selectSymbol(_ name: String) {
    do {
      if name == "custom", try !StatusIcon.choose() { return }
      defaults.set(name, forKey: "symbol")
      updateSymbol()
    } catch { message = "无法读取这张图片，请选择其他图片。" }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show(0)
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
    timer?.invalidate()
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    shortcuts.stop()
    if entry != nil { expand() }
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if entry != nil { updatePermissions() }
  }
  func updatePermissions() {
    let wasAX = ax
    let wasCapture = capture
    ax = AXIsProcessTrusted()
    capture = CGPreflightScreenCaptureAccess()
    login = SMAppService.mainApp.status == .enabled
    if wasCapture && !capture {
      images = [:]
      snapshotJob?.cancel()
    }
    if wasAX && !ax {
      clear()
      message = "辅助功能不可用，已切换为手动分组。"
    }
    if ax && !wasAX && state == .expanded && page == 1 { refresh() }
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
    let offsets = ["A", "B", "Entry"].map {
      CGFloat(defaults.double(forKey: "NSStatusItem Preferred Position BarFold." + $0))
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
    for (index, name) in ["A · 始终隐藏区右边界", "B · 收纳区右边界", "BarFold"].enumerated() {
      let status = ordered[index]
      status.length = index == 2 ? NSStatusItem.squareLength : 16
      status.button?.toolTip = name
      status.button?.action = index == 0 ? #selector(layoutMenu) : #selector(toggle)
      if index != 2 {
        status.button?.image = NSImage(
          systemSymbolName: index == 0 ? "line.3.horizontal.decrease" : "minus",
          accessibilityDescription: name)
      }
    }
    updateSymbol()
  }
  func save() {
    do { try layout.save(storage) } catch { message = "无法保存布局 · " + error.localizedDescription }
  }
  func cancelJobs() {
    serial += 1
    menuFeedback = ""
    scanJob?.cancel()
    actionJob?.cancel()
    snapshotJob?.cancel()
    rescanJob?.cancel()
    busy = false
    moving = false
    panel?.orderOut(nil)
    entry?.button?.highlight(false)
    outsideSince = nil
    visibleUntil = nil
    insideSince = nil
    normalArmed = false
    entry?.button?.toolTip = "BarFold"
  }
  func widen(_ item: NSStatusItem) {
    let width = NSScreen.screens.map { $0.frame.width }.max() ?? 3000
    item.length = width + 64
    item.button?.imagePosition = .noImage
  }
  func narrow() {
    for item in [a, b].compactMap({ $0 }) {
      item.length = 16
      item.button?.imagePosition = .imageOnly
    }
  }
  func expand() {
    cancelJobs()
    narrow()
    if state != .paused { state = .expanded }
    updateSymbol()
  }
  func pause() {
    expand()
    state = state == .paused && supported ? .expanded : .paused
    defaults.set(state == .paused, forKey: "paused")
    if state == .expanded { refresh() }
  }
  func editLayout() {
    expand()
    show(1)
    rescanSoon()
  }
  func refresh(thenClose: Bool = false) {
    guard ax, supported, state == .expanded, let markers = bounds() else {
      if thenClose { finishCollapse() }
      return
    }
    serial += 1
    let generation = serial
    scanJob?.cancel()
    snapshotJob?.cancel()
    busy = true
    let processes = ProcessInfoItem.running()
    scanJob = Task {
      let found = await discovery.scan(processes, y: markers.entry.midY)
      guard !Task.isCancelled, serial == generation else { return }
      busy = false
      guard let now = bounds(), Geometry.reliableMatch(markers.b, now.b),
        Geometry.reliableMatch(markers.a, now.a)
      else {
        message = "布局已变化，请重新识别。"
        return
      }
      items = found
      expandedBounds = markers
      layout.register(found, bounds: markers, manual: true)
      save()
      metrics = "已识别 \(found.count) 个图标"
      if thenClose {
        let targets = layout.ordered(found, in: .folded)
        if capture && !defaults.bool(forKey: "normal") && !targets.isEmpty {
          busy = true
          let scale = entry.button?.window?.backingScaleFactor ?? 2
          let fresh = await Snapshots.collect(
            targets, scale: scale, visibleBand: menuBand, discovery: discovery)
          guard !Task.isCancelled, serial == generation else { return }
          busy = false
          images =
            CGPreflightScreenCaptureAccess()
            ? fresh.mapValues {
              NSImage(
                cgImage: $0,
                size: NSSize(width: CGFloat($0.width) / scale, height: CGFloat($0.height) / scale))
            } : [:]
        }
        finishCollapse()
      } else {
        takeSnapshots(found, live: false)
      }
    }
  }
  func collapse() {
    guard supported, state != .paused, !moving else { return }
    if state == .floating {
      dwell.suppress()
      cancelJobs()
      state = .closed
      return
    }
    expand()
    rescanSoon(close: true)
  }
  private func finishCollapse() {
    guard state == .expanded, let markers = bounds() else { return }
    expandedBounds = markers
    message = ""
    dwell.suppress()
    cancelJobs()
    widen(b)
    state = .closed
    updateSymbol()
    verifyEntry()
  }
  func verifyEntry() {
    let ticket = serial
    Task {
      for attempt in 0...2 {
        try? await Task.sleep(for: .milliseconds(attempt == 0 ? 240 : 300))
        guard serial == ticket, let f = entry.button?.window?.frame else { return }
        let screen = NSScreen.screens.first {
          $0.frame.minX <= f.midX && $0.frame.maxX > f.midX && abs($0.frame.maxY - f.maxY) < 100
        }
        metrics = "已识别 \(items.count) 个图标 · \(images.count) 个快照"
        if screen != nil || !NSMenu.menuBarVisible() {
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
      expand()
      message = "入口不可见，已展开。请检查系统菜单栏设置和入口的位置。"
    }
  }
  @objc private func clear() {
    expand()
    images = [:]
    items = []
    stripItems = []
  }
  @objc private func screenChanged() {
    let closed = state == .closed || state == .floating || state == .normal
    clear()
    rescanSoon(close: closed)
  }
  @objc private func appListChanged() {
    items.removeAll {
      NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier != $0.bundle
    }
    images = images.filter { pair in items.contains { $0.id == pair.key } }
    if state == .expanded && !moving && !busy && page == 1 && window?.isVisible == true {
      rescanSoon()
    } else if state == .floating {
      collapse()
    }
  }
  private func rescanSoon(close: Bool = false) {
    rescanJob?.cancel()
    rescanJob = Task {
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled, state == .expanded else { return }
      updatePermissions()
      normalizeRoles()
      for _ in 0..<4 where bounds() == nil {
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, state == .expanded else { return }
        normalizeRoles()
      }
      guard bounds() != nil else {
        message = "未检测到分隔标记，请在系统设置 → 菜单栏中允许显示 BarFold。"
        return
      }
      message = ""
      refresh(thenClose: close)
    }
  }
  func show(_ tab: Int) {
    page = tab
    if window == nil {
      let w = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
        styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
        defer: false)
      w.title = "BarFold"
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.isReleasedWhenClosed = false
      w.contentView = NSHostingView(rootView: Preferences(model: self))
      w.center()
      window = w
    }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
  @objc func toggle() {
    if NSApp.currentEvent?.type == .rightMouseUp
      || NSApp.currentEvent?.modifierFlags.contains(.control) == true
    {
      openMenu()
      return
    }
    if state == .closed
      && !Interaction.permitsClick(
        normal: ordinary, trigger: trigger, onEntry: NSApp.currentEvent?.window !== b.button?.window
      )
    {
      return
    }
    dwell.suppress()
    switch state {
    case .closed: reveal()
    case .paused: show(0)
    default: collapse()
    }
  }
  private func openMenu() {
    menuOpen = true
    defer { menuOpen = false }
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector, _ key: String = "") {
      let row = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
      row.target = self
    }
    entry.button?.highlight(true)
    defer { entry.button?.highlight(state == .floating) }
    add("偏好设置…", #selector(settings), ",")
    if supported {
      add("菜单栏布局…", #selector(layoutMenu))
      add("刷新图标", #selector(refreshIcons), "r")
      add("展开全部", #selector(all))
      if !ordinary {
        add("聚合模式下工具条始终显示", #selector(pinMenu))
        menu.items.last?.state = persistent ? .on : .off
      }
      menu.addItem(.separator())
      add(state == .paused ? "恢复管理" : "暂停管理", #selector(pauseMenu))
    }
    menu.addItem(.separator())
    add(updates.available.map { "有新版本 " + $0 + "…" } ?? "检查更新…", #selector(updateMenu))
    menu.addItem(.separator())
    add("退出 BarFold", #selector(quit), "q")
    if let button = entry.button {
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 3), in: button)
    }
  }
  @objc func refreshIcons() {
    let close = state != .expanded
    expand()
    rescanSoon(close: close)
  }
  @objc private func pinMenu() {
    defaults.set(!persistent, forKey: "keepStrip")
    togglePinned()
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
