import AppKit
import ApplicationServices

// Module-level doubles take precedence over the imported functions, so Sources
// run unchanged. They fall through to the system unless a test turns them on.
enum FakeAX {
  struct Icon {
    var label = ""
    var frame: CGRect
  }
  nonisolated(unsafe) static var on = false
  nonisolated(unsafe) static var icons = [pid_t: [Icon]]()
  // The next requests to this process that end in a messaging timeout.
  nonisolated(unsafe) static var late = [pid_t: Int]()
  // Slow but successful replies, and how often this process was asked for its icons.
  nonisolated(unsafe) static var delay = [pid_t: UInt32]()
  nonisolated(unsafe) static var reads = [pid_t: Int]()
  nonisolated(unsafe) static var pressed = [pid_t]()
  static let bar: pid_t = 10_000_000, child: pid_t = 20_000_000

  static func pid(_ element: AXUIElement) -> pid_t {
    var pid: pid_t = 0
    AXUIElementGetPid(element, &pid)
    return pid
  }
  static func icon(_ element: AXUIElement) -> Icon? {
    let id = pid(element) - child
    guard id >= 0, let row = icons[id / 8], row.indices.contains(Int(id % 8)) else { return nil }
    return row[Int(id % 8)]
  }
}
func AXIsProcessTrusted() -> Bool { FakeAX.on || ApplicationServices.AXIsProcessTrusted() }
func CGPreflightScreenCaptureAccess() -> Bool {
  !FakeAX.on && CoreGraphics.CGPreflightScreenCaptureAccess()
}
func AXUIElementCopyAttributeValue(
  _ element: AXUIElement, _ key: CFString, _ value: UnsafeMutablePointer<CFTypeRef?>
) -> AXError {
  guard FakeAX.on else {
    return ApplicationServices.AXUIElementCopyAttributeValue(element, key, value)
  }
  let pid = FakeAX.pid(element)
  if let count = FakeAX.late[pid], count > 0 {
    FakeAX.late[pid] = count - 1
    return .cannotComplete
  }
  if key as String == kAXExtrasMenuBarAttribute, FakeAX.icons[pid]?.isEmpty == false {
    FakeAX.reads[pid, default: 0] += 1
    if let delay = FakeAX.delay[pid] { usleep(delay) }
    value.pointee = AXUIElementCreateApplication(FakeAX.bar + pid)
    return .success
  }
  if key as String == kAXChildrenAttribute, let row = FakeAX.icons[pid - FakeAX.bar] {
    value.pointee =
      row.indices.map {
        AXUIElementCreateApplication(FakeAX.child + (pid - FakeAX.bar) * 8 + pid_t($0))
      } as CFArray
    return .success
  }
  return .noValue
}
func AXUIElementCopyMultipleAttributeValues(
  _ element: AXUIElement, _ keys: CFArray, _ options: AXCopyMultipleAttributeOptions,
  _ values: UnsafeMutablePointer<CFArray?>
) -> AXError {
  guard FakeAX.on else {
    return ApplicationServices.AXUIElementCopyMultipleAttributeValues(
      element, keys, options, values)
  }
  guard let icon = FakeAX.icon(element) else { return .noValue }
  var point = icon.frame.origin, size = icon.frame.size
  values.pointee =
    [icon.label as CFString, AXValueCreate(.cgPoint, &point)!, AXValueCreate(.cgSize, &size)!]
    as CFArray
  return .success
}
func AXUIElementCopyActionNames(
  _ element: AXUIElement, _ names: UnsafeMutablePointer<CFArray?>
) -> AXError {
  guard FakeAX.on else { return ApplicationServices.AXUIElementCopyActionNames(element, names) }
  names.pointee = [kAXPressAction] as CFArray
  return .success
}
func AXUIElementPerformAction(_ element: AXUIElement, _ action: CFString) -> AXError {
  guard FakeAX.on else { return ApplicationServices.AXUIElementPerformAction(element, action) }
  FakeAX.pressed.append((FakeAX.pid(element) - FakeAX.child) / 8)
  return .success
}

// A small accessory app with its own bundle identifier and no status item. The
// doubles above supply its icon, so the user's menu bar never changes.
@MainActor final class Fixture {
  static let bundle = "org.example.barfold-fixture"
  private static var root: URL?
  private let process = Process()
  var pid: pid_t { process.processIdentifier }

