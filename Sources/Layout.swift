import CoreGraphics
import Foundation

enum Zone: String, Codable, CaseIterable, Identifiable, Sendable {
  case pinned = "常驻"
  case folded = "收纳"
  case hidden = "始终隐藏"
  var id: Self { self }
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
}

struct Boundaries: Sendable {
  let a: CGRect
  let b: CGRect
  let entry: CGRect
  var valid: Bool {
    a.width > 0 && b.width > 0 && a.maxX <= b.minX + 1 && b.maxX <= entry.minX + 1
      && abs(a.midY - b.midY) < 4 && abs(b.midY - entry.midY) < 4
  }
  func zone(_ x: CGFloat) -> Zone {
    x < a.minX ? .hidden : (x < b.minX ? .folded : .pinned)
  }
}

struct Rule: Identifiable, Codable, Equatable {
  var id: String
  var name: String
  var zone: Zone
}

struct Layout: Codable, Equatable {
  var schema = 1
  var rules: [Rule] = []
  mutating func register(_ items: [Item], bounds: Boundaries, manual: Bool) {
    let live = Set(items.map(\.id))
    rules.removeAll { $0.id.hasPrefix("session:") && !live.contains($0.id) }
    for item in items.sorted(by: { $0.frame.minX < $1.frame.minX }) {
      let physical = bounds.zone(item.frame.midX)
      if let i = rules.firstIndex(where: { $0.id == item.id }) {
        if manual { rules[i].zone = physical }
      } else {
        rules.append(Rule(id: item.id, name: item.name, zone: physical))
      }
    }
  }
  mutating func reorder(_ source: String, before target: String) {
    guard source != target, let i = rules.firstIndex(where: { $0.id == source }),
      let j = rules.firstIndex(where: { $0.id == target })
    else { return }
    let value = rules.remove(at: i)
    rules.insert(value, at: j)
  }
  func ordered(_ items: [Item], in zone: Zone) -> [Item] {
    rules.filter { $0.zone == zone }.compactMap { rule in items.first { $0.id == rule.id } }
  }
  func save(_ url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var saved = self
    saved.rules.removeAll { $0.id.hasPrefix("session:") }
    if let old = try? Data(contentsOf: url), (try? Layout.decode(old)) != nil {
      try old.write(to: url.appendingPathExtension("bak"), options: .atomic)
    }
    try JSONEncoder().encode(saved).write(to: url, options: .atomic)
  }
  static func decode(_ data: Data) throws -> Self {
    let value = try JSONDecoder().decode(Self.self, from: data)
    guard value.schema == 1, Set(value.rules.map(\.id)).count == value.rules.count else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return value
  }
  static func load(_ url: URL) throws -> Self {
    do { return try decode(Data(contentsOf: url)) } catch {
      return try decode(Data(contentsOf: url.appendingPathExtension("bak")))
    }
  }
}

enum Geometry {
  static func anchor(
    screen: CGRect, pointer: CGPoint, height: CGFloat, width: CGFloat, top: CGFloat
  ) -> CGRect {
    let w = min(width, screen.width - 20)
    let x = min(max(screen.minX + 10, pointer.x - w / 2), screen.maxX - 10 - w)
    return CGRect(x: x, y: screen.maxY - top - 4 - height, width: w, height: height)
  }
  static func reliableMatch(_ expected: CGRect, _ current: CGRect) -> Bool {
    !expected.isEmpty && abs(current.midX - expected.midX) < 2
      && abs(current.midY - expected.midY) < 2 && abs(current.width - expected.width) < 3
  }
}
