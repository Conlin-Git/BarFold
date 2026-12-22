import AppKit
import Combine

@MainActor private final class Box<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}

@MainActor struct FeatureTests {
  static func run(_ root: URL) async throws {
    guard let screen = NSScreen.screens.first else { preconditionFailure("缺少显示器") }
    guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
      URL.applicationSupportDirectory.pathComponents.contains(
        URL(fileURLWithPath: home).lastPathComponent)
    else { preconditionFailure("请通过 Tests/runtime.sh 运行，避免写入真实配置") }
    let domain = UserDefaults.argumentDomain
    let saved = UserDefaults.standard.volatileDomain(forName: domain)
    FakeAX.on = true
    defer {
      FakeAX.on = false
      use(saved)
    }
    searchKeys()
    searchList()
    use(["normal": false, "keepStrip": false, "autoRehide": true])
    try await searchPanel(root, screen)
    await scrolling(screen)
    rowUndo()
    moveUndo()
    conditions()
    try automationFile(root)
    movePlan()
    try await holding(root, screen)
    await profiles(screen)
    try await links(root, screen)
    names()
    selecting()
    try await quietMode(root, screen)
    await badges(screen)
    timeAndSensors()
    try await outOfReach(root, screen)
    await meetings(screen)
    try await unplugging(root, screen)
    folders()
    try await folderStrip(root, screen)
    try await backups(screen)
  }
  private static func use(_ values: [String: Any]) {
    UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
  }
  private static func wait(_ seconds: Double = 5, until condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() && ContinuousClock.now < end {
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }
  // The person at this Mac keeps clicking and moving the pointer during a run.
  private static func detach(_ model: Coordinator) {
    for monitor in [model.localMonitor, model.globalMonitor].compactMap({ $0 }) {
      NSEvent.removeMonitor(monitor)
    }
    model.localMonitor = nil
    model.globalMonitor = nil
    model.monitorMask = []
    model.timer = nil
  }
  private static func attach(_ model: Coordinator) {
    model.timer = Timer(timeInterval: 0.05, repeats: true) { _ in }
    model.schedulePointerCheck()
  }
  private static func icon(_ id: String, _ x: CGFloat = 0, name: String? = nil, movable: Bool = true)
    -> Item
  {
    Item(
      id: id, name: name ?? id, pid: 4321, bundle: "org.example." + id,
      frame: CGRect(x: x, y: 0, width: 24, height: 24), stable: true, movable: movable, unique: true)
  }

  private static func searchKeys() {
    func rank(_ name: String, _ query: String, _ bundle: String = "org.example.tool") -> Int? {
      SearchKey(name: name, bundle: bundle).rank(query)
    }
    for query in ["微信", "wx", "weixin", "weix", "WEI", "wei xin", "ＷＸ"] {
      precondition(rank("微信", query) != nil, "微信应匹配 \(query)")
    }
    for query in ["wxy", "xw", "信微", "tool2"] {
      precondition(rank("微信", query) == nil, "微信不应匹配 \(query)")
    }
    precondition(rank("QQ音乐", "qqyy") != nil && rank("QQ音乐", "yinyue") == 2)
    precondition(rank("网易云音乐", "wyyyy") == 1 && rank("招商银行", "zsyh") == 1)
    precondition(rank("绿联云", "lvlian") == 1 && rank("Café Timer", "cafe") == 0)
    precondition(rank("iStat Menus", "menu") == 2 && rank("iStat Menus", "im") == 1)
    precondition(rank("微信", "wechat", "com.tencent.xinWeChat") == 4)
    precondition(rank("微信", "c", "com.tencent.xinWeChat") == nil)
    precondition(rank("微信", "  ") == 0)
    let order = ["Dropbox", "Backdrop", "Droplr"].sorted {
      (rank($0, "drop") ?? 9, $0) < (rank($1, "drop") ?? 9, $1)
    }
    precondition(order == ["Dropbox", "Droplr", "Backdrop"])
    // Repeated letters must not make the matcher explode.
    let long = SearchKey(name: Array(repeating: "aaaa", count: 24).joined(separator: " "), bundle: "")
    let start = ContinuousClock.now
    precondition(long.rank(String(repeating: "a", count: 90) + "b") == nil)
    precondition(ContinuousClock.now - start < .milliseconds(200), "重复字母导致匹配过慢")
    print("PASS · 图标搜索支持名称、全拼、首字母、混排和应用标识，按匹配程度排序")
  }

  private static func searchList() {
    let content = SearchContent()
    let rows = ["one", "two", "three"].map {
      SearchContent.Row(item: icon($0), zone: .folded, key: SearchKey(name: $0, bundle: ""))
    }
    var sizes = [CGFloat]()
    content.changed = { sizes.append(content.height) }
    content.load(rows, recent: ["three", "three", "gone"])
    precondition(content.results.map(\.id) == ["three", "one", "two"], "最近使用的图标应在前")
    content.move(-1)
    precondition(content.current?.id == "two")
    content.load(Array(rows.dropFirst()), recent: ["three"])
    precondition(content.current?.id == "two", "列表刷新后应保留选中项")
    content.query = "t"
    precondition(content.results.map(\.id) == ["three", "two"] && content.selected == 0)
    content.query = "zzz"
    content.move(1)
    precondition(content.results.isEmpty && content.current == nil)
    content.reset()
    precondition(content.query.isEmpty && content.results.count == 2)
    precondition(sizes.allSatisfy { $0 > 0 } && content.height > 100)
    print("PASS · 搜索结果保留选中项，最近使用优先，空结果可安全操作")
  }

  private static func searchPanel(_ root: URL, _ screen: NSScreen) async throws {
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.hidden = [app.pid]
    bar.arrange()
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready)
    model.reveal()
    precondition(model.state == .floating)
    model.useShortcut("search")
    precondition(model.searchVisible && model.state == .closed, "搜索打开时应收起未锁定的浮条")
    let top = model.searchPanel?.frame.maxY
    let field = model.search.field
    precondition(field?.window === model.searchPanel && model.search.results.count == 1)
    model.search.query = "没有"
    precondition(model.search.results.isEmpty && model.searchPanel?.frame.maxY == top)
    model.search.query = "fix"
    precondition(model.search.current?.item.pid == app.pid)
    model.busy = true
    model.submitSearch()
    precondition(model.searchVisible && !model.search.note.isEmpty, "识别期间应保留搜索框并提示")
    model.busy = false
    // Return reaches the panel through the field's delegate, after the input method.
    let editor = NSTextView()
    FakeAX.pressed = []
    precondition(
      field?.delegate?.control?(
        field!, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
    precondition(!model.searchVisible && model.state == .interacting)
    let pressed = await wait { FakeAX.pressed == [app.pid] }
    precondition(pressed && model.message.isEmpty, "始终隐藏的图标应可从搜索打开")
    model.expand()
    model.state = .closed

    model.toggleSearch()
    precondition(model.searchVisible && model.search.query.isEmpty)
    model.items = []
    precondition(model.search.results.isEmpty, "应用退出后应从搜索结果移除")
    model.toggleSearch()
    precondition(!model.searchVisible)
    model.toggleSearch()
    model.lockScreen()
    precondition(!model.searchVisible)
    model.toggleSearch()
    precondition(!model.searchVisible, "锁屏时不应打开搜索")
    model.unlockScreen()
    model.expand()
    for blocked in [["normal": true], ["normal": false]] {
      use(blocked)
      if blocked["normal"] == false { model.state = .paused }
      model.toggleSearch()
      precondition(!model.searchVisible, "普通模式或暂停时不应打开搜索")
    }
    use(["normal": false, "keepStrip": false, "autoRehide": true])
    UserDefaults.standard.removeObject(forKey: "recentSearches")
    print("PASS · 搜索打开始终隐藏的图标，收起浮条，应用退出、锁屏、暂停和普通模式正确处理")
  }

  private static func scrolling(_ screen: NSScreen) async {
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.arrange()
    model.expandedBounds = model.actualBounds()
    defer {
      detach(model)
      model.expand()
      use(["normal": false, "keepStrip": false, "autoRehide": true])
    }
    let point = CGPoint(x: screen.frame.midX, y: screen.frame.maxY - 5)
    func scroll(_ direction: ScrollGesture.Direction, blank: Bool = true) async {
      let band = CGRect(
        x: screen.frame.minX, y: 0, width: screen.frame.width, height: screen.menuBarHeight)
      model.activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
      model.cachedBand = band
      model.blocked = blank ? [] : [band]
      model.cachedAt = ProcessInfo.processInfo.systemUptime
      model.scrolled(direction, at: point, on: screen)
      let job = model.hoverJob
      await job?.value
    }
    for normal in [false, true] {
      let open: Coordinator.State = normal ? .normal : .floating
      use(["normal": normal, "keepStrip": false, "scrollReveal": false])
      model.state = .closed
      attach(model)
      precondition(!model.monitorMask.contains(.scrollWheel), "未开启时不应监听滚动")
      await scroll(.down)
      precondition(model.state == .closed)
      use(["normal": normal, "keepStrip": false, "scrollReveal": true])
      model.schedulePointerCheck()
      precondition(model.monitorMask.contains(.scrollWheel))
      detach(model)
      await scroll(.down, blank: false)
      await scroll(.up)
      precondition(model.state == .closed, "图标上方滚动或反向滚动不应展开")
      await scroll(.down)
      precondition(model.state == open)
      await scroll(.down)
      await scroll(.up, blank: false)
      precondition(model.state == open)
      await scroll(.up)
      precondition(model.state == .closed)
    }
    use(["normal": false, "keepStrip": true, "scrollReveal": true])
    model.state = .floating
    await scroll(.up)
    precondition(model.state == .floating, "锁定的浮条不应被滚动收起")
    print("PASS · 滚动只在菜单栏空白处生效，默认关闭，锁定的浮条保持显示")
  }

  private static func rowUndo() {
    let model = Coordinator()
    model.ax = true
    model.items = [icon("a"), icon("b"), icon("c")]
    var start = Layout()
    start.rules = [
      Rule(id: "a", name: "a", zone: .folded), Rule(id: "b", name: "b", zone: .folded),
      Rule(id: "gone", name: "gone", zone: .hidden), Rule(id: "c", name: "c", zone: .pinned),
    ]
    model.layout = start
    precondition(!model.canUndoLayout)
    model.recordRows("无变化", before: start)
    precondition(model.undoStack.isEmpty)
    model.layout.move("c", onto: "a")
    model.recordRows("排序", before: start)
    let sorted = model.layout
    model.layout.rules.removeAll { $0.id == "gone" }
    model.recordRows("移除", before: sorted)
    // Something moved in the menu bar since. Undo restores the order, not that move.
    model.layout.rules[model.layout.rules.firstIndex { $0.id == "b" }!].zone = .hidden
    model.undoLayout()
    precondition(model.layout.rules.map(\.id) == ["c", "a", "b", "gone"])
    model.undoLayout()
    precondition(model.layout.rules.map(\.id) == ["a", "b", "gone", "c"])
    precondition(model.layout.rules[1].zone == .hidden && model.undoStack.isEmpty)
    model.undoLayout()

    var other = Layout()
    other.rules = [
      Rule(id: "new", name: "new", zone: .folded), Rule(id: "gone", name: "gone", zone: .pinned),
      Rule(id: "b", name: "b", zone: .hidden),
    ]
    let before = model.layout
    model.layout = other
    model.recordRows("导入", before: before, imported: true)
    model.undoLayout()
    precondition(model.layout.rules.map(\.id) == ["a", "b", "gone", "c"])
    precondition(model.layout.rules[2].zone == .hidden, "未运行应用应恢复导入前的分组")
    for i in 0..<30 {
      model.push(LayoutUndo(title: "\(i)", change: .rows(before, imported: false, shortcut: nil)))
    }
    precondition(model.undoStack.count == LayoutUndo.limit && model.undoStack.last?.title == "29")
    model.state = .closed
    precondition(!model.canUndoLayout, "收起后不能撤销")
    model.expand()
    print("PASS · 撤销排序、移除和导入，保留之后在菜单栏中的手动移动，历史上限 20 步")
  }

  // A plain list of names stands in for the menu bar, so no real icon is dragged.
  private typealias Row = [String]
  private static func lay(_ row: Row) -> (items: [Item], bounds: Boundaries) {
    var marks = [String: CGRect]()
    var items = [Item]()
    for (index, id) in row.enumerated() {
      let frame = CGRect(x: CGFloat(index) * 30 + 10, y: 0, width: 24, height: 24)
      if ["|A", "|B", "|E"].contains(id) { marks[id] = frame } else { items.append(icon(id, frame.minX)) }
    }
    return (items, Boundaries(a: marks["|A"]!, b: marks["|B"]!, entry: marks["|E"]!))
  }
  private static func drop(_ id: String, in zone: Zone, on target: String?, _ row: Row) -> Row {
    let from = row.firstIndex(of: id)!
    var next = row.filter { $0 != id }
    if let target {
      let to = row.firstIndex(of: target)!
      next.insert(id, at: next.firstIndex(of: target)! + (from < to ? 1 : 0))
    } else {
      let mark = [Zone.pinned: "|E", .folded: "|B", .hidden: "|A"][zone]!
      next.insert(id, at: next.firstIndex(of: mark)! + (zone == .pinned ? 1 : 0))
    }
    return next
  }
  private static func moveUndo() {
    func undo(_ moves: [LayoutUndo.Move], _ row: Row) -> Row {
      var row = row, pending = moves
      for _ in 0..<20 {
        let state = lay(row)
        guard let step = LayoutUndo.step(pending, items: state.items, bounds: state.bounds) else {
          return row
        }
        row = drop(step.item.id, in: step.pending[0].zone, on: step.target?.id, row)
        pending = Array(step.pending.dropFirst())
      }
      preconditionFailure("撤销没有结束")
    }
    let start = ["h1", "h2", "|A", "f1", "f2", "f3", "|B", "|E", "p1", "p2", "p3"]
    let icons = start.filter { !$0.hasPrefix("|") }
    var exact = 0, checked = 0
    for id in icons {
      let before = lay(start)
      let move = LayoutUndo.Move(
        before.items.first { $0.id == id }!, in: before.items, bounds: before.bounds)
      for zone in Zone.allCases where zone != move.zone {
        let result = undo([move], drop(id, in: zone, on: nil, start))
        let bounds = lay(result).bounds
        precondition(bounds.zone(lay(result).items.first { $0.id == id }!.frame.midX) == move.zone)
        checked += 1
        if result == start { exact += 1 }
      }
      for target in icons where target != id && target.first == id.first {
        precondition(undo([move], drop(id, in: move.zone, on: target, start)) == start, "同组排序未还原")
      }
    }
    // Only the outermost icon on the far side of a marker has no neighbour to aim for.
    precondition(checked == 16 && exact >= 14, "还原到原位的比例过低：\(exact)/\(checked)")
    var row = start
    var moves = [LayoutUndo.Move]()
    for id in ["p1", "p2", "p3"] {
      let state = lay(row)
      moves.append(.init(state.items.first { $0.id == id }!, in: state.items, bounds: state.bounds))
      row = drop(id, in: .folded, on: nil, row)
    }
    precondition(undo(moves, row) == start, "全部隐藏未按原顺序还原")
    let missing = lay(start.filter { $0 != "p1" })
    precondition(LayoutUndo.step([moves[0]], items: missing.items, bounds: missing.bounds) == nil)
    let model = Coordinator()
    model.recordMove(moves[0], to: .folded, batch: "全部隐藏", chained: false)
    model.recordMove(moves[1], to: .folded, batch: "全部隐藏", chained: true)
    model.recordMove(moves[2], to: .hidden, batch: nil, chained: false)
    precondition(model.undoStack.map(\.title) == ["全部隐藏", "将“p3”移到始终隐藏区"])
    print("PASS · 撤销跨组移动、同组排序和全部隐藏，逐步核对且不拖动真实图标")
  }

  private static func conditions() {
    let desk = ConditionContext(external: true, adapter: true, apps: ["org.example.meet"])
    let road = ConditionContext(external: false, adapter: false, apps: [])
    let meet = Condition.app(bundle: "org.example.meet", name: "会议")
    precondition([Condition.external, .adapter, meet].allSatisfy { $0.holds(in: desk) && !$0.holds(in: road) })
    precondition([Condition.builtIn, .battery].allSatisfy { !$0.holds(in: desk) && $0.holds(in: road) })
    let office = Profile(name: "办公", layout: Layout(), settings: .init(.standard))
    var value = Automation(profiles: [office])
    value.rules = [
      .init(condition: .external, action: .profile(office.id)), .init(condition: .external, action: .keepOpen),
      .init(condition: .battery, action: .keepOpen, enabled: false),
    ]
    let first = value.evaluate(desk, seen: [:])
    precondition(first.hold == .external && first.profile == nil, "新条件不应立即切换配置")
    let left = value.evaluate(road, seen: first.seen)
    precondition(left.hold == nil && left.profile == nil && left.seen.count == 2)
    precondition(value.evaluate(desk, seen: left.seen).profile == office.id)
    precondition(value.evaluate(desk, seen: first.seen).profile == nil, "条件未变化时不应重复切换")
    value.active = office.id
    precondition(value.evaluate(desk, seen: left.seen).profile == nil)
    value.remove(office.id)
    precondition(value.rules.count == 2 && value.active == nil)
    print("PASS · 显示器、电源和应用条件，仅在条件变为满足时切换配置")
  }
  private static func automationFile(_ root: URL) throws {
    let url = root.appendingPathComponent("profiles/profiles.json")
    var value = Automation()
    for name in ["办公", " 办公 ", "", String(repeating: "长", count: 80)] {
      value.profiles.append(
        Profile(name: value.freeName(name), layout: Layout(), settings: .init(.standard)))
    }
    precondition(value.profiles.map(\.name).prefix(3) == ["办公", "办公 2", "配置"])
    precondition(value.profiles[3].name.count == 40)
    value.rules = [
      .init(condition: .app(bundle: "a.b", name: "甲"), action: .profile(value.profiles[0].id)),
      .init(condition: .battery, action: .keepOpen, enabled: false),
    ]
    value.active = value.profiles[1].id
    try value.save(url)
    let loaded = try Automation.load(url)
    precondition(loaded == value)
    value.profiles.append(value.profiles[0])
    try value.save(url)
    for broken in [nil, Data("broken".utf8), Data(#"{"schema":9,"profiles":[],"rules":[]}"#.utf8)] {
      if let broken { try broken.write(to: url) }
      do {
        _ = try Automation.load(url)
        preconditionFailure("损坏的配置不应被接受")
      } catch {}
    }
    print("PASS · 配置和条件存取一致，名称去重，拒绝重复标识、损坏和未知版本")
  }

  private static func movePlan() {
    let start = ["h1", "h2", "|A", "f1", "f2", "|B", "|E", "p1", "p2", "p3"]
    let state = lay(start)
    let wanted: [String: Zone] = [
      "h1": .pinned, "h2": .folded, "f1": .hidden, "f2": .folded, "p1": .hidden, "p3": .folded,
      "p2": .pinned, "gone": .pinned,
    ]
    var row = start
    for step in MoveStep.plan(wanted, items: state.items, bounds: state.bounds) {
      let now = lay(row)
      precondition(now.bounds.zone(now.items.first { $0.id == step.id }!.frame.midX) == step.from)
      row = drop(step.id, in: step.zone, on: nil, row)
    }
    precondition(row == ["f1", "p1", "|A", "f2", "h2", "p3", "|B", "|E", "h1", "p2"], "\(row)")
    let end = lay(row)
    precondition(MoveStep.plan(wanted, items: end.items, bounds: end.bounds).isEmpty)
    let fixed = [icon("p1", 220, movable: false)]
    precondition(MoveStep.plan(["p1": .hidden], items: fixed, bounds: state.bounds).isEmpty)

    var layout = Layout()
    layout.rules = [
      Rule(id: "a", name: "a", zone: .folded), Rule(id: "b", name: "b", zone: .pinned),
      Rule(id: "off", name: "off", zone: .folded), Rule(id: "new", name: "new", zone: .hidden),
    ]
    var other = Layout()
    other.rules = [
      Rule(id: "off", name: "旧名", zone: .pinned), Rule(id: "b", name: "b", zone: .hidden),
      Rule(id: "never", name: "never", zone: .hidden), Rule(id: "a", name: "a", zone: .folded),
    ]
    layout.adopt(other, live: ["a", "b"])
    precondition(layout.rules.map(\.id) == ["off", "b", "never", "a", "new"])
    precondition(layout.rules.map(\.zone) == [.pinned, .pinned, .hidden, .folded, .hidden])
    print("PASS · 切换配置按计划移动后分组和相对顺序正确，运行中的图标以实际位置为准")
  }

  private static func holding(_ root: URL, _ screen: NSScreen) async throws {
    // "pending" blocks every automatic drag.
    let base: [String: Any] = ["normal": false, "keepStrip": false, "autoRehide": true, "pending": true]
    use(base)
    defer { use(["normal": false, "keepStrip": false, "autoRehide": true]) }
    let app = try await Fixture(root)
    var running = true
    defer { if running { app.quit() } }
    for normal in [false, true] {
      use(base.merging(["normal": normal]) { $1 })
      let model = Coordinator()
      let bar = FakeBar(model, on: screen)
      bar.folded = [app.pid]
      bar.arrange()
      let now = Box(ConditionContext(external: true))
      model.context = { _ in now.value }
      model.automationDelay = .milliseconds(10)
      model.presentHint = { _ in { _ in } }
      model.timer = Timer(timeInterval: 0.05, repeats: true) { _ in }
      defer {
        model.expand()
        model.timer?.invalidate()
        UserDefaults.standard.removeObject(forKey: "automationSeen")
      }
      model.rescanSoon(close: true, forceScan: true)
      let closed = await wait { model.state == .closed && !model.items.isEmpty }
      precondition(closed)
      model.updateAutomation { $0.rules = [.init(condition: .external, action: .keepOpen)] }
      let held = await wait { model.heldOpen }
      precondition(held && model.state == .normal && bar.a.length > 16 && bar.b.length == 16)
      for _ in 0..<5 { model.tick() }
      try? await Task.sleep(for: .milliseconds(260))
      model.tick()
      precondition(model.state == .normal && model.outsideSince == nil, "移开指针不应收起")
      precondition(!model.monitorMask.contains(.leftMouseDown))

      // Folding by hand lasts until the condition changes.
      model.useShortcut("global")
      try? await Task.sleep(for: .milliseconds(60))
      precondition(model.state == .closed && !model.heldOpen, "手动收起后不应立即展开")
      model.evaluateAutomation()
      await model.automationJob?.value
      precondition(model.state == .closed)
      now.value.external = false
      model.evaluateAutomation()
      await model.automationJob?.value
      precondition(!model.holdWanted)
      now.value.external = true
      model.evaluateAutomation()
      let again = await wait { model.heldOpen }
      precondition(again, "条件再次满足后应恢复展开")

      // An action on an icon ends in a fold, and the bar opens again after it.
      model.state = .interacting
      precondition(!model.heldOpen)
      model.collapse()
      let resumed = await wait { model.heldOpen }
      precondition(resumed)
      model.lockScreen()
      model.unlockScreen()
      precondition(model.state == .normal && model.heldOpen)
      model.abandonHold()
      try? await Task.sleep(for: .milliseconds(60))
      precondition(model.state == .closed && model.holdDismissed, "空间不足时应收起")
      model.toggleHold()
      precondition(model.heldOpen)
      model.updateAutomation { $0.rules = [] }
      let released = await wait { model.state == .closed }
      precondition(released && !model.holdWanted, "删除条件后应收起")
    }

    // A pinned app that starts again has to be found behind the fold first.
    use(base)
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.pinned = [app.pid]
    bar.arrange()
    model.context = { _ in ConditionContext(external: true) }
    model.automationDelay = .milliseconds(10)
    model.presentHint = { _ in { _ in } }
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready && model.layout.rules.map(\.zone) == [.pinned])
    model.updateAutomation { $0.rules = [.init(condition: .external, action: .keepOpen)] }
    let held = await wait { model.heldOpen }
    precondition(held)
    let process = NSRunningApplication(processIdentifier: app.pid)!
    model.appListChanged(process, quitting: false)
    precondition(model.state == .closed && model.holdResumeAt != nil, "应暂时收起以找回常驻图标")
    model.openHeld()
    precondition(!model.heldOpen)
    model.pendingApps = [:]
    model.stopMembership(clear: true)
    let back = await wait(4) { model.heldOpen }
    precondition(back && model.holdResumeAt == nil, "找回后应恢复展开")
    model.updateAutomation { $0.rules = [] }
    await model.automationJob?.value
    model.expand()
    model.holdJob?.cancel()
    UserDefaults.standard.removeObject(forKey: "automationSeen")
    running = false
    app.quit()
    print("PASS · 按条件保持展开，手动收起优先，操作图标后恢复，常驻应用重启时先收起找回")
  }

  private static func profiles(_ screen: NSScreen) async {
    use(["pending": true])
    let prefs = UserDefaults.standard
    let keys = [
      "normal", "keepStrip", "autoRehide", "scrollReveal", "glassStrip", "normalLeftMenu", "trigger",
      "delay", "gap",
    ]
    defer {
      for key in keys { prefs.removeObject(forKey: key) }
      use(["normal": false, "keepStrip": false, "autoRehide": true])
    }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.arrange()
    var hints = [String]()
    model.presentHint = { _ in { hints.append($0) } }
    model.expandedBounds = model.actualBounds()
    model.items = [icon("a"), icon("b")]
    model.layout.rules = [Rule(id: "a", name: "a", zone: .folded), Rule(id: "b", name: "b", zone: .folded)]
    model.state = .closed
    prefs.set(10.0, forKey: "gap")
    prefs.set(true, forKey: "scrollReveal")
    model.saveProfile("宽松")
    let wide = model.automation.profiles[0]
    precondition(model.automation.active == wide.id)
    prefs.set(0.0, forKey: "gap")
    prefs.set(false, forKey: "scrollReveal")
    model.layout.move("b", onto: "a")
    model.saveProfile("紧凑")
    precondition(model.pendingMoves(wide) == 0)
    model.applyProfile(wide.id)
    precondition(prefs.double(forKey: "gap") == 10 && model.scrollReveal)
    precondition(model.layout.rules.map(\.id) == ["a", "b"] && model.automation.active == wide.id)
    precondition(model.state == .closed && model.moveRequest == nil && hints.last?.contains("已切换") == true)
    model.replaceProfile(model.automation.profiles[1].id)
    precondition(model.automation.profiles[1].settings.gap == 10)

    // Different groups need real moves. A condition may only ask for them.
    model.updateAutomation { $0.profiles[1].layout.rules[0].zone = .pinned }
    let moving = model.automation.profiles[1]
    precondition(model.pendingMoves(moving) == 1)
    model.updateAutomation { $0.active = wide.id }
    model.proposeProfile(moving.id)
    precondition(model.promptPanel?.isVisible == true && model.automation.active == wide.id)
    precondition(!model.moving && model.moveRequest == nil, "条件触发时不应直接移动图标")
    model.promptPanel?.orderOut(nil)
    model.state = .paused
    model.applyProfile(moving.id)
    precondition(model.automation.active == wide.id, "暂停时不应切换")
    model.expand()
    model.state = .closed

    // Nothing left to move ends in a fold and reports success.
    model.items = []
    var left: MoveRequest.Result?
    model.requestMoves(MoveRequest(title: "测试", zones: ["a": .folded]) { left = $0 })
    precondition(model.state == .expanded)
    let finished = await wait { left != nil && model.state == .closed }
    precondition(finished && left == .init() && !model.moving)
    model.removeProfile(moving.id)
    precondition(model.automation.profiles.map(\.id) == [wide.id])
    model.expand()
    print("PASS · 保存、切换、更新和删除配置，需要移动图标时先询问，完成后恢复收起")
  }

  private static func links(_ root: URL, _ screen: NSScreen) async throws {
    func parse(_ text: String) -> Command? { URL(string: text).flatMap(Command.init) }
    let encoded = "微信".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
    precondition(parse("barfold://toggle") == .toggle && parse("BARFOLD://Search/") == .search)
    precondition(parse("barfold://open/" + encoded) == .open("微信", secondary: false))
    precondition(parse("barfold://open?name=" + encoded + "&menu=right") == .open("微信", secondary: true))
    precondition(parse("barfold://profile?name=desk") == .profile("desk"))
    for bad in [
      "barfold://", "barfold://open", "barfold://profile?name=%20", "barfold://quit", "https://toggle",
      "barfold://open/" + String(repeating: "a", count: 300),
    ] { precondition(parse(bad) == nil, bad) }

    use(["normal": false, "keepStrip": false, "autoRehide": true, "pending": true])
    defer { use(["normal": false, "keepStrip": false, "autoRehide": true]) }
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    var hints = [String]()
    model.presentHint = { _ in { hints.append($0) } }
    model.rescanSoon(close: true)
    // The link that started the app waits for the first scan.
    FakeAX.pressed = []
    model.application(NSApp, open: [URL(string: "barfold://open/fixture")!])
    precondition(model.queuedCommand != nil && FakeAX.pressed.isEmpty)
    let opened = await wait { FakeAX.pressed == [app.pid] }
    precondition(opened && model.queuedCommand == nil && model.state == .interacting)
    model.run(.hide)
    precondition(model.state == .closed)
    model.run(.show)
    model.run(.show)
    precondition(model.state == .floating)
    model.run(.toggle)
    precondition(model.state == .closed)
    model.run(.open("不存在", secondary: false))
    model.run(.profile("不存在"))
    precondition(hints.count == 2 && model.state == .closed)
    model.run(.search)
    model.run(.search)
    precondition(model.searchVisible)
    model.run(.resume)
    precondition(model.state == .closed)
    model.run(.pause)
    model.run(.pause)
    precondition(model.state == .paused && !model.searchVisible)
    model.run(.toggle)
    model.run(.all)
    precondition(model.state == .paused, "暂停时链接不应展开图标")
    UserDefaults.standard.removeObject(forKey: "paused")
    print("PASS · 链接控制展开、搜索、配置和图标，启动时等待识别，拒绝未知和超长参数")
  }

  private static func key(_ text: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
      keyCode: code)!
  }
  private static func names() {
    // A file from an earlier version has no alias, and a name survives saving.
    let old = Data(#"{"schema":1,"rules":[{"id":"a","name":"Alpha","zone":"收纳"}]}"#.utf8)
    var layout = try! Layout.decode(old)
    precondition(layout.rules[0].alias == nil && layout.rules[0].title == "Alpha")
    layout.rename("a", to: "  公司 VPN ")
    precondition(layout.rules[0].title == "公司 VPN")
    precondition(try! Layout.decode(JSONEncoder().encode(layout.persisted)) == layout)
    for text in ["", "   ", "Alpha"] {
      layout.rename("a", to: text)
      precondition(layout.rules[0].alias == nil)
    }
    let model = Coordinator()
    model.ax = true
    model.items = [icon("a", name: "Alpha"), icon("b", name: "Beta")]
    model.layout.rules = [Rule(id: "a", name: "Alpha", zone: .folded), Rule(id: "b", name: "Beta", zone: .pinned)]
    model.toggleSearch()
    let panel = model.searchPanel!, field = model.search.field!
    model.search.query = "alp"
    precondition(panel.performKeyEquivalent(with: key("e", .command)))
    precondition(model.search.renaming?.id == "a" && field.stringValue == "Alpha")
    field.stringValue = "公司网络"
    field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
    precondition(model.search.query == "alp", "重命名时不应改变搜索内容")
    model.submitSearch()
    precondition(model.searchVisible && model.search.renaming == nil && field.stringValue == "alp")
    precondition(model.layout.rules[0].title == "公司网络")
    for query in ["gswl", "alpha", "公司"] {
      model.search.query = query
      precondition(model.search.results.map(\.id) == ["a"], "新旧名称都应能搜到：\(query)")
    }
    _ = panel.performKeyEquivalent(with: key("e", .command))
    model.cancelSearch()
    precondition(model.searchVisible && model.search.renaming == nil)
    model.items = [icon("a", name: "Alpha", movable: false)]
    model.search.query = ""
    precondition(panel.performKeyEquivalent(with: key("1", .command)))
    precondition(model.searchVisible && !model.search.note.isEmpty && !model.moving && model.moveRequest == nil)
    precondition(!panel.performKeyEquivalent(with: key("k", .command)))
    model.closeSearch()
    model.undoLayout()
    precondition(model.layout.rules[0].alias == nil, "撤销应恢复原名")
    print("PASS · 图标重命名可保存、搜索和撤销，兼容旧布局文件，搜索框内操作不误改内容")
  }

  private static func selecting() {
    let model = Coordinator()
    let order = ["a", "b", "c", "d", "e"]
    model.select("b", in: order, flags: [])
    model.select("d", in: order, flags: .shift)
    precondition(model.selection == ["b", "c", "d"])
    model.select("a", in: order, flags: .shift)
    precondition(model.selection == ["a", "b"], "范围应以最初点选的图标为起点")
    model.select("e", in: order, flags: .command)
    model.select("a", in: order, flags: .command)
    precondition(model.selection == ["b", "e"])
    model.select("c", in: order, flags: [])
    precondition(model.selection == ["c"])
    let bar = lay(["|A", "f1", "|B", "|E", "p1", "p2", "p3"])
    func at(_ id: String) -> CGRect { bar.items.first { $0.id == id }!.frame }
    let notch = at("f1").union(at("p1")).insetBy(dx: -4, dy: 0)
    func covered(_ folded: Bool) -> [String] {
      Interaction.covered(bar.items, by: notch, bounds: bar.bounds, folded: folded).map(\.id)
    }
    precondition(covered(false) == ["p1"] && covered(true) == ["f1", "p1"])
    precondition(
      Coordinator.summary([("甲", .pinned), ("乙", .folded), ("丙", .hidden)], limit: 2)
        == "甲 → 常驻\n乙 → 收纳\n…")
    print("PASS · 单选、追加和范围多选，识别被刘海遮挡的图标，列出切换前后的变化")
  }

  private static func quietMode(_ root: URL, _ screen: NSScreen) async throws {
    let base: [String: Any] = [
      "normal": false, "keepStrip": false, "autoRehide": true, "pending": true, "scrollReveal": true,
      "foldOnSwitch": true, "trigger": BarTrigger.hover.rawValue,
    ]
    use(base)
    defer {
      use(["normal": false, "keepStrip": false, "autoRehide": true])
      UserDefaults.standard.removeObject(forKey: "automationSeen")
    }
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    let now = Box(ConditionContext(external: true))
    var hints = [String]()
    model.context = { _ in now.value }
    model.automationDelay = .milliseconds(10)
    model.presentHint = { _ in { hints.append($0) } }
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready)
    attach(model)
    precondition(model.monitorMask.contains([.mouseMoved, .scrollWheel]))
    detach(model)

    // The strip opened from the keyboard answers to numbers.
    model.useShortcut("global")
    precondition(model.state == .floating && model.strip.numbered)
    FakeAX.pressed = []
    model.panel?.keyDown(with: key("9"))
    precondition(model.state == .floating && FakeAX.pressed.isEmpty)
    model.panel?.keyDown(with: key("1"))
    let pressed = await wait { FakeAX.pressed == [app.pid] }
    precondition(pressed && model.state == .interacting && !model.strip.numbered)
    model.collapse()
    model.reveal()
    precondition(!model.strip.numbered)
    model.appSwitched(Notification(
      name: NSWorkspace.didActivateApplicationNotification, object: nil,
      userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication(processIdentifier: app.pid)!]))
    precondition(model.state == .closed, "切换应用后应收起浮条")

    use(base.merging(["keepStrip": true]) { $1 })
    model.reveal(hover: true)
    precondition(model.persistent && model.state == .floating)
    model.useShortcut("quiet")
    precondition(model.quiet && model.state == .closed && !model.persistent)
    attach(model)
    precondition(model.monitorMask.isEmpty, "静默时不应监听悬停和滚动")
    detach(model)
    precondition(model.managementStatus == "静默模式")
    model.layout.rules[0].isNew = true
    model.announceNewIcons([model.layout.rules[0].id])
    model.verifyEntry()
    try? await Task.sleep(for: .milliseconds(320))
    precondition(hints.isEmpty && model.state == .closed, "静默时不应自动展开或提示")
    // A condition that becomes true meanwhile neither opens the bar nor asks.
    let office = Profile(name: "办公", layout: Layout(), settings: .init(.standard))
    model.updateAutomation {
      $0.profiles = [office]
      $0.rules = [
        .init(condition: .external, action: .keepOpen), .init(condition: .external, action: .profile(office.id)),
      ]
    }
    await model.automationJob?.value
    precondition(model.holdWanted && !model.heldOpen && model.state == .closed)
    model.useShortcut("global")
    precondition(model.state == .floating, "静默时仍应响应快捷键")
    model.useShortcut("global")
    precondition(model.state == .closed)
    model.setQuiet(false)
    precondition(!model.quiet && (model.heldOpen || model.state == .floating))
    model.updateAutomation { $0 = Automation() }
    await model.automationJob?.value

    model.updateAutomation { $0.rules = [.init(condition: .mirrored, action: .quiet)] }
    await model.automationJob?.value
    precondition(!model.quiet)
    now.value.mirrored = true
    model.evaluateAutomation()
    await model.automationJob?.value
    precondition(model.quiet && model.state == .closed, "镜像显示器时应进入静默模式")
    model.setQuiet(false)
    model.evaluateAutomation()
    await model.automationJob?.value
    precondition(!model.quiet, "手动退出后不应再次进入")
    model.updateAutomation { $0 = Automation() }
    await model.automationJob?.value
    model.expand()
    print("PASS · 静默模式只响应主动操作，条件和提示延后，浮条支持数字键，切换应用后收起")
  }

