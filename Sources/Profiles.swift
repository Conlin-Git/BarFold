import AppKit
import SwiftUI

// A named set of groups, strip order and display settings.
struct Profile: Codable, Identifiable, Equatable {
  struct Settings: Codable, Equatable {
    var normal = false, keepStrip = false, autoRehide = true
    var scrollReveal = false, glassStrip = false, normalLeftMenu = false
    var trigger = BarTrigger.icon.rawValue
    var delay = 15.0, gap = 4.0
    var stripColumns: Int?

    init(_ defaults: UserDefaults) {
      normal = defaults.bool(forKey: "normal")
      keepStrip = defaults.bool(forKey: "keepStrip")
      autoRehide = defaults.object(forKey: "autoRehide") as? Bool ?? true
      scrollReveal = defaults.bool(forKey: "scrollReveal")
      glassStrip = defaults.bool(forKey: "glassStrip")
      normalLeftMenu = defaults.bool(forKey: "normalLeftMenu")
      trigger = defaults.string(forKey: "trigger") ?? trigger
      delay = Interaction.delay(defaults.double(forKey: "delay"))
      gap = defaults.object(forKey: "gap") as? Double ?? gap
      stripColumns = defaults.integer(forKey: "stripColumns")
    }
    // The mode is switched separately, because that also refolds the bar.
    func write(to defaults: UserDefaults) {
      defaults.set(keepStrip, forKey: "keepStrip")
      defaults.set(autoRehide, forKey: "autoRehide")
      defaults.set(scrollReveal, forKey: "scrollReveal")
      defaults.set(glassStrip, forKey: "glassStrip")
      defaults.set(normalLeftMenu, forKey: "normalLeftMenu")
      if BarTrigger(rawValue: trigger) != nil { defaults.set(trigger, forKey: "trigger") }
      defaults.set(Interaction.delay(delay), forKey: "delay")
      if gap.isFinite { defaults.set(gap, forKey: "gap") }
      if let stripColumns { defaults.set(min(24, max(0, stripColumns)), forKey: "stripColumns") }
    }
  }
  var id = UUID()
  var name: String
  var layout: Layout
  var settings: Settings
  var shortcutID: String { "profile:" + id.uuidString }
}

struct Automation: Codable, Equatable {
  var schema = 1
  var profiles = [Profile]()
  var rules = [AutomationRule]()
  var active: UUID?

  static func load(_ url: URL) throws -> Self {
    let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    guard value.isSound else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  var isSound: Bool {
    schema == 1 && Set(profiles.map(\.id)).count == profiles.count
      && Set(rules.map(\.id)).count == rules.count && profiles.allSatisfy(\.layout.isSound)
  }
  func save(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }
  mutating func remove(_ profile: UUID) {
    profiles.removeAll { $0.id == profile }
    rules.removeAll { $0.action == .profile(profile) }
    if active == profile { active = nil }
  }
  // "办公", "办公 2", "办公 3"
  func freeName(_ wanted: String) -> String {
    let base = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = base.isEmpty ? L("配置") : String(base.prefix(40))
    guard profiles.contains(where: { $0.name == name }) else { return name }
    return (2...).lazy.map { "\(name) \($0)" }.first { next in
      !profiles.contains { $0.name == next }
    } ?? name
  }
}

struct MoveStep: Equatable {
  let id: String
  let from: Zone
  let zone: Zone

