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
      "hover": true, "delay": 1.5, "gap": 4.0, "symbol": "rectangle.compress.vertical",
    ])
    if args.contains("--render-settings") {
      renderSettings()
      return
    }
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
    timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    timer?.tolerance = 0.035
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
    entry?.button?.image =
      NSImage(
        systemSymbolName: defaults.string(forKey: "symbol") ?? "chevron.down",
        accessibilityDescription: "BarFold")
      ?? NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "BarFold")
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
  func bounds() -> Boundaries? {
    guard supported, let left = a?.button?.window?.frame, let right = b?.button?.window?.frame,
      let trigger = entry.button?.window?.frame, let primary = NSScreen.screens.first
    else { return nil }
    func cg(_ f: CGRect) -> CGRect {
      CGRect(x: f.minX, y: primary.frame.maxY - f.maxY, width: f.width, height: f.height)
    }
    let result = Boundaries(a: cg(left), b: cg(right), entry: cg(trigger))
    return result.valid ? result : nil
  }
  func save() {
    do { try layout.save(storage) } catch { message = "无法保存布局 · " + error.localizedDescription }
  }
  func cancelJobs() {
    serial += 1
    scanJob?.cancel()
    actionJob?.cancel()
    snapshotJob?.cancel()
    rescanJob?.cancel()
    busy = false
    moving = false
    panel?.orderOut(nil)
    outsideSince = nil
    insideSince = nil
    normalArmed = false
    entry?.button?.toolTip = "BarFold"
  }
  func widen(_ item: NSStatusItem) {
    let width = NSScreen.screens.map { $0.frame.width }.max() ?? 3000
    item.length = max(10000, width * 2)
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
      layout.register(found, bounds: markers, manual: true)
      save()
      if thenClose {
        let targets = layout.ordered(found, in: .folded)
        if capture && !defaults.bool(forKey: "normal") && !targets.isEmpty {
          busy = true
          let scale = entry.button?.window?.backingScaleFactor ?? 2
          let fresh = await Snapshots.collect(targets, scale: scale)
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
        takeSnapshots(layout.ordered(found, in: .folded), live: false)
      }
    }
  }
  func collapse() {
    guard supported, state != .paused, !moving else { return }
    if state == .floating {
      cancelJobs()
      state = .closed
      return
    }
    expand()
    rescanSoon(close: true)
  }
  private func finishCollapse() {
    guard state == .expanded, bounds() != nil else { return }
    cancelJobs()
    widen(b)
    state = .closed
    verifyEntry()
  }
  func verifyEntry() {
    let ticket = serial
    Task {
      try? await Task.sleep(for: .milliseconds(300))
      guard serial == ticket, let f = entry.button?.window?.frame else { return }
      if !NSScreen.screens.contains(where: { $0.frame.intersects(f) }) && NSMenu.menuBarVisible() {
        expand()
        message = "入口位置异常，已自动展开。"
      }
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
    images = [:]
    items.removeAll {
      NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier != $0.bundle
    }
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
      guard bounds() != nil else {
        message = "请按住 ⌘，从左到右排列 A、B、BarFold。"
        return
      }
      refresh(thenClose: close)
    }
  }
  func show(_ tab: Int) {
    page = tab
    if window == nil {
      let w = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 820, height: 555),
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
    add("设置…", #selector(settings), ",")
    if supported {
      add("菜单栏布局…", #selector(layoutMenu))
      add("展开全部", #selector(all))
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