  private static func badges(_ screen: NSScreen) async {
    let reply = """
      "CFBundleIdentifier"="com.example.chat"
      "StatusLabel"={ "label"="12" }
      "CFBundleIdentifier"="com.example.quiet"
      "StatusLabel"=[ NULL ]
      "CFBundleIdentifier"="com.example.cleared"
      "StatusLabel"={ "label"=kCFNULL }
      "CFBundleIdentifier"="com.example.odd"
      "StatusLabel"={ "label"=" a "b" " }
      "StatusLabel"={ "label"="7" }
      """
    precondition(Badges.parse(reply) == ["com.example.chat": "12", "com.example.odd": "a \"b\""])
    precondition(Badges.parse("").isEmpty)
    precondition(Badges.arguments(["com.a-b.c_1", "-rf", "a b", "x;y", ""]).filter { $0.contains("c_1") }.count == 1)
    precondition(Badges.arguments(["-rf", "a b", "x;y", ""]).isEmpty)
    let apps: Set<String> = ["com.example.chat", "com.example", "org.other"]
    precondition(Badges.owner(of: "com.example.chat.helper", among: apps) == "com.example.chat")
    precondition(Badges.owner(of: "com.examplechat", among: apps) == nil)
    precondition(["3", "99", "128", "•", "new!"].map(Badges.short) == ["3", "99", "99+", "•", "•"])
    precondition(Badges.combined(["3", "4"]) == "7" && Badges.combined(["3", "•"]) == "•")
    precondition(Badges.combined([]) == nil && Badges.combined(["60", "60"]) == "99+")
    // The real tool answers quickly, and not with someone else's badge.
    let start = ContinuousClock.now
    let real = await Badges.read(["org.example.not-running"])
    precondition(real["org.example.not-running"] == nil && ContinuousClock.now - start < .seconds(3))

    use(["normal": false, "keepStrip": false, "autoRehide": true])
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.arrange()
    model.expandedBounds = model.actualBounds()
    let found = Box(["org.example.a": "3", "org.example.c": "9"])
    let asked = Box([[String]]())
    model.badgeDelay = .milliseconds(15)
    model.dockApps = { ["org.example.a", "org.example.b", "org.example.c"] }
    model.readBadges = { bundles in
      await MainActor.run {
        asked.value.append(bundles)
        return found.value.filter { bundles.contains($0.key) }
      }
    }
    model.layout.rules = [
      Rule(id: "a", name: "a", zone: .folded), Rule(id: "b", name: "b", zone: .folded),
      Rule(id: "c", name: "c", zone: .pinned),
    ]
    model.items = [icon("a"), icon("b"), icon("c")]
    model.state = .closed
    let shown = await wait { model.strip.badges == ["a": "3"] }
    precondition(shown && model.entryDot, "收起的应用有未读时应显示红点")
    precondition(asked.value.allSatisfy { $0 == ["org.example.a", "org.example.b"] }, "不应查询常驻图标")
    precondition(bar.entry.button?.image?.isTemplate == false)
    model.state = .normal
    model.updateSymbol()
    precondition(!model.entryDot, "图标已展开时不需要红点")
    model.state = .closed
    found.value = [:]
    let cleared = await wait { model.strip.badges.isEmpty }
    precondition(cleared && !model.entryDot && bar.entry.button?.image?.isTemplate == true)
    found.value = ["org.example.b": "•"]
    let again = await wait { model.strip.badges == ["b": "•"] }
    precondition(again)
    model.setQuiet(true)
    precondition(model.strip.badges.isEmpty && model.badgeJob == nil, "静默时不应显示未读")
    model.setQuiet(false)
    let back = await wait { !model.strip.badges.isEmpty }
    precondition(back)
    use(["normal": false, "unreadBadges": false])
    let stopped = await wait { model.badgeJob == nil && model.strip.badges.isEmpty }
    precondition(stopped, "关闭后应停止查询")
    use(["normal": false, "keepStrip": false, "autoRehide": true])
    model.expand()
    model.stopBadges()
    print("PASS · 未读角标按应用标识对应，只查询收起的图标，静默、展开和关闭时不显示")
  }

