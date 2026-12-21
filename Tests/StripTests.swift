import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor struct StripTests {
  // No status items, global key registrations, posted events or visible windows.
  private static func item(_ id: String, x: CGFloat, pid: Int32 = 100) -> Item {
    Item(id: id, name: id, pid: pid, bundle: "org.example.\(id)",
      frame: CGRect(x: x, y: 0, width: 24, height: 22), stable: true, movable: true, unique: true)
  }

  static func run() async {
    let marker = CGRect(x: -250, y: 0, width: 16, height: 24)
    let markers = Boundaries(a: marker, b: CGRect(x: -100, y: 0, width: 640, height: 24),
      entry: CGRect(x: 600, y: 0, width: 24, height: 24))
    let folded = item("one", x: -180)
    let hidden = item("two", x: -300)
    let pinned = item("three", x: 700)
    let group = [folded, hidden, pinned]
    var layout = Layout()
    let registered = layout.registerCollapsed(group, before: markers, after: markers)
    precondition(registered == group)
    precondition(layout.strip(group) == [folded])
    precondition(layout.activationZone(for: hidden, shortcut: false) == nil)
    precondition(layout.activationZone(for: pinned, shortcut: false) == nil)
    precondition(layout.activationZone(for: folded, shortcut: false) == .folded)
    for (icon, zone) in zip(group, [Zone.folded, .hidden, .pinned]) {
      precondition(layout.activationZone(for: icon, shortcut: true) == zone)
    }
    let relaunched = item(folded.id, x: -360, pid: 101)
    let stable = layout
    let moved = Boundaries(a: marker.offsetBy(dx: 12, dy: 0), b: markers.b, entry: markers.entry)
    let expanded = Boundaries(a: marker, b: CGRect(x: -100, y: 0, width: 24, height: 24),
      entry: markers.entry)
    for (before, after) in [(markers, moved), (expanded, expanded)] {
      let ignored = layout.registerCollapsed([relaunched], before: before, after: after)
      precondition(ignored.isEmpty && layout == stable)
    }
    let overlapping = [-252, 250, 600].map { item(folded.id, x: CGFloat($0), pid: 101) }
    let ignored = layout.registerCollapsed(overlapping, before: markers, after: markers)
    precondition(ignored.isEmpty && layout == stable)
    let confirmed = layout.registerCollapsed([relaunched], before: markers, after: markers)
    precondition(confirmed == [relaunched])
    precondition(layout.rules.map(\.id) == group.map(\.id))
    precondition(layout.strip([relaunched, hidden, pinned]).isEmpty)
    precondition(layout.activationZone(for: relaunched, shortcut: false) == nil)
    print("PASS · 应用重启后按实际位置更新分区，保留排序，拒绝过期浮条点击")
    testRelaunch(markers)

    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
      bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let image = context.makeImage()!
    let values = [folded.id: image]
    let owner = Coordinator()
    owner.strip.moveFocus(-1)
    precondition(owner.strip.focused == -1)
    owner.strip.items = [folded]
    owner.strip.moveFocus(1)
    owner.strip.moveFocus(1)
    precondition(owner.strip.focused == 0)
    owner.applyStripImages(values, from: [folded], scale: 2)
    guard let saved = owner.images[folded.id] else { preconditionFailure("快照未写入") }
    owner.applyStripImages(values, from: [folded], scale: 2)
    precondition(owner.images[folded.id] === saved)
    owner.images = [:]
    for items in [[], [relaunched]] {
      owner.strip.items = items
      owner.applyStripImages(values, from: [folded], scale: 2)
      precondition(owner.images.isEmpty && owner.strip.images.isEmpty)
    }
    print("PASS · 空浮条方向键、相同快照复用、应用退出和重启后拒绝旧图")

    owner.stripHover = true
    owner.cancelJobs()
    precondition(!owner.stripHover)
    owner.menuOpen = true
    let idle = await owner.menuInteractionIdle()
    owner.menuOpen = false
    precondition(!idle)
    testMenuMonitoring(owner)

    let hub = ShortcutHub()
    var invoked = [String]()
    hub.start { _ in preconditionFailure("重复启动仍使用旧回调") }
    hub.start { invoked.append($0) }
    precondition(hub.conflict.isEmpty)
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
      modifierFlags: [.command, .option], timestamp: 0, windowNumber: 0, context: nil,
      characters: "j", charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38)!
    let combo = Shortcut(event)!
    precondition(combo.label == "⌥⌘J" && combo.canRegister)
    precondition(Shortcut.keyLabel("ß", code: 0) == "ß")
    // The current keyboard layout translates each key, as in a real recording.
    func recorded(_ code: Int, _ flags: CGEventFlags) -> Shortcut? {
      let cg = CGEvent(
        keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: CGKeyCode(code),
        keyDown: true)!
      cg.flags = flags
      return NSEvent(cgEvent: cg).flatMap { Shortcut($0) }
    }
    let ctrlOpt: CGEventFlags = [.maskControl, .maskAlternate]
    for (code, flags, label) in [
      (kVK_F5, ctrlOpt, "⌃⌥F5"), (kVK_F1, CGEventFlags.maskCommand, "⌘F1"),
      (kVK_F20, ctrlOpt, "⌃⌥F20"), (kVK_LeftArrow, ctrlOpt, "⌃⌥←"), (kVK_UpArrow, ctrlOpt, "⌃⌥↑"),
      (kVK_Home, ctrlOpt, "⌃⌥↖"), (kVK_PageDown, ctrlOpt, "⌃⌥⇟"), (kVK_Tab, ctrlOpt, "⌃⌥⇥"),
      (kVK_Return, ctrlOpt, "⌃⌥↩"), (kVK_ANSI_KeypadEnter, ctrlOpt, "⌃⌥⌅"),
      (kVK_Space, ctrlOpt, "⌃⌥空格"), (kVK_ANSI_1, [.maskCommand, .maskShift], "⇧⌘1"),
      (kVK_ANSI_Slash, [.maskCommand, .maskShift], "⇧⌘/"),
      (kVK_ANSI_K, [.maskCommand, .maskShift], "⇧⌘K"),
    ] {
      let shortcut = recorded(code, flags)
      precondition(
        shortcut?.label == label && shortcut?.code == UInt32(code) && shortcut?.canRegister == true,
        "快捷键标签 \(label) 实际为 \(shortcut?.label ?? "nil")")
      precondition(shortcut?.label.unicodeScalars.allSatisfy(Shortcut.printable) == true)
    }
    precondition(recorded(kVK_ANSI_J, []) == nil && recorded(kVK_F5, .maskShift) == nil)
    let legacyData = Data(
      "{\"code\":\(kVK_F5),\"modifiers\":\(controlKey | optionKey),\"label\":\"⌃⌥\u{F708}\"}".utf8)
    let legacy = try! JSONDecoder().decode(Shortcut.self, from: legacyData)
    precondition(legacy.repaired.label == "⌃⌥F5" && legacy.repaired.code == legacy.code)
    precondition(combo.repaired == combo)
    hub.bind("first", combo, save: false)
    for flags in [0, shiftKey] {
      let payload = Data("{\"code\":0,\"modifiers\":\(flags),\"label\":\"A\"}".utf8)
      let invalid = try! JSONDecoder().decode(Shortcut.self, from: payload)
      hub.bind("first", invalid, save: false)
      precondition(!invalid.canRegister && hub.keys["first"] == combo && !hub.conflict.isEmpty)
    }
    hub.beginRecording("second") { hub.bind("second", $0, save: false) }
    hub.receive("first")
    precondition(!hub.conflict.isEmpty && hub.keys["second"] == nil && invoked.isEmpty)
    hub.endRecording("first")
    precondition(hub.recordingID == "second")
    hub.endRecording("second")
    hub.receive("first")
    precondition(invoked == ["first"])
    hub.beginRecording("second") { _ in preconditionFailure("停用后仍在录制") }
    hub.stop()
    hub.receive("first")
    precondition(hub.recordingID == nil && invoked == ["first"])
    testRecorderWindow(hub)
    print("PASS · 快捷键录制期间识别冲突、不激活应用，重复启动和停用正确清理回调")

    let count = 32
    let references = (0..<count).map { n in
      autoreleasepool {
        let model = Coordinator()
        model.images[folded.id] = NSImage(cgImage: image, size: NSSize(width: 16, height: 16))
        model.prepareStrip(n.isMultiple(of: 2) ? [] : [folded])
        let first = model.panel
        model.prepareStrip([folded])
        precondition(model.panel != nil && first === model.panel && first?.isVisible == false)
        model.panel?.contentView?.layoutSubtreeIfNeeded()
        return Lifetime(model)
      }
    }
    for _ in 0..<10 where references.contains(where: { !$0.released }) {
      try? await Task.sleep(for: .milliseconds(50))
    }
    precondition(references.allSatisfy(\.released), "浮条仍持有协调器、面板、内容或快照")
    print("PASS · \(count) 轮隐藏浮条创建和复用，协调器、面板、内容、快照均释放")
  }

  private static func testRelaunch(_ markers: Boundaries) {
    let bundle = "org.example.chat"
    func icon(_ x: CGFloat, _ pid: Int32) -> Item {
      ProcessInfoItem(pid: pid, bundle: bundle, name: "Chat").identify([
        ("", CGRect(x: x, y: 0, width: 24, height: 24))
      ])[0].item
    }
    let old = icon(623, 10), relaunch = icon(-310, 11), restored = icon(623, 11)
    var layout = Layout()
    func accept(_ item: Item) {
      let registered = layout.registerCollapsed([item], before: markers, after: markers)
      precondition(registered == [item])
    }
    accept(old) // AX may overlap the padded window of Entry by one point.
    let saved = layout
    precondition(layout.pinIDs(for: bundle) == [old.id] && layout.pinIDs(for: bundle + ".meeting").isEmpty)
    var transient = saved
    _ = transient.registerCollapsed([relaunch], before: markers, after: markers, knownPins: [])
    precondition(transient.pinIDs(for: bundle).isEmpty && transient.strip([relaunch]).isEmpty)
    let secondary = Boundaries(a: markers.a.offsetBy(dx: -1728, dy: 0),
      b: markers.b.offsetBy(dx: -1728, dy: 0), entry: markers.entry.offsetBy(dx: -1728, dy: 0),
      screenMinX: -1728)
    let secondaryPin = icon(623 - 1728, 10)
    let other = layout.registerCollapsed([secondaryPin], before: secondary, after: secondary)
    precondition(other == [secondaryPin] && layout == saved)
    accept(relaunch)
    precondition(layout.persisted == saved && layout.strip([relaunch]) == [relaunch])
    precondition(layout.activationZone(for: relaunch, shortcut: false) == .hidden)
    let data = try! JSONEncoder().encode(layout)
    let reloaded = try! Layout.decode(data)
    precondition(reloaded == saved && reloaded.rules.first?.displacedTo == nil)
    let expanded = Boundaries(a: CGRect(x: 200, y: 0, width: 24, height: 24),
      b: CGRect(x: 470, y: 0, width: 24, height: 24), entry: markers.entry)
    let left = icon(100, 11)
    layout.register([left], bounds: expanded, previous: [relaunch])
    precondition(layout.persisted == saved && layout.strip([left]) == [left])
    layout.register([restored], bounds: expanded, previous: [left])
    precondition(layout == saved && layout.strip([restored]).isEmpty)
    // A deliberate move within a process takes precedence over the old pin.
    layout.register([left], bounds: expanded, previous: [restored])
    precondition(layout.pinIDs(for: bundle).isEmpty && layout.strip([left]).isEmpty)
    layout.register([restored], bounds: expanded, previous: [left])
    let mid = icon(350, 12)
    layout.register([mid], bounds: expanded, previous: [restored])
    precondition(layout.persisted == saved && layout.rules.first?.displacedTo == .folded)
    layout.register([mid], bounds: expanded, previous: [mid], moved: mid.id)
    precondition(layout.pinIDs(for: bundle).isEmpty && layout.strip([mid]) == [mid])
    let unknown = ProcessInfoItem(pid: 13, bundle: bundle, name: "Chat")
      .identify([("", left.frame), ("", nil)])[0].item
    precondition(!unknown.canRestorePin)
    let wifi = ProcessInfoItem(pid: 14, bundle: "com.apple.controlcenter", name: "Wi-Fi")
      .identify([("com.apple.menuextra.wifi", left.frame)])[0].item
    precondition(wifi.movable && !wifi.canRestorePin)
    let hidden = icon(-300, 15)
    var first = Layout()
    _ = first.registerCollapsed([hidden], before: markers, after: markers)
    precondition(first.strip([hidden]).isEmpty && first.pinIDs(for: bundle).isEmpty)
    print("PASS · 常驻重启落入隐藏或收纳区时保留常驻，浮条可用，恢复后去重，手动变更优先")
  }

  private static func testRecorderWindow(_ hub: ShortcutHub) {
    func recordButton(_ view: NSView) -> NSButton? {
      if let button = view as? NSButton, button.title == "录制快捷键" { return button }
      return view.subviews.lazy.compactMap { recordButton($0) }.first
    }
    let panel = NSPanel(
      contentRect: CGRect(x: 0, y: 0, width: 180, height: 36),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: HotKeyControl(hub: hub, id: "second"))
    panel.contentView = host
    host.layoutSubtreeIfNeeded()
    guard let button = recordButton(host) else { preconditionFailure("未生成录制按钮") }
    func start() {
      precondition(button.sendAction(button.action, to: button.target))
      precondition(hub.recordingID == "second" && !panel.isVisible)
    }
    start()
    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
      modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
      characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    button.keyDown(with: escape)
    precondition(hub.recordingID == nil && hub.keys["second"] == nil)
    start()
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
    precondition(hub.recordingID == nil)
    start()
    panel.contentView = nil
    precondition(hub.recordingID == nil)
  }

  private static func testMenuMonitoring(_ owner: Coordinator) {
    let domain = UserDefaults.argumentDomain
    let original = owner.defaults.volatileDomain(forName: domain)
    func replace(_ values: [String: Any]) {
      owner.defaults.removeVolatileDomain(forName: domain)
      owner.defaults.setVolatileDomain(values, forName: domain)
    }
    defer { replace(original) }
    replace(["autoRehide": true, "normal": false])
    owner.ax = false
    owner.state = .floating
    owner.testEntry()
    owner.useShortcut("global")
    precondition(owner.aggregationPending && owner.state == .floating)
    owner.ax = true
    owner.state = .normal
    owner.prepareStrip([])
    precondition(owner.panel?.isVisible == false && owner.visibleStripFrame == nil)
    owner.state = .interacting
    precondition(owner.shouldMonitorActivation(owner.serial))
    replace(["autoRehide": false, "normal": false])
    precondition(!owner.shouldMonitorActivation(owner.serial - 1) && owner.menuFeedback.isEmpty)
    precondition(!owner.shouldMonitorActivation(owner.serial))
    precondition(owner.state == .interacting && owner.menuFeedback == "点击入口可收起图标")
    let frame = CGRect(x: 100, y: 0, width: 24, height: 22)
    owner.expandedBounds = Boundaries(
      a: frame, b: frame.offsetBy(dx: 32, dy: 0), entry: frame.offsetBy(dx: 64, dy: 0))
    owner.pendingApps[100] = Coordinator.PendingApp(
      process: ProcessInfoItem(pid: 100, bundle: "org.example", name: "Test"), pins: [])
    owner.refreshMembership()
    precondition(owner.membershipJob == nil && owner.pendingApps.count == 1)
    owner.state = .paused
    precondition(!owner.shouldMonitorActivation(owner.serial))
    print("PASS · 关闭自动收起后终止轮询，待识别应用保留，过期任务和暂停状态不响应")
  }

  private struct Lifetime {
    weak var model: Coordinator?
    weak var panel: StripPanel?
    weak var content: StripContent?
    weak var image: NSImage?
    @MainActor init(_ owner: Coordinator) {
      model = owner
      panel = owner.panel
      content = owner.strip
      image = owner.images.values.first
    }
    var released: Bool { model == nil && panel == nil && content == nil && image == nil }
  }
}