  // Later drops push earlier ones away from the marker, so the order of the
  // steps decides the order of the icons.
  static func plan(_ zones: [String: Zone], items: [Item], bounds: Boundaries) -> [Self] {
    let moves = items.sorted { $0.frame.midX < $1.frame.midX }.compactMap { item -> Self? in
      let from = bounds.zone(item.frame.midX)
      guard item.movable, item.unique, let zone = zones[item.id], zone != from else { return nil }
      return Self(id: item.id, from: from, zone: zone)
    }
    return moves.filter { $0.zone != .pinned } + moves.filter { $0.zone == .pinned }.reversed()
  }
}

// Moves asked for outside the layout page. The bar unfolds, every icon is
// checked and dragged on its own, and the bar folds again.
struct MoveRequest {
  struct Result: Equatable {
    var left = 0
    // Icons behind the notch or off the main display cannot be grabbed.
    var unreachable = 0
  }
  let title: String
  let zones: [String: Zone]
  let done: (Result) -> Void
  var skipped = Set<String>()
  var moved = 0
}

extension Layout {
  func title(_ item: Item) -> String { rules.first { $0.id == item.id }?.title ?? item.name }
  var zones: [String: Zone] {
    Dictionary(rules.map { ($0.id, $0.zone) }, uniquingKeysWith: { first, _ in first })
  }
  mutating func adoptNames(_ other: Layout) {
    let names = Dictionary(other.rules.map { ($0.id, $0.alias) }, uniquingKeysWith: { first, _ in first })
    for index in rules.indices { if let alias = names[rules[index].id] { rules[index].alias = alias } }
  }
  // Take over the order, and the group of apps that are not running. A running
  // icon changes its group only when it has really moved.
  mutating func adopt(_ other: Layout, live: Set<String>) {
    var current = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })
    let ordered = other.rules.map { rule -> Rule in
      guard var known = current.removeValue(forKey: rule.id) else { return rule }
      if !live.contains(rule.id) {
        known.zone = rule.zone
        known.displacedTo = nil
      }
      return known
    }
    rules = ordered + rules.filter { current[$0.id] != nil }
    folders = other.folders
  }
  // A displaced icon can already be where the user wants it now. There is nothing to
  // drag, but its rule still names the old group. Returns the icons this settled.
  mutating func settle(_ zones: [String: Zone]) -> Set<String> {
    var settled = Set<String>()
    for index in rules.indices {
      guard let place = rules[index].displacedTo, zones[rules[index].id] == place else { continue }
      rules[index].zone = place
      rules[index].displacedTo = nil
      settled.insert(rules[index].id)
    }
    return settled
  }
}