  private static func outOfReach(_ root: URL, _ screen: NSScreen) async throws {
    use(["normal": false, "keepStrip": false, "autoRehide": true, "pending": true])
    defer { use(["normal": false, "keepStrip": false, "autoRehide": true]) }
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.hidden = [app.pid]
    // The marker is still on the display, the icon next to it is not.
    bar.shift = screen.frame.width - 200 - 48 - 10
    bar.arrange()
    var hints = [String]()
    model.presentHint = { _ in { hints.append($0) } }
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready && model.items[0].frame.minX < 0)
    model.moveIcons([app.iconID], to: .pinned)
    let told = await wait { hints.count == 2 && model.state == .closed }
    precondition(told && !model.moving && model.moveRequest == nil, "\(hints)")
    precondition(hints[1].contains(Coordinator.unreachable), "应说明图标够不着，而不是请用户重试")
    precondition(model.layout.rules.map(\.zone) == [.hidden] && model.undoStack.isEmpty)
    model.expand()
    print("PASS · 够不着的图标会跳过并说明原因，不会中断其他图标的移动")
  }

  private static func timeAndSensors() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
      calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    // 2026-12-21 is a Monday and 2026-12-26 a Saturday.
    let work = TimeRange(start: 540, end: 1080, workdays: true)
    precondition(work.contains(at(21, 9), calendar: calendar) && work.contains(at(21, 17, 59), calendar: calendar))
    precondition(!work.contains(at(21, 18), calendar: calendar) && !work.contains(at(21, 8, 59), calendar: calendar))
    precondition(!work.contains(at(26, 10), calendar: calendar))
    let night = TimeRange(start: 1320, end: 420, workdays: true)
    precondition(night.contains(at(21, 23), calendar: calendar) && night.contains(at(22, 6), calendar: calendar))
    precondition(!night.contains(at(21, 12), calendar: calendar))
    precondition(night.contains(at(26, 2), calendar: calendar), "周五夜里的后半段仍属于周五")
    precondition(!night.contains(at(28, 2), calendar: calendar) && !night.contains(at(26, 23), calendar: calendar))
    precondition(TimeRange(start: 0, end: 0, workdays: false).contains(at(26, 12), calendar: calendar))
    precondition(TimeRange.text(545) == "09:05")

    let low = ConditionContext(adapter: false, charge: 20)
    precondition(Condition.charge(below: 20).holds(in: low) && !Condition.charge(below: 10).holds(in: low))
    precondition(!Condition.charge(below: 50).holds(in: ConditionContext(adapter: true, charge: 5)))
    precondition(!Condition.charge(below: 50).holds(in: ConditionContext(adapter: false, charge: nil)))
    precondition(Condition.camera.usualAction == .quiet && Condition.external.usualAction == .keepOpen)
    precondition(["utun4", "ipsec0", "ppp0"].allSatisfy(Tunnel.isTunnel))
    precondition(!["en0", "awdl0", "bridge100", "utunnel", "lo0"].contains(where: Tunnel.isTunnel))
    precondition(MediaUse.countsAsMeeting("us.zoom.xos") && !MediaUse.countsAsMeeting("com.apple.CoreSpeech"))
    let encoded = try! JSONEncoder().encode(Condition.fixed)
    precondition(try! JSONDecoder().decode([Condition].self, from: encoded) == Condition.fixed)
    // The real readings must return at once and leave the devices closed.
    let start = ContinuousClock.now
    _ = ConditionContext.current([.camera, .microphone, .vpn])
    precondition(ContinuousClock.now - start < .seconds(3))
    print("PASS · 时间段跨午夜和工作日、电量、VPN 网卡和会议判断，真实读取不打开设备")
  }

  private static func meetings(_ screen: NSScreen) async {
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.arrange()
    model.expandedBounds = model.actualBounds()
    let now = Box(ConditionContext())
    let sensors = Box([Set<ConditionContext.Sensor>]())
    model.context = {
      sensors.value.append($0)
      return now.value
    }
    model.automationDelay = .milliseconds(5)
    model.mediaGrace = 0.15
    model.state = .closed
    model.updateAutomation { $0.rules = [.init(condition: .external, action: .keepOpen)] }
    precondition(model.conditionTimer == nil, "没有需要轮询的条件时不应启动定时器")
    model.updateAutomation {
      $0.rules = [.init(condition: .microphone, action: .quiet), .init(condition: .time(TimeRange()), action: .keepOpen, enabled: false)]
    }
    await model.automationJob?.value
    precondition(model.conditionTimer?.timeInterval == 3 && sensors.value.last == [.microphone])
    precondition(!model.quiet && model.activeRules.isEmpty && model.automationStatus == nil)
    now.value.microphone = true
    model.pollConditions()
    await model.automationJob?.value
    precondition(model.quiet && model.activeRules.count == 1)
    precondition(model.automationStatus?.contains("麦克风正在使用") == true, "应说明进入静默模式的原因")
    // Muting for a moment does not end the meeting.
    now.value.microphone = false
    model.pollConditions()
    await model.automationJob?.value
    precondition(model.quiet)
    try? await Task.sleep(for: .milliseconds(180))
    model.pollConditions()
    await model.automationJob?.value
    precondition(!model.quiet && model.automationStatus == nil, "停止使用后应退出静默模式")
    model.lockScreen()
    precondition(model.conditionTimer == nil)
    model.unlockScreen()
    precondition(model.conditionTimer != nil)

    now.value.external = true
    model.updateAutomation { $0.rules = [.init(condition: .external, action: .keepOpen)] }
    let held = await wait { model.heldOpen }
    precondition(held && model.automationStatus?.contains("保持展开") == true)
    precondition(model.conditionTimer == nil)
    model.useShortcut("global")
    precondition(model.automationStatus?.contains("恢复展开") == true)
    model.updateAutomation { $0 = Automation() }
    await model.automationJob?.value
    precondition(model.automationStatus == nil)
    model.expand()
    UserDefaults.standard.removeObject(forKey: "automationSeen")
    print("PASS · 使用麦克风时自动静默，短暂静音不退出，说明触发原因，仅在需要时轮询")
  }

  private static func unplugging(_ root: URL, _ screen: NSScreen) async throws {
    let base: [String: Any] = ["normal": false, "keepStrip": false, "autoRehide": true, "pending": true]
    use(base)
    defer {
      use(["normal": false, "keepStrip": false, "autoRehide": true])
      UserDefaults.standard.removeObject(forKey: "automationSeen")
    }
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    let now = Box(ConditionContext(external: true))
    model.context = { _ in now.value }
    model.presentHint = { _ in { _ in } }
    model.automationDelay = .milliseconds(10)
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready && model.layout.rules.map(\.zone) == [.folded])
    model.updateAutomation { $0.rules = [.init(condition: .external, action: .keepOpen)] }
    let held = await wait { model.heldOpen }
    precondition(held)

    // Judging the conditions takes longer than folding the bar again.
    model.automationDelay = .milliseconds(1500)
    var seen = [Coordinator.State]()
    let watch = model.$state.dropFirst().sink { seen.append($0) }
    now.value.external = false
    bar.folded = []
    bar.hidden = [app.pid]
    bar.arrange()
    model.screenChanged()
    await model.automationJob?.value
    let folded = await wait { model.state == .closed && !model.foldAfterScan }
    precondition(folded && !seen.contains(.normal) && !model.holdWanted, "拔掉后不应闪开：\(seen)")
    watch.cancel()
    // The icon ended up behind the left marker. Its group is still the user's choice.
    let rule = model.layout.rules[0]
    precondition(rule.zone == .folded && rule.displacedTo == .hidden && rule.inStrip)
    precondition(model.layout.strip(model.items).map(\.pid) == [app.pid], "工具条应保留这个图标")
    model.refreshIcons()
    let again = await wait { model.state == .closed && !model.foldAfterScan }
    precondition(again && model.layout.rules[0].zone == .folded, "重复识别同一位置不应改变分组")
    FakeAX.pressed = []
    model.reveal()
    model.activate(model.strip.items[0])
    let pressed = await wait { FakeAX.pressed == [app.pid] }
    precondition(pressed && model.message.isEmpty, "移位的收纳图标应能从工具条打开")
    model.expand()
    model.state = .closed

    // Plugging in opens the bar once the condition is confirmed.
    model.automationDelay = .milliseconds(10)
    now.value.external = true
    bar.hidden = []
    bar.folded = [app.pid]
    bar.arrange()
    model.screenChanged()
    let back = await wait { model.heldOpen }
    precondition(back && model.layout.rules[0].displacedTo == nil && model.layout.rules[0].zone == .folded)
    model.updateAutomation { $0 = Automation() }
    let released = await wait { model.state == .closed }
    precondition(released && !model.judging)

    // A move by hand in the same bar still counts, and so does one in inline mode.
    bar.folded = []
    bar.hidden = [app.pid]
    bar.arrange()
    model.refreshIcons()
    let moved = await wait { model.state == .closed && model.layout.rules[0].zone == .hidden }
    precondition(moved, "手动移动后应以新分组为准")
    model.expand()
    var inline = Layout()
    inline.rules = [Rule(id: "org.example.a#single", name: "a", zone: .folded)]
    let item = Item(
      id: "org.example.a#single", name: "a", pid: 1, bundle: "org.example.a",
      frame: CGRect(x: 10, y: 0, width: 24, height: 24), stable: true, movable: true, unique: true)
    let marks = lay(["x", "|A", "|B", "|E"]).bounds
    inline.register([item], bounds: marks, previous: [])
    precondition(inline.rules[0].zone == .hidden, "普通模式没有工具条，应显示实际分组")
    print("PASS · 拔掉显示器不闪开，移位的收纳图标保留分组和入口，手动移动仍然生效")
  }

  private static func folders() {
    var layout = Layout()
    layout.rules = ["a", "b", "c", "d", "e"].map { Rule(id: $0, name: $0, zone: .folded) }
    let plain = layout
    layout.put(["c", "a"], into: nil, named: "  聊天 ")
    precondition(layout.folders?.map(\.name) == ["聊天"] && layout.folders?[0].members == ["a", "c"])
    let chat = layout.folders![0].id
    layout.put(["c", "d"], into: nil, named: "")
    precondition(layout.folders?.map(\.members) == [["a"], ["c", "d"]], "图标只能在一个文件夹中")
    precondition(layout.folders?[1].name == "文件夹" && layout.folder(of: "d")?.name == "文件夹")
    layout.put(["b", "a"], into: chat)
    precondition(layout.folders?[0].members == ["a", "b"])
    layout.put(["b"], into: UUID())
    layout.put(["missing"], into: nil)
    precondition(layout.folders?.count == 2)
    let data = try! JSONEncoder().encode(layout.persisted)
    precondition(try! Layout.decode(data) == layout.persisted)
    precondition(try! Layout.decode(JSONEncoder().encode(plain)).folders == nil)

    let items = ["a", "b", "c", "d", "e"].map { icon($0) }
    func ids(_ items: [Item], _ open: UUID? = nil) -> [String] {
      StripCell.make(items, folders: layout.folders ?? [], open: open).map {
        if case .folder(let folder, let inside, let open) = $0 {
          return folder.name + "\(inside.count)" + (open ? "+" : "")
        }
        return $0.id
      }
    }
    precondition(ids(items) == ["聊天2", "文件夹2", "e"])
    precondition(ids(items, chat) == ["聊天2+", "a", "b", "文件夹2", "e"])
    precondition(ids(items.filter { $0.id != "b" }) == ["a", "文件夹2", "e"], "只剩一个图标时直接显示")
    precondition(ids([]).isEmpty)
    let before = layout
    layout.dissolve(chat)
    layout.takeOut(["c", "d"])
    precondition(layout.folders == nil)
    precondition(layout.undone(to: before, live: ["a"], imported: false) == before)
    var other = plain
    other.adopt(before, live: ["a"])
    precondition(other.folders == before.folders)

    precondition(Geometry.rows([], columns: 3, limit: 100).isEmpty)
    precondition(Geometry.rows([10, 10, 10], columns: 0, limit: 5) == [0..<3])
    precondition(Geometry.rows(Array(repeating: 40, count: 7), columns: 3, limit: 500) == [0..<3, 3..<6, 6..<7])
    precondition(Geometry.rows([40, 40, 40], columns: 3, limit: 90) == [0..<2, 2..<3])
    precondition(Geometry.rows([300, 40], columns: 4, limit: 90) == [0..<1, 1..<2])
    print("PASS · 文件夹新建、合并、移出、解散和撤销，单个图标不占文件夹，按数量和宽度换行")
  }

  private static func folderStrip(_ root: URL, _ screen: NSScreen) async throws {
    use(["normal": false, "keepStrip": false, "autoRehide": true, "pending": true, "gap": 4.0, "stripColumns": 2])
    defer { use(["normal": false, "keepStrip": false, "autoRehide": true]) }
    let app = try await Fixture(root)
    defer { app.quit() }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.folded = [app.pid]
    bar.arrange()
    model.rescanSoon(close: true)
    let ready = await wait { model.state == .closed && !model.items.isEmpty }
    precondition(ready)
    model.lookInterval = 1000
    let real = model.items[0]
    model.items = [icon("a"), icon("b"), real, icon("c")]
    model.layout.rules = model.items.map { Rule(id: $0.id, name: $0.name, zone: .folded) }
    model.layout.put(["b", real.id], into: nil, named: "工具")
    model.reveal()
    detach(model)
    let panel = model.panel!
    precondition(model.strip.cells.count == 3 && panel.frame.height == Geometry.stripHeight * 2)
    func press(_ code: UInt16, _ text: String = "") { panel.keyDown(with: key(text, code: code)) }
    press(124)
    press(125)
    precondition(model.strip.focused == 2, "向下应移到下一行")
    press(125)
    press(126)
    press(124)
    precondition(model.strip.focused == 1)
    let left = panel.frame.minX
    press(36)
    precondition(model.strip.open != nil && model.strip.cells.count == 5 && panel.frame.minX == left)
    precondition(panel.frame.height == Geometry.stripHeight * 3 && model.strip.focused == 1)
    press(53)
    precondition(model.strip.open == nil && model.state == .floating, "Esc 应先关闭文件夹")
    FakeAX.pressed = []
    press(19, "2")
    press(20, "4")
    let pressed = await wait { FakeAX.pressed == [app.pid] }
    precondition(pressed && model.state == .interacting && model.strip.open == nil)
    model.collapse()
    press(53)
    model.expand()
    print("PASS · 工具条换行、方向键跨行、文件夹开合保持位置，数字键打开文件夹内的图标")
  }

  private static func backups(_ screen: NSScreen) async throws {
    use(["pending": true])
    let prefs = UserDefaults.standard
    let keys = [
      "normal", "keepStrip", "autoRehide", "scrollReveal", "glassStrip", "normalLeftMenu", "trigger",
      "delay", "gap", "stripColumns", "symbol", "showItemNames", "foldOnSwitch", "unreadBadges",
      "shortcuts", "automationSeen",
    ]
    defer {
      for key in keys { prefs.removeObject(forKey: key) }
      try? FileManager.default.removeItem(at: Coordinator.safetyCopy)
      use(["normal": false, "keepStrip": false, "autoRehide": true])
    }
    let model = Coordinator()
    let bar = FakeBar(model, on: screen)
    bar.arrange()
    model.expandedBounds = model.actualBounds()
    model.dockApps = { [] }
    model.items = [icon("a"), icon("b"), icon("c")]
    model.layout.rules = model.items.map { Rule(id: $0.id, name: $0.id, zone: .folded) }
    model.layout.rename("a", to: "甲")
    model.layout.put(["a", "b"], into: nil, named: "常用")
    model.state = .closed
    prefs.set(10.0, forKey: "gap")
    prefs.set(6, forKey: "stripColumns")
    prefs.set("leaf.fill", forKey: "symbol")
    prefs.set(true, forKey: "foldOnSwitch")
    model.saveProfile("办公")
    model.updateAutomation { $0.rules = [.init(condition: .camera, action: .quiet, enabled: false)] }
    let combo = Shortcut(key("k", code: 40, [.command, .control]))!
    model.shortcuts.replaceAll(["global": combo, "search": combo, "session:1": combo])
    precondition(model.shortcuts.keys.count == 1, "重复的组合键只保留一个")
    let data = try model.makeBackup().encoded()
    let backup = try Backup.decode(data)
    precondition(backup.layout == model.layout.persisted && backup.automation == model.automation)
    precondition(backup.shortcuts == ["global": combo] && backup.extras.symbol == "leaf.fill")

    let text = String(decoding: data, as: UTF8.self)
    for bad in [
      "{}", "x", text.replacingOccurrences(of: Backup.format, with: "other"),
      text.replacingOccurrences(of: "\"zone\" : \"收纳\"", with: "\"zone\" : \"别处\""),
    ] {
      do {
        _ = try Backup.decode(Data(bad.utf8))
        preconditionFailure("无效备份不应被接受")
      } catch {}
    }

    // Change everything, then bring it back. "a" was pinned in the menu bar since.
    for key in ["gap", "stripColumns", "symbol", "foldOnSwitch"] { prefs.removeObject(forKey: key) }
    model.shortcuts.replaceAll([:])
    model.updateAutomation { $0 = Automation() }
    model.layout = Layout()
    model.layout.rules = ["c", "b", "a"].map { Rule(id: $0, name: $0, zone: $0 == "a" ? .pinned : .folded) }
    model.busy = true
    model.restore(backup)
    precondition(model.automation.profiles.isEmpty && !model.message.isEmpty, "识别期间不应恢复")
    model.busy = false
    model.restore(backup)
    precondition(prefs.double(forKey: "gap") == 10 && model.stripColumns == 6 && prefs.bool(forKey: "foldOnSwitch"))
    precondition(prefs.string(forKey: "symbol") == "leaf.fill" && model.symbolName == "leaf.fill")
    precondition(model.automation == backup.automation && model.shortcuts.keys == ["global": combo])
    precondition(model.layout.rules.map(\.id) == ["a", "b", "c"] && model.layout.rules[0].title == "甲")
    precondition(model.layout.rules[0].zone == .pinned, "图标没有移动前应保留实际分组")
    precondition(model.layout.folders?[0].name == "常用")
    precondition(model.promptPanel?.isVisible == true && !model.moving && model.moveRequest == nil)
    model.promptPanel?.orderOut(nil)
    let safety = try Backup.decode(Data(contentsOf: Coordinator.safetyCopy))
    precondition(safety.layout.rules.map(\.id) == ["c", "b", "a"] && safety.automation.profiles.isEmpty)
    model.updateAutomation { $0 = Automation() }
    model.shortcuts.replaceAll([:])
    model.expand()
    print("PASS · 完整备份可还原布局、文件夹、配置、快捷键和设置，先留安全副本，移动图标前询问")
  }
}
