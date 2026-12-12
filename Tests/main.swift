import CoreGraphics
import Foundation

let a = CGRect(x: 200, y: 0, width: 16, height: 24)
let b = CGRect(x: 340, y: 0, width: 16, height: 24)
let c = CGRect(x: 385, y: 0, width: 24, height: 24)
let bounds = Boundaries(a: a, b: b, entry: c)
precondition(bounds.valid)
precondition(!Boundaries(a: b, b: a, entry: c).valid)
precondition(
  bounds.zone(111) == .hidden && bounds.zone(280) == .folded && bounds.zone(413) == .pinned)
func item(_ id: String, _ x: CGFloat) -> Item {
  Item(
    id: id, name: id, pid: 4321, bundle: "test", frame: CGRect(x: x, y: 0, width: 21, height: 24),
    stable: true, movable: true, unique: true)
}
let group = [item("a", 101), item("b", 218), item("c", 265), item("session:4321:2", 417)]
var data = Layout()
data.register(group, bounds: bounds, manual: true)
precondition(data.ordered(group, in: .folded).map(\.id) == ["b", "c"])
data.reorder("c", before: "b")
precondition(data.ordered(group, in: .folded).map(\.id) == ["c", "b"])
data.register([item("c", 445)], bounds: bounds, manual: true)
precondition(data.rules.first { $0.id == "c" }?.zone == .pinned)
precondition(data.rules.count == 3)
data.register(group, bounds: bounds, manual: true)
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: tmp) }
let file = tmp.appendingPathComponent("layout.json")
try data.save(file)
let saved = try Layout.load(file)
precondition(saved.rules.count == 3)
try data.save(file)
try Data("broken".utf8).write(to: file)
let fallback = try Layout.load(file)
precondition(saved == fallback)
data.schema = 2
let unknown = try JSONEncoder().encode(data)
precondition((try? Layout.decode(unknown)) == nil)
precondition(Geometry.reliableMatch(a, a.offsetBy(dx: 1, dy: 0)))
precondition(!Geometry.reliableMatch(a, b))
for x in [-1920.0, 0, 1920] {
  let screen = CGRect(x: x, y: -300, width: 1920, height: 1080)
  for width in [360.0, 4000] {
    let frame = Geometry.anchor(
      screen: screen, pointer: .init(x: x + 1919, y: 780), height: 38, width: width, top: 36)
    precondition(screen.contains(frame) && frame.maxY == 740)
  }
}
print("PASS · 分区、顺序、离线规则、损坏恢复、会话隔离、坐标和多屏定位")