extension Coordinator {
  private static let automationFile = URL.applicationSupportDirectory.appendingPathComponent(
    "BarFold/profiles.json")
  func loadAutomation() {
    let url = Self.automationFile
    if FileManager.default.fileExists(atPath: url.path) {
      do { automation = try Automation.load(url) } catch {
        // Keep the damaged file. The next change would overwrite it.
        let aside = url.appendingPathExtension("bad")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: url, to: aside)
        message = L("配置文件读取失败，已另存为 profiles.json.bad。")
      }
    }
    watchPower()
    evaluateAutomation()
  }
  func updateAutomation(_ change: (inout Automation) -> Void) {
    var next = automation
    change(&next)
    guard next != automation else { return }
    automation = next
    do { try next.save(Self.automationFile) } catch {
      message = L("无法保存配置：") + error.localizedDescription
    }
    syncShortcuts()
    evaluateAutomation()
  }

  func saveProfile(_ name: String) {
    guard !moving, !busy else { return }
    updateAutomation {
      let profile = Profile(
        name: $0.freeName(name), layout: layout.persisted, settings: .init(defaults))
      $0.profiles.append(profile)
      $0.active = profile.id
    }
  }
  func replaceProfile(_ id: UUID) {
    guard !moving, !busy else { return }
    updateAutomation {
      guard let index = $0.profiles.firstIndex(where: { $0.id == id }) else { return }
      $0.profiles[index].layout = layout.persisted
      $0.profiles[index].settings = .init(defaults)
      $0.active = id
    }
    message = L("已用当前布局和设置更新这个配置。")
  }
  func removeProfile(_ id: UUID) {
    guard let profile = automation.profiles.first(where: { $0.id == id }) else { return }
    shortcuts.bind(profile.shortcutID, nil)
    updateAutomation { $0.remove(id) }
  }
  // Counted from the saved groups, without unfolding the bar.
  func moveList(_ profile: Profile) -> [(name: String, zone: Zone)] { moveList(profile.layout.zones) }
  func moveList(_ zones: [String: Zone]) -> [(name: String, zone: Zone)] {
    let rules = Dictionary(layout.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return items.compactMap { item in
      guard item.movable, item.unique, let wanted = zones[item.id], let rule = rules[item.id],
        rule.physicalZone != wanted else { return nil }
      return (rule.title, wanted)
    }
  }
  func pendingMoves(_ profile: Profile) -> Int { moveList(profile).count }
  static func summary(_ moves: [(name: String, zone: Zone)], limit: Int) -> String {
    let lines = moves.prefix(limit).map { "\($0.name) → \($0.zone.title)" }
    return (lines + (moves.count > limit ? ["…"] : [])).joined(separator: "\n")
  }
  // Settled means that every icon was just seen in its group already.
  func applyProfile(_ id: UUID, settled: Bool = false) {
    guard let profile = automation.profiles.first(where: { $0.id == id }) else { return }
    guard supported, !moving, !busy, !menuOpen, state != .paused, !entryObstructed, !screenLocked else {
      presentHint(self)(L("BarFold 正忙，请稍后再切换配置。"))
      return
    }
    updateAutomation { $0.active = id }
    let locked = persistent
    profile.settings.write(to: defaults)
    if ordinary != profile.settings.normal { selectMode(normal: profile.settings.normal) }
    updateSymbol()
    syncShortcuts()
    let before = layout
    settle(profile.layout.zones)
    // Before the first scan nothing is known to be offline.
    layout.adopt(
      profile.layout, live: Set(items.isEmpty ? before.rules.map(\.id) : items.map(\.id)))
    let groups = before.zones
    recordRows(
      L("切换到“\(profile.name)”的顺序"), before: before,
      regrouped: layout.zones.filter { groups[$0.key] != nil && groups[$0.key] != $0.value })
    save()
    refreshVisibleStrip()
    schedulePointerCheck()
    guard ax, !settled, items.isEmpty || pendingMoves(profile) > 0 else {
      if state == .expanded && !layoutSession { collapse() }
      if persistent && !locked && state == .closed { reveal(hover: true) }
      presentHint(self)(L("已切换到“\(profile.name)”。"))
      return
    }
    presentHint(self)(L("正在切换到“\(profile.name)”，请暂时不要移动鼠标。"))
    requestMoves(
      MoveRequest(title: L("切换到“\(profile.name)”"), zones: profile.layout.zones) { [weak self] left in
        guard let self else { return }
        let text = left.left == 0
          ? L("已切换到“\(profile.name)”。")
          : left.unreachable > 0
            ? L("已切换到“\(profile.name)”，\(left.left) 个图标没有移动。") + Self.unreachable
            : L("已切换到“\(profile.name)”，还有 \(left.left) 个图标没有移动，可以再切换一次。")
        message = text
        presentHint(self)(text)
      })
  }
  func requestMoves(_ request: MoveRequest) {
    guard supported, ax, state != .paused, !moving, !entryObstructed, !screenLocked else { return }
    // The layout page already shows verified positions, and every step checks again.
    if layoutSession && layoutReady && !busy && !items.isEmpty,
      let now = actualBounds(), expandedBounds?.matches(now) == true
    {
      moveRequest = request
      startMoves()
      return
    }
    expand()
    moveRequest = request
    rescanSoon(fresh: true)
  }
  func moveIcons(_ ids: Set<String>, to zone: Zone) {
    let targets = items.filter { ids.contains($0.id) && $0.movable && $0.unique }
    guard let first = targets.first else {
      presentHint(self)(L("系统图标和无法唯一识别的图标不能自动移动。"))
      return
    }
    let name = layout.title(first)
    let title = targets.count == 1
      ? L("将“\(name)”移到\(zone.title)区") : L("将 \(targets.count) 个图标移到\(zone.title)区")
    let inLayout = layoutSession
    if !inLayout { presentHint(self)(L("正在移动图标，请暂时不要移动鼠标。")) }
    requestMoves(
      MoveRequest(title: title, zones: Dictionary(uniqueKeysWithValues: targets.map { ($0.id, zone) })) {
        [weak self] left in
        guard let self else { return }
        // The layout page already says why an icon could not be moved.
        if !inLayout { presentHint(self)(left.left == 0 ? L("已完成：") + title : Self.remaining(left)) }
      })
  }
  func startMoves() {
    guard let request = moveRequest, let markers = actualBounds() else {
      finishMoves()
      return
    }
    settle(request.zones)
    // Plan again after every move. One icon out of reach must not stop the others.
    for step in MoveStep.plan(request.zones, items: items, bounds: markers)
    where moveRequest?.skipped.contains(step.id) == false {
      guard let item = items.first(where: { $0.id == step.id }) else { continue }
      place(item, in: step.zone, batch: request.title, chained: request.moved > 0)
      if moving { return }
      moveRequest?.skipped.insert(step.id)
    }
    finishMoves()
  }
  private func settle(_ zones: [String: Zone]) {
    let settled = layout.settle(zones)
    guard !settled.isEmpty else { return }
    for id in settled { pendingPins[id] = nil }
    save()
  }
  static var unreachable: String { L("被刘海遮挡或不在主屏上的图标无法自动移动，请先减少图标或减小间隙。") }
  static func remaining(_ result: MoveRequest.Result) -> String {
    result.unreachable > 0
      ? L("还有 \(result.left) 个图标没有移动。") + unreachable
      : L("还有 \(result.left) 个图标没有移动，请在菜单栏布局中重试。")
  }
  // A move asked for outside the layout page unfolded the bar only for its duration.
  var foldsAfterMoves: Bool { closeWhenFinished || moveRequest != nil && !layoutSession }
  // A display change, sleep or lost markers ended the request before it was done.
  func dropMoves() {
    guard let request = moveRequest else { return }
    moveRequest = nil
    presentHint(self)(L("已中断：\(request.title)。请稍后重试。"))
  }
  func finishMoves() {
    guard let request = moveRequest else { return }
    moveRequest = nil
    closeWhenFinished = false
    let left = (actualBounds() ?? expandedBounds).map {
      MoveStep.plan(request.zones, items: items, bounds: $0).map(\.id)
    } ?? Array(request.zones.keys)
    if state == .expanded && !layoutSession { collapse() }
    request.done(.init(left: left.count, unreachable: request.skipped.intersection(left).count))
  }

  // An automatic switch must not take the pointer from someone who is working.
  func proposeProfile(_ id: UUID) {
    proposeJob?.cancel()
    proposeJob = nil
    guard let profile = automation.profiles.first(where: { $0.id == id }), state != .paused else { return }
    guard items.isEmpty, ax else {
      offerProfile(profile, moves: items.isEmpty ? nil : moveList(profile))
      return
    }
    // No icon is known right after a display change, or in ordinary mode.
    proposeJob = Task { [weak self] in
      let moves = await self?.movesOnceKnown(profile)
      guard let self, !Task.isCancelled else { return }
      proposeJob = nil
      guard automation.profiles.contains(profile), automation.active != id, state != .paused,
        !quiet, !screenLocked else { return }
      offerProfile(profile, moves: moves ?? nil)
    }
  }
  // Wait for the scan that is under way, or look behind the fold. Nothing unfolds for
  // this. Nil means that neither could tell.
  private func movesOnceKnown(_ profile: Profile) async -> [(name: String, zone: Zone)]? {
    var looks = 0
    for _ in 0..<20 {
      if !items.isEmpty && !busy && !foldAfterScan { return moveList(profile) }
      if ordinary, state == .closed || heldOpen, !moving, looks < 4 {
        looks += 1
        if let result = await lookBehindFold() {
          let zones = profile.layout.zones
          return result.items.compactMap { item in
            guard item.movable, item.unique, let wanted = zones[item.id],
              result.markers.zone(of: item) != wanted else { return nil }
            return (layout.title(item), wanted)
          }
        }
      }
      do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
    }
    return nil
  }
  private func offerProfile(_ profile: Profile, moves: [(name: String, zone: Zone)]?) {
    let id = profile.id
    if let moves, moves.isEmpty {
      applyProfile(id, settled: true)
      return
    }
    let title = L("切换到“\(profile.name)”？")
    let detail = moves.map {
      L("需要移动 \($0.count) 个图标，请暂时不要移动鼠标。\n") + Self.summary($0, limit: 4)
    } ?? L("切换时可能需要移动图标，请暂时不要移动鼠标。")
    showPrompt(title, detail) { [weak self] in self?.applyProfile(id) }
  }
  func showPrompt(
    _ title: String, _ detail: String, confirm label: String = L("切换"), action: @escaping () -> Void
  ) {
    promptPanel?.orderOut(nil)
    guard let screen = entry?.button?.window?.screen ?? NSScreen.main else { return }
    let p = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    let close = { [weak self, weak p] in
      p?.orderOut(nil)
      if self?.promptPanel === p { self?.promptPanel = nil }
    }
    let host = NSHostingView(
      rootView: PromptView(title: title, detail: detail, label: label, dismiss: close) {
        close()
        action()
      })
    p.contentView = host
    p.setContentSize(host.fittingSize)
    p.level = .floating
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    let area = screen.visibleFrame
    p.setFrameOrigin(NSPoint(x: area.maxX - p.frame.width - 16, y: area.maxY - p.frame.height - 12))
    promptPanel = p
    p.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { close() }
  }
}

private struct PromptView: View {
  let title: String
  let detail: String
  let label: String
  let dismiss: () -> Void
  let confirm: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title).font(.system(size: 13, weight: .semibold))
      Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("忽略", action: dismiss)
        Button(label, action: confirm).buttonStyle(.borderedProminent)
      }
    }.padding(16).frame(width: 300)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.12)))
  }
}