  static func run() -> Never {
    let parent = getppid()
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
      if getppid() != parent { exit(0) }
    }
    app.run()
    exit(0)
  }
  init(_ folder: URL) async throws {
    let contents = folder.appendingPathComponent("Fixture.noindex/Fixture.app/Contents")
    let binary = contents.appendingPathComponent("MacOS/Fixture")
    if Self.root != folder {
      try FileManager.default.createDirectory(
        at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
      let info: [String: Any] = [
        "CFBundleIdentifier": Self.bundle, "CFBundleExecutable": "Fixture",
        "CFBundleName": "Fixture", "CFBundlePackageType": "APPL", "LSUIElement": true,
      ]
      try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
      try FileManager.default.copyItem(at: Bundle.main.executableURL!, to: binary)
      Self.root = folder
    }
    process.executableURL = binary
    process.arguments = ["--fixture"]
    try process.run()
    for _ in 0..<200 where !ready { try await Task.sleep(for: .milliseconds(25)) }
    precondition(ready, "夹具进程未启动")
  }
  private var ready: Bool {
    guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
    return app.bundleIdentifier == Self.bundle && ProcessInfoItem.process(app) != nil
  }
  func quit() {
    process.terminate()
    process.waitUntilExit()
  }
  var item: ProcessInfoItem { ProcessInfoItem(pid: pid, bundle: Self.bundle, name: "Fixture") }
  var iconID: String { Self.bundle + "#single" }
}

// Lay out windows that are never ordered in, from right to left like the system.
@MainActor final class FakeBar {
  final class StatusItem: NSStatusItem {
    let window: NSWindow, face: NSStatusBarButton
    var lengths: [CGFloat] = [16]
    var changed: (() -> Void)?
    init(_ window: NSWindow, _ face: NSStatusBarButton) {
      self.window = window
      self.face = face
      super.init()
    }
    override var button: NSStatusBarButton? { face }
    var name = ""
    override var autosaveName: NSStatusItem.AutosaveName! {
      get { name }
      set { name = newValue }
    }
    override var length: CGFloat {
      get { lengths.last ?? 16 }
      set {
        lengths.append(newValue)
        changed?()
      }
    }
  }
  let a = FakeBar.make(), b = FakeBar.make(), entry = FakeBar.make()
  let screen: NSScreen
  // Processes that own the icons in each zone, from left to right.
  var hidden = [pid_t](), folded = [pid_t](), pinned = [pid_t]()
  // Moves everything, as a neighbour that grows does.
  var shift: CGFloat = 0
  // The markers have no usable frame yet, as during a display change.
  var unreadable = false
  // A wide B pushes the entry off the screen.
  var crowded = false

  init(_ model: Coordinator, on screen: NSScreen) {
    self.screen = screen
    for item in [a, b, entry] { item.changed = { [weak self] in self?.arrange() } }
    for (item, name) in [(a, "A"), (b, "B"), (entry, "Entry")] { item.name = "BarFold." + name }
    model.a = a
    model.b = b
    model.entry = entry
    model.ax = true
  }
  private static func make() -> StatusItem {
    let frame = CGRect(x: 0, y: 0, width: 16, height: 24)
    let window = NSWindow(
      contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
    let face = NSStatusBarButton(frame: frame)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(face)
    return StatusItem(window, face)
  }
  func arrange() {
    let top = NSScreen.screens[0].frame.maxY - screen.frame.maxY
    var x = screen.frame.maxX - 200 - shift + (crowded && b.length > screen.frame.width ? 90_000 : 0)
    func place(_ pids: [pid_t]) {
      for pid in pids.reversed() {
        x -= 24
        FakeAX.icons[pid] = [.init(frame: CGRect(x: x, y: top, width: 24, height: 24))]
      }
    }
    func place(_ item: StatusItem) {
      x -= item.length
      item.face.frame = CGRect(x: 0, y: 0, width: item.length, height: unreadable ? 0 : 24)
      item.window.setFrame(
        CGRect(x: x, y: screen.frame.maxY - 24, width: item.length, height: 24), display: false)
    }
    place(pinned)
    place(entry)
    place(b)
    place(folded)
    place(a)
    place(hidden)
  }
}

@MainActor struct StateTests {
  // Drives the real scan, fold and activation paths. The layout file and the
  // preferences must resolve inside a temporary home folder.
  static func run(_ root: URL) async throws {
    guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
      URL.applicationSupportDirectory.pathComponents.contains(
        URL(fileURLWithPath: home).lastPathComponent)
    else {
      preconditionFailure("请通过 Tests/runtime.sh 运行，避免写入真实布局")
    }
    guard NSMenu.menuBarVisible(), let screen = NSScreen.screens.first else {
      preconditionFailure("状态测试需要可见的主屏菜单栏")
    }
    let domain = UserDefaults.argumentDomain
    let saved = UserDefaults.standard.volatileDomain(forName: domain)
    FakeAX.on = true
    defer {
      FakeAX.on = false
      use(saved)
    }
    versionAdvice()
    aggregate()
    try await slowReplies(root, screen)
    openPanels(screen)
    try await foldIntent(root, screen)
    try await displayNotices(root, screen)
    try await otherDisplays(root)
    try await crowdedEntry(root, screen)
    try await lateIcons(root, screen)
    try await manualMoves(root, screen)
    try await newIcons(root, screen)
    try await appearance(root, screen)
  }
  private static func use(_ values: [String: Any]) {
    UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
  }
  private static func aggregate(_ positions: [String: Double] = [:]) {
    var values: [String: Any] = ["normal": false, "keepStrip": false, "autoRehide": true]
    for (name, offset) in positions { values["NSStatusItem Preferred Position BarFold." + name] = offset }
    use(values)
  }
  private static func ordinary() { use(["normal": true, "keepStrip": false]) }
  @discardableResult
  private static func wait(
    _ seconds: Double = 5, until condition: () -> Bool
  ) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() && ContinuousClock.now < end {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }

