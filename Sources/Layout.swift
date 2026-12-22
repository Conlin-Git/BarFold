import CoreGraphics
import Foundation

// Chinese is the source language. Every key is the Chinese text itself, so a
// missing translation still reads as a sentence.
func L(_ key: String.LocalizationValue) -> String { String(localized: key) }
func localized(_ text: String) -> String { NSLocalizedString(text, comment: "") }

enum Zone: String, Codable, CaseIterable, Identifiable, Sendable {
  case pinned = "常驻"
  case folded = "收纳"
  case hidden = "始终隐藏"
  var id: Self { self }
  var title: String { localized(rawValue) }
}

struct Item: Identifiable, Sendable, Equatable {
  let id: String
  let name: String
  let pid: Int32
  let bundle: String
  let frame: CGRect
  let stable: Bool
  let movable: Bool
  let unique: Bool
  private var systemModule: Substring? {
    guard bundle == "com.apple.controlcenter" || bundle == "com.apple.systemuiserver",
      let separator = id.firstIndex(of: "#")
    else { return nil }
    return id[id.index(after: separator)...].lowercased().split(separator: ".").last
  }
  var requiresAXPress: Bool {
    bundle == "com.apple.systemuiserver" && systemModule == "siri"
  }
  var isSystemIndicator: Bool {
    switch systemModule {
    case "audiovideo", "clock", "controlcenter", "notificationcenter": return true
    case "siri": return !requiresAXPress
    default: return false
    }
  }

  // The index in AXExtrasMenuBar changes as Control Center modules appear and disappear.
  static func displayName(bundle: String, identifier: String, fallback: String) -> String {
    if bundle == "com.apple.TextInputMenuAgent" { return L("输入法") }
    if bundle == "com.apple.Spotlight" { return L("聚焦") }
    guard bundle == "com.apple.controlcenter" || bundle == "com.apple.systemuiserver" else {
      return fallback
    }
    let names = [
      "wifi": "Wi-Fi", "battery": L("电池"), "clock": L("日期与时间"), "controlcenter": L("控制中心"),
      "audiovideo": L("音视频控制"), "siri": "Siri", "bluetooth": L("蓝牙"), "sound": L("声音"),
      "display": L("显示器"), "focusmode": L("专注模式"), "screenmirroring": L("屏幕镜像"),
      "nowplaying": L("正在播放"), "airdrop": L("隔空投送"), "timemachine": L("时间机器"),
      "spotlight": L("聚焦"), "user": L("快速用户切换"), "vpn": "VPN", "accessibility": L("辅助功能"),
    ]
    return names[identifier.lowercased().components(separatedBy: ".").last ?? ""] ?? fallback
  }

  static func canMove(bundle: String, identifier: String, unique: Bool) -> Bool {
    guard unique else { return false }
    if !bundle.hasPrefix("com.apple.") { return true }
    if ["com.apple.TextInputMenuAgent", "com.apple.Spotlight"].contains(bundle) { return true }
    guard bundle == "com.apple.controlcenter", identifier.hasPrefix("com.apple.menuextra.")
    else { return false }
    return [
      "wifi", "battery", "bluetooth", "sound", "display", "focusmode", "screenmirroring",
      "nowplaying", "airdrop", "timemachine", "user", "vpn", "accessibility",
    ]
    .contains(identifier.components(separatedBy: ".").last ?? "")
  }
}

struct Boundaries: Sendable {
  let a: CGRect
  let b: CGRect
  let entry: CGRect
  var screenMinX: CGFloat = 0
  var valid: Bool {
    a.width > 0 && b.width > 0 && entry.width > 0
      && a.midX < b.midX && b.midX < entry.midX
      && a.maxX <= b.minX + 4 && b.maxX <= entry.minX + 4
      && abs(a.midY - b.midY) < 6 && abs(b.midY - entry.midY) < 6
  }
  func zone(_ x: CGFloat) -> Zone {
    x < a.minX ? .hidden : (x < b.minX ? .folded : .pinned)
  }
  func matches(_ other: Self) -> Bool {
    valid && other.valid && screenMinX == other.screenMinX && Geometry.reliableMatch(a, other.a)
      && Geometry.reliableMatch(b, other.b) && Geometry.reliableMatch(entry, other.entry)
  }
}

