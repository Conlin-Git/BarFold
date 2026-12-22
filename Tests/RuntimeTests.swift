import AppKit
import Sparkle
import SwiftUI

// Runs in a standalone executable with its own preferences domain. No real
// status items or global shortcuts are installed. No screen capture is used.
@main @MainActor struct RuntimeTests {
  static func main() async throws {
    if CommandLine.arguments.contains("--fixture") { Fixture.run() }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    if CommandLine.arguments.contains("--hosted") {
      try await HostedTests.run()
      return
    }
    if CommandLine.arguments.contains("--features") {
      try await FeatureTests.run(root)
      return
    }
    try iconImport(root)
    await transitions()
    modeAndAccess()
    modeButtons()
    await StripTests.run()
    try await StateTests.run(root)
    try await FeatureTests.run(root)
    try await HostedTests.run()
    await settings(rounds: CommandLine.arguments.contains("--stress") ? 50 : 4)
    try await updates(root)
  }

  private static func iconImport(_ root: URL) throws {
    let input = root.appendingPathComponent("source.png")
    let output = root.appendingPathComponent("icon.png")
    func write(_ color: NSColor?) throws {
      let context = CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8,
        bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      if let color {
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 12, y: 12, width: 64, height: 64))
      }
      let image = NSBitmapImageRep(cgImage: context.makeImage()!)
      try image.representation(using: .png, properties: [:])!.write(to: input)
      try StatusIcon.importIcon(from: input, to: output)
    }
    for color in [NSColor.black, .red] {
      try write(color)
      let image = NSBitmapImageRep(data: try Data(contentsOf: output))!
      let template = try StatusIcon.isTemplate(image)
      precondition(image.pixelsWide == 64 && image.pixelsHigh == 48 && template == (color == .black))
    }
    let before = try Data(contentsOf: output)
    do {
      try write(nil)
      preconditionFailure("透明图片覆盖了图标")
    } catch StatusIcon.ImportError.invisible {}
    try Data("invalid".utf8).write(to: input)
    do {
      try StatusIcon.importIcon(from: input, to: output)
      preconditionFailure("损坏图片覆盖了图标")
    } catch is CocoaError {}
    let after = try Data(contentsOf: output)
    precondition(before == after && StatusIcon.image("transparent") != nil)
    print("PASS · 自定义图标缩放、透明模板、彩色原图，拒绝完全透明与损坏文件并保留旧图")
  }

  private static func transitions() async {
    let model = Coordinator()
    guard model.supported else { return }
    model.ax = true
    model.state = .paused
    model.screenChanged()
    model.refreshIcons()
    model.rescanSoon()
    precondition(!model.busy && model.state == .paused && model.rescanJob == nil)
    for state in [Coordinator.State.normal, .floating, .closed, .interacting, .expanded] {
      model.state = state
      model.suspend()
      model.suspend()
      for _ in 0..<10 {
        model.screenChanged()
        precondition(model.state == .expanded && model.foldAfterScan == (state != .expanded))
      }
      model.expand()
      precondition(!model.foldAfterScan && !model.busy && !model.foldedBeforeSleep)
    }
    model.unlockDelay = .milliseconds(20)
    for state in [Coordinator.State.normal, .floating, .closed, .interacting] {
      // Locking leaves the folded bar untouched, whatever the lock screen posts.
      model.state = state
      model.lockScreen()
      for _ in 0..<5 { model.screenChanged() }
      model.suspend()
      precondition(model.state == state && !model.foldAfterScan && model.changedWhileLocked)
      model.unlockScreen()
      precondition(!model.screenLocked && model.state == state && model.unlockJob != nil)
      try? await Task.sleep(for: .milliseconds(60))
      precondition(model.state == .expanded && model.foldAfterScan && model.unlockJob == nil)
      model.screenChanged()
      precondition(model.foldAfterScan)
      model.expand()
    }
    model.state = .floating
    let capture = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
    model.snapshotJob = capture
    model.lockScreen()
    model.spaceChanged()
    precondition(capture.isCancelled && model.snapshotJob == nil && !model.changedWhileLocked)
    model.unlockScreen()
    model.spaceChanged()
    precondition(model.state == .floating && model.unlockJob == nil)
    // Nothing happened while locked: unlock keeps the bar as it is.
    model.state = .closed
    model.lockScreen()
    model.unlockScreen()
    precondition(model.state == .closed && model.unlockJob == nil)
    // A fold lost to some other path while locked is restored after unlock.
    model.lockScreen()
    model.state = .expanded
    model.unlockScreen()
    try? await Task.sleep(for: .milliseconds(60))
    precondition(model.foldAfterScan)
    // Relocking before the delayed fold cancels it.
    model.expand()
    model.state = .closed
    model.lockScreen()
    model.screenChanged()
    model.unlockScreen()
    model.lockScreen()
    try? await Task.sleep(for: .milliseconds(60))
    precondition(model.state == .closed && model.screenLocked && model.unlockJob == nil)
    model.unlockScreen()
    try? await Task.sleep(for: .milliseconds(60))
    precondition(model.foldAfterScan)
    model.expand()
    print("PASS · 锁屏时不展开，锁屏期间的事件延到解锁后统一收起")
    try? await Task.sleep(for: .milliseconds(350))
    precondition(model.state == .expanded && !model.busy && model.message.isEmpty)
    print("PASS · 暂停时不启动扫描，休眠及连续屏幕变化保留折叠状态，手动展开取消待办")
    // Keep test preferences in the registration domain of this executable.
    model.defaults.register(defaults: ["normal": false, "keepStrip": true])
    model.performToolbarAction(.preview)
    precondition(model.foldAfterScan && model.items.isEmpty)
    model.expand()
    model.state = .floating
    model.testEntry()
    precondition(model.state == .closed && model.persistent)
    print("PASS · 首次预览等候识别，隐藏预览保留锁定偏好")
    for sample in [false, nil, false, true, false] {
      model.observeEntryVisibility(sample)
      precondition(!model.entryObstructed && model.state == .closed)
    }
    model.observeEntryVisibility(false)
    precondition(model.entryObstructed && model.state == .expanded && !model.message.isEmpty)
    model.performToolbarAction(.toggleAll)
    model.collapse()
    precondition(!model.foldAfterScan && model.state == .expanded)
    model.observeEntryVisibility(nil)
    precondition(model.entryObstructed)
    model.observeEntryVisibility(true)
    precondition(!model.entryObstructed && model.message.isEmpty && !model.foldAfterScan)
    precondition(model.state == .expanded && model.rescanJob != nil)
    model.expand()
    print("PASS · 瞬时变化不触发保护，连续不可见时展开，位置恢复后重查布局")
  }

  private static func modeAndAccess() {
    let model = Coordinator()
    guard model.supported else { return }
    let prefs = model.defaults
    let domain = UserDefaults.argumentDomain
    let saved = prefs.volatileDomain(forName: domain)
    func configure(normal: Bool, menu: Bool = false) {
      prefs.removeVolatileDomain(forName: domain)
      prefs.setVolatileDomain([
        "normal": normal, "normalLeftMenu": menu, "keepStrip": true,
        "trigger": BarTrigger.hover.rawValue, "symbol": "macwindow",
      ], forName: domain)
    }
    // An unscheduled timer enables the same live transitions as after launch.
    model.timer = Timer(timeInterval: 0.05, repeats: true) { _ in }
    defer {
      model.expand()
      model.timer?.invalidate()
      prefs.removeVolatileDomain(forName: domain)
      prefs.setVolatileDomain(saved, forName: domain)
    }
    configure(normal: false)
    model.updateSymbol()
    model.rescanSoon(close: true)
    precondition(!model.ordinary && model.aggregationPending && !model.persistent)
    precondition(model.entrySymbol == "macwindow" && model.managementStatus.contains("等待授权"))
    precondition(model.entryActionMask == [.leftMouseDown, .rightMouseUp])
    model.symbolName = "transparent"
    precondition(model.entrySymbol == "macwindow")
    model.performToolbarAction(.preview)
    model.performToolbarAction(.toggleAll)
    model.collapse()
    model.useShortcut("global")
    model.suspend()
    model.screenChanged()
    model.screenChanged()
    precondition(model.state == .expanded && !model.busy && !model.foldAfterScan)
    precondition(model.rescanJob == nil && !model.queueRevealDuringScan())
    model.applyPermissions(trusted: true, captureAllowed: false)
    precondition(!model.ordinary && !model.aggregationPending && model.persistent)
    precondition(model.entrySymbol == "macwindow" && model.foldAfterScan && model.rescanJob != nil)
    let initialJob = model.rescanJob
    model.snapshotJob = Task { try? await Task.sleep(for: .seconds(1)) }
    precondition(model.queueRevealDuringScan() && model.pendingReveal == .entry)
    precondition(model.rescanJob == initialJob && initialJob?.isCancelled == false)
    precondition(model.snapshotJob?.isCancelled == true)
    precondition(model.queueRevealDuringScan() && model.pendingReveal == nil)
    model.busy = true
    model.useShortcut("global")
    precondition(model.pendingReveal == .shortcut && model.rescanJob == initialJob)
    model.refreshIcons()
    precondition(model.pendingReveal == .shortcut && model.foldAfterScan)
    model.cancelQueuedEntry()
    precondition(model.pendingReveal == nil)
    print("PASS · 聚合待授权保留入口和原图标，唤醒后补授权自动识别，扫描中单击、双击、热键和刷新")

    for state in [Coordinator.State.closed, .floating, .interacting, .expanded, .paused] {
      model.expand()
      model.state = state
      model.images = ["fixture": NSImage(size: NSSize(width: 18, height: 18))]
      model.applyPermissions(trusted: false, captureAllowed: false)
      precondition(model.aggregationPending && model.images.isEmpty && !model.foldAfterScan)
      precondition(model.state == (state == .paused ? .paused : .expanded))
      model.applyPermissions(trusted: true, captureAllowed: false)
      precondition(model.foldAfterScan == (state != .paused && state != .expanded))
    }
    model.state = .floating
    model.applyPermissions(trusted: true, captureAllowed: true)
    precondition(model.snapshotJob != nil && model.state == .floating)
    model.applyPermissions(trusted: true, captureAllowed: false)
    precondition(model.snapshotJob?.isCancelled == true && model.state == .floating)
    model.expand()
    print("PASS · 撤权后恢复折叠意图，保留主动展开和暂停，补授录屏后重启浮条取图")

    configure(normal: true)
    model.applyPermissions(trusted: false, captureAllowed: false)
    precondition(model.ordinary && !model.aggregationPending && !model.persistent)
    for state in [Coordinator.State.closed, .normal] {
      model.state = state
      precondition(model.entrySymbol == (state == .normal ? "chevron.right" : "chevron.left"))
      precondition(model.entryActionMask == [.leftMouseDown, .rightMouseUp])
    }
    configure(normal: true, menu: true)
    precondition(model.entryActionMask == [.leftMouseUp, .rightMouseUp])
    print("PASS · 普通模式无需授权，展开和收起均在鼠标按下响应，左键菜单和右键菜单保留松开触发")
  }

  private static func modeButtons() {
    let model = Coordinator()
    guard model.supported else { return }
    let prefs = model.defaults
    // The test executable has its own preferences domain. Remove its value
    // before the next test uses the registration domain.
    precondition(Bundle.main.bundleIdentifier != "com.conlin.BarFold")
    prefs.set(false, forKey: "normal")
    defer {
      model.expand()
      prefs.removeObject(forKey: "normal")
    }
    let host = NSHostingView(rootView: Preferences(model: model))
    host.frame = NSRect(x: 0, y: 0, width: 860, height: 660)
    host.layoutSubtreeIfNeeded()
    func radio(_ title: String, in view: NSView) -> NSButton? {
      if let button = view as? NSButton, button.title == title { return button }
      for child in view.subviews {
        if let match = radio(title, in: child) { return match }
      }
      return nil
    }
    for normal in [true, false, false, true, false] {
      let button = radio(normal ? "普通模式" : "聚合模式", in: host)!
      precondition(button.sendAction(button.action, to: button.target))
      precondition(model.ordinary == normal && model.foldAfterScan == (normal || model.ax))
      precondition(model.entrySymbol == (normal ? "chevron.right" : "macwindow"))
    }
    print("PASS · 设置页原生单选按钮连续切换、重复选择和即时生效")
  }

  private struct WeakView {
    weak var view: NSView?
  }
  private static func settings(rounds: Int) async {
    let model = Coordinator()
    var refs = [WeakView]()
    func buttons(_ view: NSView) -> [NSButton] {
      if let button = view as? NSButton { return [button] }
      return view.subviews.flatMap { buttons($0) }
    }
    for round in 0..<rounds {
      let normal = (round / 2).isMultiple(of: 2)
      model.ax = round.isMultiple(of: 2)
      model.capture = !normal
      let trigger = BarTrigger.allCases[round % BarTrigger.allCases.count]
      UserDefaults.standard.register(defaults: [
        "delay": [Double.nan, .infinity, -1, 15, 60][round % 5],
        "normal": normal, "autoRehide": !model.ax, "trigger": trigger.rawValue,
      ])
      precondition(model.autoRehide == !model.ax)
      for page in 0...5 {
        autoreleasepool {
          model.page = page
          let host = NSHostingView(rootView: Preferences(model: model))
          host.frame = NSRect(x: 0, y: 0, width: 860, height: 660)
          if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
          host.sizingOptions = []
          host.layoutSubtreeIfNeeded()
          if page == 0 {
            let modes = buttons(host).filter { ["聚合模式", "普通模式"].contains($0.title) }
            precondition(modes.count == 2)
            precondition(modes.filter { $0.state == .on }.map(\.title) == [normal ? "普通模式" : "聚合模式"])
            precondition(model.ordinary == normal && model.aggregationPending == (!normal && !model.ax))
            let radios = buttons(host).filter { BarTrigger(rawValue: $0.title) != nil }
            precondition(radios.count == 3 && radios.allSatisfy { $0.isEnabled == !normal })
            precondition(radios.filter { $0.state == .on }.map(\.title) == [trigger.rawValue])
          }
          refs.append(WeakView(view: host))
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
    for topic in [LearningTopic.basics, .faq, .permissions] {
      let sheet = NSHostingView(rootView: LearningSheet(topic: topic, hub: model.shortcuts))
      precondition(sheet.fittingSize.height < 640)
    }
    try? await Task.sleep(for: .milliseconds(150))
    precondition(refs.allSatisfy { $0.view == nil })
    print("PASS · 三种触发互斥、普通模式置灰、教程尺寸、全部 \(refs.count) 个设置宿主释放")
  }

  private static func updates(_ root: URL) async throws {
    let service = UpdateService()
    let mayCheck = #selector(SPUUpdaterDelegate.updater(_:mayPerform:))
    let mayProceed = #selector(SPUUpdaterDelegate.updater(_:shouldProceedWithUpdate:updateCheck:))
    precondition(service.responds(to: mayCheck) && service.responds(to: mayProceed))
    precondition(UpdateSource.selected(nil, directoryOverride: nil) == .github)
    precondition(UpdateSource.selected("local", directoryOverride: nil) == .local)
    precondition(UpdateSource.selected("github", directoryOverride: root) == .local)
    let repository = "https://github.com/example/BarFold/releases"
    let remote = UpdateSource.githubFeed(repository + "/latest/download/appcast.xml")
    precondition(remote != nil)
    precondition(UpdateSource.githubFeed("http://github.com/example/BarFold/releases/latest/download/appcast.xml") == nil)
    precondition(UpdateSource.githubFeed("https://github.com@invalid.example/example/BarFold/releases/latest/download/appcast.xml") == nil)
    let zip = URL(string: repository + "/download/v1.2.9/BarFold-1.2.9.zip")
    let delta = URL(string: repository + "/download/v1.2.9/BarFold-1.2.9-from-1.2.8.delta")
    let unrelated = URL(string: "https://github.com/other/BarFold/releases/download/v1.2.9/BarFold-1.2.9.zip")
    precondition(UpdateSource.github.accepts(zip, from: remote))
    precondition(UpdateSource.github.accepts(delta, from: remote))
    precondition(!UpdateSource.github.accepts(unrelated, from: remote))
    let feed = try FolderFeed(root)
    defer { withExtendedLifetime(feed) {} }
    let (urls, handler) = AsyncStream<String?>.makeStream()
    feed.start { url in
      handler.yield(url)
      handler.finish()
    }
    let timeout = Task {
      try await Task.sleep(for: .seconds(8))
      handler.finish()
    }
    var iterator = urls.makeAsyncIterator()
    guard let value = await iterator.next(), let value, let base = URL(string: value) else {
      preconditionFailure("回环监听未启动")
    }
    timeout.cancel()
    let local = base.deletingLastPathComponent().appendingPathComponent("BarFold-1.2.9.zip")
    precondition(UpdateSource.local.accepts(local, from: base))
    precondition(!UpdateSource.local.accepts(zip, from: base))
    precondition(!UpdateSource.github.accepts(local, from: remote))
    print("PASS · GitHub 默认更新、离线目录优先、签名包来源隔离和 Sparkle 委托绑定")
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    func request(_ name: String, head: Bool = false, code: Int = 200) async throws -> (Data, Int) {
      var request = URLRequest(url: base.deletingLastPathComponent().appendingPathComponent(name))
      request.timeoutInterval = 5
      request.httpMethod = head ? "HEAD" : "GET"
      let (bytes, response) = try await session.data(for: request)
      precondition((response as? HTTPURLResponse)?.statusCode == code)
      return (bytes, Int(response.expectedContentLength))
    }
    let name = "BarFold-1.2.7.zip"
    let source = root.appendingPathComponent(name)
    let body = Data((0..<(512 * 1024 + 73)).map { UInt8(truncatingIfNeeded: $0) })
    try body.write(to: source)
    let head = try await request(name, head: true)
    precondition(head.0.isEmpty && head.1 == body.count)
    for _ in 0..<12 {
      let result = try await request(name)
      precondition(result.0 == body && result.1 == body.count)
    }
    let link = "BarFold-1.0.zip"
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(link), withDestinationURL: source)
    for filename in [link, "source.png", "BarFold-9.99.zip"] {
      let result = try await request(filename, code: 404)
      precondition(result.0.isEmpty)
    }
    print("PASS · 回环更新 HEAD 和 12 次跨块传输，拒绝软链接、无关和不存在的文件")
  }
}