  private static func versionAdvice() {
    let settings = "请在系统设置 → 菜单栏中允许显示 BarFold。"
    for major in [26, 27] { precondition(Coordinator.entryAdvice(settings, major: major) == settings) }
    for major in [13, 14, 15] {
      let text = Coordinator.entryAdvice(settings, major: major)
      precondition(!text.contains("系统设置") && text.contains("BarFold"), "旧系统没有菜单栏开关")
    }
    print("PASS · 入口不可见的指引按系统版本区分")
  }

  private static func slowReplies(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    // The first automatic scan meets a busy app, and drops it for now.
    FakeAX.late[app.pid] = 1
    model.rescanSoon(close: true)
    let folded = await wait { model.state == .closed }
    precondition(folded && model.items.isEmpty)
    model.refreshIcons()
    let refreshed = await wait { model.state == .closed && model.items.map(\.pid) == [app.pid] }
    precondition(refreshed, "手动刷新仍跳过刚才超时的应用")

    // One late reply right after the click must not use up all five attempts.
    model.reveal()
    precondition(model.state == .floating && model.strip.items.map(\.pid) == [app.pid])
    FakeAX.pressed = []
    FakeAX.late[app.pid] = 1
    model.activate(model.strip.items[0])
    let pressed = await wait { !FakeAX.pressed.isEmpty }
    precondition(pressed && FakeAX.pressed == [app.pid] && model.message.isEmpty, "一次超时后点击失效")
    model.expand()

    // The app shows its icon only after a scan has remembered it as empty.
    FakeAX.icons[app.pid] = nil
    bar.folded = []
    model.items = []
    model.rescanSoon(close: true)
    await wait { model.state == .closed }
    precondition(model.items.isEmpty)
    bar.folded = [app.pid]
    bar.arrange()
    model.refreshIcons()
    let appeared = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(appeared, "手动刷新仍跳过刚才没有图标的应用")
    model.expand()
    print("PASS · 一次超时后仍可点击图标，手动刷新重新读取超时和刚才没有图标的应用")
  }

  private static func openPanels(_ screen: NSScreen) {
    ordinary()
    defer { aggregate() }
    let model = Coordinator()
    model.state = .normal
    func click(_ point: CGPoint) {
      // CGEvent uses a top-left origin. The event is never posted.
      let event = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown,
        mouseCursorPosition: CGPoint(x: point.x, y: screen.frame.maxY - point.y),
        mouseButton: .left)!
      model.observeClick(NSEvent(cgEvent: event)!)
    }
    click(CGPoint(x: 900, y: screen.frame.maxY - 200))
    precondition(!model.monitorPopup && model.clickedX == nil)
    click(CGPoint(x: 900, y: screen.frame.maxY - 5))
    precondition(model.monitorPopup && model.clickedX == 900)
    click(CGPoint(x: 840, y: screen.frame.maxY - 200))
    precondition(model.monitorPopup && model.clickedX == 900, "在面板内点击后不再检查面板")
    model.cancelJobs()
    precondition(!model.monitorPopup && model.clickedX == nil && model.windowsBefore == nil)
    model.state = .expanded
    print("PASS · 普通模式在弹出面板内点击后继续检查，收起时清除记录")
  }