struct Rule: Identifiable, Codable, Equatable, Sendable {
  var id: String
  var name: String
  var zone: Zone

  // A newly created extra can be to the left of A even though the user
  // pinned it. Only the preference crosses process and file boundaries.
  var displacedTo: Zone?
  // The system adds new icons on the far left, inside the always-hidden zone.
  // Offer such an icon in the strip until the user has seen it in the layout.
  var isNew = false
  // The user's own name for the icon. Earlier versions ignore this key.
  var alias: String?
  var title: String { alias ?? name }
  enum CodingKeys: String, CodingKey { case id, name, zone, alias }
  var physicalZone: Zone { displacedTo ?? zone }
  var inStrip: Bool { zone == .folded || displacedTo != nil || isNew }

  // A crowded bar can push a folded icon past the left marker while displays come
  // and go. In strip mode it keeps its group, so the strip still offers it.
  mutating func observe(
    _ item: Item, in physical: Zone, preservePin: Bool, keepFolded: Bool = false
  ) {
    name = item.name
    if physical != .hidden { isNew = false }
    let displaced = zone == .pinned && physical != .pinned
      || keepFolded && zone == .folded && physical == .hidden
    if preservePin && displaced && item.canRestorePin {
      displacedTo = physical
    } else {
      zone = physical
      displacedTo = nil
    }
  }
}

extension Item {
  var canRestorePin: Bool {
    stable && unique && movable && !bundle.hasPrefix("com.apple.") && !bundle.isEmpty
      && id.hasPrefix(bundle + "#") && !id.hasPrefix("session:")
  }
}

// Icons shown as one in the strip. Nothing changes in the menu bar itself.
struct IconFolder: Codable, Identifiable, Equatable, Sendable {
  var id = UUID()
  var name: String
  var members: [String]
  static func clean(_ name: String) -> String {
    let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? L("文件夹") : String(text.prefix(24))
  }
}