  private static func foldIntent(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer {
      FakeAX.delay = [:]
      app.quit()
    }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready)
    enum Recovery { case moved, notice, user }
    model.timer = Timer(timeInterval: 1, repeats: true) { _ in }
    for (recovery, remembered) in [(Recovery.moved, false), (.notice, true), (.user, false)] {
      // With saved positions the scan starts, and only then misses the markers.
      let positions = ["A": 700.0, "B": 500, "Entry": 300]
      aggregate(remembered ? positions : [:])
      bar.unreadable = true
      bar.arrange()
      model.screenChanged()
      let gaveUp = await wait { !model.foldAfterScan }
      precondition(gaveUp && model.state == .expanded && model.foldWhenSettled, "放弃扫描时丢掉收起请求")
      if recovery == .user { model.expand() }
      bar.unreadable = false
      bar.arrange()
      if recovery == .moved {
        model.perform(NSSelectorFromString("entryMoved"))
        await wait(1) { model.foldAfterScan }
      } else {
        model.screenChanged()
      }
      precondition(
        model.foldAfterScan == (recovery != .user), "收起请求应保留到恢复，用户展开后作废")
      if recovery == .user { break }
      let folded = await wait { model.state == .closed }
      precondition(folded && model.items.map(\.pid) == [app.pid])
    }
    model.timer = nil
    // A network meter to the right moves the markers during every scan.
    model.expand()
    let saved = model.layout
    FakeAX.delay[app.pid] = 80_000
    let jitter = Task {
      while !Task.isCancelled {
        bar.shift += 3
        bar.arrange()
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
    model.rescanSoon(close: true)
    let folded = await wait { model.state == .closed }
    jitter.cancel()
    precondition(folded, "常驻图标宽度持续变化时无法收起")
    precondition(model.items.map(\.pid) == [app.pid] && model.layout == saved && !model.layoutReady)
    precondition(model.layout.strip(model.items).map(\.pid) == [app.pid])
    model.expand()
    print("PASS · 标记暂时不可读时保留收起请求，图标宽度持续变化时按已存分组收起")
  }

  private static func displayNotices(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    var shape = Coordinator.DisplayShape(
      id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 1, notch: 0)
    model.displayShapes = { [shape] }
    model.displaySettle = 0.2
    let notice = Notification(name: NSApplication.didChangeScreenParametersNotification)
    let wake = Notification(name: NSWorkspace.didWakeNotification)
    func settle() async {
      let folded = await wait { model.state == .closed && !model.items.isEmpty }
      precondition(folded)
      try? await Task.sleep(for: .milliseconds(250))
    }
    model.screenChanged()
    precondition(model.state == .expanded)
    model.rescanSoon(close: true)
    await settle()
    // Same displays: neither the fold, an open strip nor an open menu is disturbed.
    let widths = bar.b.lengths.count
    for state in [Coordinator.State.closed, .floating, .interacting] {
      model.state = state
      for _ in 0..<3 { model.screenChanged(notice) }
      precondition(model.state == state && !model.items.isEmpty && !model.foldAfterScan, "屏幕未变却重新展开")
    }
    precondition(bar.b.lengths.count == widths)
    model.state = .closed
    let changes: [(inout Coordinator.DisplayShape) -> Void] = [
      { $0.frame.size.width = 2560 }, { $0.scale = 2 }, { $0.notch = 32 },
      { $0.frame.origin.x = -1728 }, { $0.id = 2 },
    ]
    for change in changes {
      change(&shape)
      model.screenChanged(notice)
      precondition(model.state == .expanded && model.foldAfterScan, "真实换屏没有重新识别")
      // The rest of the burst belongs to the same change.
      model.screenChanged(notice)
      precondition(model.foldAfterScan)
      await settle()
    }
    for note in [wake, nil] {
      model.screenChanged(note)
      precondition(model.state == .expanded && model.foldAfterScan, "唤醒或解锁没有重新识别")
      await settle()
      model.displaySettle = 60
      model.screenChanged(notice)
      precondition(model.state == .expanded && model.foldAfterScan, "唤醒后的后续通知被忽略")
      await settle()
      model.displaySettle = 0.2
    }
    model.lockScreen()
    model.screenChanged(notice)
    precondition(model.changedWhileLocked && model.state == .closed)
    model.unlockDelay = .milliseconds(20)
    model.unlockScreen()
    let refolded = await wait { model.state == .expanded }
    precondition(refolded)
    await settle()
    model.expand()
    print("PASS · 屏幕未变的通知不打断收起、浮条和菜单，换屏、缩放、唤醒和解锁仍重新识别")
  }

  private static func otherDisplays(_ root: URL) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    for screen in NSScreen.screens {
      let model = Coordinator()
      let bar = FakeBar(model, on: screen)
      bar.folded = [app.pid]
      bar.arrange()
      model.rescanSoon(close: true)
      let ready = await wait { model.state == .closed && !model.items.isEmpty }
      precondition(ready)
      model.reveal()
      FakeAX.pressed = []
      FakeAX.reads = [:]
      model.activate(model.strip.items[0])
      let pressed = await wait { !FakeAX.pressed.isEmpty }
      // One read finds the unfolded icon, and the press resolves it once more.
      precondition(pressed && FakeAX.reads[app.pid] == 2, "已展开的图标仍重复等待")
      model.expand()
    }
    print("PASS · \(NSScreen.screens.count) 个显示器上图标展开后立即点击，不重复等待")
  }