struct Layout: Codable, Equatable, Sendable {
  var schema = 1
  var rules: [Rule] = []
  // Absent in files from earlier versions, which also ignore it.
  var folders: [IconFolder]?
  func pinIDs(for bundle: String) -> Set<String> {
    guard !bundle.hasPrefix("com.apple.") else { return [] }
    return Set(rules.filter { $0.zone == .pinned && $0.id.hasPrefix(bundle + "#") }.map(\.id))
  }
  // Everything is unknown before the first scan, so nothing counts as new then.
  func isUnknown(_ bundle: String) -> Bool {
    !rules.isEmpty && !bundle.hasPrefix("com.apple.")
      && !rules.contains { $0.id.hasPrefix(bundle + "#") }
  }
  // A stable name can be reused by a relaunched process. Never carry a cached
  // image across a PID change or infer the identity of an indexed session item.
  static func reusableIcons(previous: [Item], current: [Item]) -> Set<String> {
    let owners = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return Set(current.compactMap { item in
      guard item.unique, let owner = owners[item.id], owner.unique, owner.pid == item.pid,
        owner.bundle == item.bundle
      else { return nil }
      return item.id
    })
  }
  mutating func register(
    _ items: [Item], bounds: Boundaries, previous: [Item]? = nil, moved: String? = nil,
    keepFolded: Bool = false
  ) {
    let live = Set(items.map(\.id))
    let sameOwner = Self.reusableIcons(previous: previous ?? [], current: items)
    rules.removeAll { $0.id.hasPrefix("session:") && !live.contains($0.id) }
    let established = previous != nil && !rules.isEmpty
    var indices = Dictionary(uniqueKeysWithValues: rules.indices.map { (rules[$0].id, $0) })
    for item in items.sorted(by: { $0.frame.minX < $1.frame.minX }) {
      let physical = bounds.zone(item.frame.midX)
      if let i = indices[item.id] {
        // A change within the same live instance is a manual move. A new
        // instance or a second observation of the same drift is not.
        let preserve = previous != nil && moved != item.id
          && (!sameOwner.contains(item.id) || rules[i].displacedTo == physical)
        rules[i].observe(item, in: physical, preservePin: preserve, keepFolded: keepFolded)
      } else {
        indices[item.id] = rules.count
        var rule = Rule(id: item.id, name: item.name, zone: physical)
        rule.isNew = established && physical == .hidden && item.canRestorePin
        rules.append(rule)
      }
    }
  }
  mutating func move(_ source: String, onto target: String) {
    guard source != target, let i = rules.firstIndex(where: { $0.id == source }),
      let j = rules.firstIndex(where: { $0.id == target })
    else { return }
    let value = rules.remove(at: i)
    rules.insert(value, at: j)
  }
  mutating func resetOrder(_ items: [Item]) {
    var indexed = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })
    let visible = items.sorted { $0.frame.minX < $1.frame.minX }.compactMap { item in
      indexed.removeValue(forKey: item.id)
    }
    rules = visible + rules.filter { indexed[$0.id] != nil }
  }
  mutating func rename(_ id: String, to text: String) {
    guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
    let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    rules[index].alias = name.isEmpty || name == rules[index].name ? nil : name
  }
  func ordered(_ items: [Item], in zone: Zone) -> [Item] {
    let live = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return rules.compactMap { $0.zone == zone ? live[$0.id] : nil }
  }
  func strip(_ items: [Item]) -> [Item] {
    let live = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return rules.compactMap { rule in
      guard rule.inStrip, let item = live[rule.id], !item.isSystemIndicator else { return nil }
      return item
    }
  }
  var persisted: Self {
    var saved = self
    saved.rules.removeAll { $0.id.hasPrefix("session:") }
    if let kept = saved.folders?.map({ folder in
      var folder = folder
      folder.members.removeAll { $0.hasPrefix("session:") }
      return folder
    }).filter({ !$0.members.isEmpty }) {
      saved.folders = kept.isEmpty ? nil : kept
    }
    for index in saved.rules.indices {
      saved.rules[index].displacedTo = nil
      saved.rules[index].isNew = false
    }
    return saved
  }
  func save(_ url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let saved = persisted
    if let old = try? Data(contentsOf: url), let previous = try? Layout.decode(old) {
      if previous == saved { return }
      try old.write(to: url.appendingPathExtension("bak"), options: .atomic)
    }
    try JSONEncoder().encode(saved).write(to: url, options: .atomic)
  }
  static func decode(_ data: Data) throws -> Self {
    let value = try JSONDecoder().decode(Self.self, from: data)
    guard value.isSound else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  var isSound: Bool {
    schema == 1 && Set(rules.map(\.id)).count == rules.count
      && Set((folders ?? []).map(\.id)).count == (folders ?? []).count
  }
  static func load(_ url: URL) throws -> Self {
    do { return try decode(Data(contentsOf: url)) } catch {
      return try decode(Data(contentsOf: url.appendingPathExtension("bak")))
    }
  }
}

enum Geometry {
  static let stripHeight: CGFloat = 36
  static let stripControls: CGFloat = 70
  static func cellWidth(_ axWidth: CGFloat, gap: CGFloat) -> CGFloat {
    // AX returns either the button's content rect or the whole padded status window.
    let native = axWidth < 32 ? axWidth + 14 : axWidth - 2
    let spacing: CGFloat = gap == 0 || gap == 10 ? gap : 4
    return max(28, min(320, native + spacing - 4))
  }
  static func anchor(
    screen: CGRect, pointer: CGPoint, height: CGFloat, width: CGFloat, top: CGFloat
  ) -> CGRect {
    let w = min(width, screen.width)
    let x = min(max(screen.minX, pointer.x - w / 2), screen.maxX - w)
    return CGRect(x: x.rounded(), y: screen.maxY - top - height, width: w, height: height)
  }
  static func reliableMatch(_ expected: CGRect, _ current: CGRect) -> Bool {
    !expected.isEmpty && abs(current.midX - expected.midX) < 2
      && abs(current.midY - expected.midY) < 2 && abs(current.width - expected.width) < 3
  }
}