  private static func crowdedEntry(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready)
    model.reveal()
    bar.crowded = true
    bar.arrange()
    let widths = bar.a.lengths.count
    model.verifyEntry()
    let shortened = await wait { bar.b.length < screen.frame.width }
    try? await Task.sleep(for: .milliseconds(400))
    precondition(
      shortened && bar.b.length > 16 && bar.a.lengths.count == widths
        && model.state == .floating && !model.entryObstructed, "浮条打开时没有缩短 B 让入口恢复")
    // Nothing is wide while expanded, so a lost entry must not widen A.
    model.expand()
    bar.crowded = false
    bar.arrange()
    print("PASS · 浮条打开时入口被挤出，缩短 B 后恢复，不误改 A")
  }

  private static func start(
    _ screen: NSScreen, rules: [(Fixture, Zone)] = []
  ) -> (Coordinator, FakeBar) {
    FakeAX.icons = [:]
    let model = Coordinator()
    // A rule of an app that is not running, so the layout is not a first run.
    model.layout.rules = [Rule(id: "org.example.other#single", name: "Other", zone: .pinned)]
    model.layout.rules += rules.map { Rule(id: $0.0.iconID, name: "Fixture", zone: $0.1) }
    model.presentHint = { _ in { _ in preconditionFailure("不应出现新图标提示") } }
    return (model, FakeBar(model, on: screen))
  }
  private static func rule(_ model: Coordinator, _ app: Fixture) -> Rule? {
    model.layout.rules.first { $0.id == app.iconID }
  }

  private static func lateIcons(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    // Already running, but its icon follows a second after the first scan.
    for zone in [Zone.folded, .pinned] {
      let (model, bar) = start(screen, rules: [(app, zone)])
      bar.arrange()
      model.rescanSoon(close: true)
      let folded = await wait { model.state == .closed }
      precondition(folded && model.items.isEmpty)
      bar.folded = [app.pid]
      bar.arrange()
      let appeared = await wait { !model.items.isEmpty }
      precondition(appeared, "同时启动的应用稍后出现的图标没有被识别")
      precondition(rule(model, app)?.zone == zone && model.layout.strip(model.items).count == 1)
      // Nobody saw this app launch. Offer the icon, but never drag it.
      precondition(rule(model, app)?.displacedTo == (zone == .pinned ? .folded : nil))
      precondition(model.pendingPins.isEmpty && model.pinJob == nil, "未观察到启动却准备拖动图标")
      model.expand()
    }
    // Shown long after launch: found when the strip opens, at most once a minute.
    let (model, bar) = start(screen, rules: [(app, .folded)])
    bar.arrange()
    model.rescanSoon(close: true)
    let folded = await wait { model.state == .closed }
    precondition(folded)
    let late = try await Fixture(root)
    defer { late.quit() }
    model.stopMembership(clear: true)
    bar.folded = [late.pid]
    bar.arrange()
    FakeAX.reads = [:]
    model.reveal()
    try? await Task.sleep(for: .milliseconds(500))
    precondition(FakeAX.reads[late.pid] == nil && model.items.isEmpty, "一分钟内重复扫描")
    model.collapse()
    model.lookInterval = 0
    model.reveal()
    let found = await wait { model.strip.items.map(\.pid) == [late.pid] }
    precondition(found && model.state == .floating, "打开浮条时没有补上新出现的图标")
    precondition(model.pendingPins.isEmpty)
    // An unstable scan lists the icon without learning its group.
    model.collapse()
    model.layout.rules.removeAll { $0.id == late.iconID }
    model.reveal()
    let learned = await wait { model.strip.items.map(\.pid) == [late.pid] }
    precondition(learned && model.items.count == 1, "没有分组记录的图标不会补进浮条")
    model.expand()
    print("PASS · 登录时晚出现的图标会补查，打开浮条时节流核对一次，均不拖动图标")
  }

  private static func manualMoves(_ root: URL, _ screen: NSScreen) async throws {
    ordinary()
    defer { aggregate() }
    let app = try await Fixture(root)
    defer { app.quit() }
    for wakes in [false, true] {
      let (model, bar) = start(screen, rules: [(app, .pinned)])
      bar.pinned = [app.pid]
      bar.arrange()
      model.rescanSoon(close: true)
      let remembered = await wait { model.pinsRemembered }
      precondition(remembered && model.state == .closed && model.lastSeen.map(\.pid) == [app.pid])
      FakeAX.reads = [:]
      for _ in 0..<2 {
        model.reveal()
        model.collapse()
      }
      try? await Task.sleep(for: .milliseconds(900))
      precondition(FakeAX.reads.isEmpty, "普通开合重复扫描全机")
      if wakes {
        model.screenChanged()
        let folded = await wait { model.state == .closed }
        precondition(folded)
      }
      model.expand()
      bar.pinned = []
      bar.folded = [app.pid]
      bar.arrange()
      model.rescanSoon()
      let scanned = await wait { !model.items.isEmpty && !model.busy }
      precondition(scanned)
      precondition(
        rule(model, app)?.zone == .folded && rule(model, app)?.displacedTo == nil
          && model.layout.pinIDs(for: Fixture.bundle).isEmpty, "手动移入收纳区仍被当作常驻")
      model.expand()
    }
    // The icon had already drifted when BarFold started. Keep the saved pin.
    let (drifted, driftedBar) = start(screen, rules: [(app, .pinned)])
    driftedBar.folded = [app.pid]
    driftedBar.arrange()
    drifted.rescanSoon(close: true)
    await wait { drifted.pinsRemembered }
    drifted.expand()
    drifted.rescanSoon()
    await wait { !drifted.items.isEmpty && !drifted.busy }
    precondition(rule(drifted, app)?.zone == .pinned && rule(drifted, app)?.displacedTo == .folded)
    drifted.expand()

    // A relaunch in either mode keeps the pin and may restore it.
    for normal in [true, false] {
      if normal { ordinary() } else { aggregate() }
      let old = try await Fixture(root)
      let (model, bar) = start(screen, rules: [(old, .pinned)])
      bar.pinned = [old.pid]
      bar.arrange()
      model.rescanSoon(close: true)
      await wait { model.state == .closed && (normal ? model.pinsRemembered : !model.items.isEmpty) }
      old.quit()
      let relaunched = try await Fixture(root)
      defer { relaunched.quit() }
      bar.pinned = []
      bar.hidden = [relaunched.pid]
      FakeAX.icons = [:]
      bar.arrange()
      model.items.removeAll { $0.pid == old.pid }
      model.appListChanged(NSRunningApplication(processIdentifier: relaunched.pid)!, quitting: false)
      let displaced = await wait { rule(model, relaunched)?.displacedTo == .hidden }
      precondition(displaced && rule(model, relaunched)?.zone == .pinned, "应用重启后丢失常驻设置")
      precondition(model.pendingPins[relaunched.iconID]?.pid == relaunched.pid)
      model.stopMembership(clear: true)
      model.expand()
    }
    print("PASS · 手动移动后以新分组为准，启动前的错位和应用重启仍保留常驻，普通开合不扫描全机")
  }

  private static func newIcons(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    for normal in [false, true] {
      if normal { ordinary() } else { aggregate() }
      defer { aggregate() }
      let (model, bar) = start(screen)
      var hints = [String]()
      model.presentHint = { _ in { hints.append($0) } }
      bar.arrange()
      model.rescanSoon(close: true)
      let ready = await wait { model.state == .closed }
      precondition(ready)
      model.stopMembership(clear: true)
      bar.hidden = [app.pid]
      bar.arrange()
      FakeAX.reads = [:]
      model.appListChanged(NSRunningApplication(processIdentifier: app.pid)!, quitting: false)
      let announced = await wait { !hints.isEmpty }
      precondition(announced && hints.count == 1 && hints[0].contains("Fixture"), "新图标被静默隐藏")
      // The first sample of a launch can be a passing position.
      precondition(FakeAX.reads[app.pid] == 2 && model.pendingApps.isEmpty)
      precondition(rule(model, app)?.zone == .hidden && model.pendingPins.isEmpty)
      let saved = model.layout.persisted.rules.first { $0.id == app.iconID }
      precondition(saved?.isNew == false && saved?.zone == .hidden)
      if !normal {
        // The strip offers it, and opening it unfolds the zone where it really is.
        precondition(model.layout.strip(model.items).map(\.pid) == [app.pid])
        model.reveal()
        FakeAX.pressed = []
        model.activate(model.strip.items[0])
        let pressed = await wait { !FakeAX.pressed.isEmpty }
        precondition(pressed && bar.a.length == 16 && bar.b.length == 16)
        // Seeing it in the layout page settles the matter.
        model.expand()
        model.layoutSession = true
        model.leaveLayout()
        precondition(model.layout.strip(model.items).isEmpty && rule(model, app)?.zone == .hidden)
      }
      model.expand()
      try? await Task.sleep(for: .milliseconds(50))
      precondition(hints.count == 1)
    }
    var first = Layout()
    precondition(!first.isUnknown(Fixture.bundle))
    first.rules = [Rule(id: Fixture.bundle + "#single", name: "Fixture", zone: .hidden)]
    precondition(!first.isUnknown(Fixture.bundle) && first.isUnknown("org.example.other"))
    precondition(!first.isUnknown("com.apple.TextEdit"))
    print("PASS · 新图标提示一次并出现在浮条，看过布局页后按分组隐藏，不写入文件也不拖动")
  }

  private static func appearance(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    let (model, bar) = start(screen, rules: [(app, .folded)])
    bar.folded = [app.pid]
    bar.arrange()
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready)
    let item = model.items[0]
    let old = NSImage(size: NSSize(width: 18, height: 18))
    model.renewDelay = .milliseconds(50)
    model.images = [item.id: old, "pinned": old]
    model.themeChanged()
    precondition(model.images[item.id] === old, "切换外观后清空了无法重新采集的快照")
    precondition(model.staleImages == [item.id, "pinned"])
    model.images["pinned"] = NSImage(size: NSSize(width: 18, height: 18))
    precondition(model.staleImages == [item.id])
    model.dropStaleImages([item], renewed: [item.id])
    precondition(model.images[item.id] === old && model.staleImages.isEmpty)
    model.themeChanged()
    model.dropStaleImages([item], renewed: [])
    precondition(model.images[item.id] == nil && model.images["pinned"] != nil)

    model.images = [item.id: old]
    model.lockScreen()
    model.themeChanged()
    precondition(model.changedWhileLocked && model.state == .closed)
    model.unlockDelay = .milliseconds(20)
    model.unlockScreen()
    let refolded = await wait { model.state == .expanded }
    precondition(refolded)
    await wait { model.state == .closed && !model.items.isEmpty }

    // Only macOS 26 needs to unfold for new snapshots, and only once when idle.
    model.images = [item.id: old]
    model.capture = true
    let widths = bar.b.lengths.count
    model.themeChanged()
    try? await Task.sleep(for: .milliseconds(20))
    precondition(model.state == .closed && bar.b.lengths.count == widths)
    model.assumeIdle = true
    if #available(macOS 26, *) {
      let unfolded = await wait { bar.b.lengths.count > widths }
      let folded = await wait { model.state == .closed && model.foldAfterScan == false }
      precondition(unfolded && folded, "空闲时没有重新采集快照")
    } else {
      try? await Task.sleep(for: .milliseconds(300))
      precondition(bar.b.lengths.count == widths)
    }
    model.expand()
    print("PASS · 切换外观后保留旧快照直到替换，取不到时再用应用图标，空闲时补采一次")
  }
}
