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

for trigger in BarTrigger.allCases {
  precondition(Interaction.hoverTime(normal: true, trigger: trigger) == 0.2)
  precondition(Interaction.permitsClick(normal: false, trigger: trigger, onEntry: true))
  precondition(
    Interaction.permitsClick(normal: false, trigger: trigger, onEntry: false) == (trigger == .click)
  )
}
precondition(
  Interaction.delay(1.5) == 15 && Interaction.delay(72) == 60 && Interaction.delay(5) == 5)
precondition(Interaction.hoverTime(normal: false, trigger: .hover) == 0.5)
precondition(Interaction.hoverTime(normal: false, trigger: .icon) == nil)
let band = CGRect(x: 0, y: 0, width: 900, height: 25)
precondition(Interaction.blank(CGPoint(x: 310, y: 10), on: band, excluding: [a, b, c]))
precondition(!Interaction.blank(CGPoint(x: 200, y: 10), on: band, excluding: [a, b, c]))
precondition(!Interaction.blank(CGPoint(x: 500, y: 40), on: band, excluding: [a, b, c]))
var hover = Dwell()
precondition(!hover.fire(true, now: 1, interval: 0.2))
precondition(!hover.fire(true, now: 1.19, interval: 0.2))
precondition(hover.fire(true, now: 1.2, interval: 0.2))
precondition(!hover.fire(true, now: 1.5, interval: 0.2))
precondition(!hover.fire(false, now: 1.51, interval: 0.2))
precondition(!hover.fire(true, now: 1.6, interval: 0.5))
precondition(hover.fire(true, now: 2.1, interval: 0.5))
precondition(
  Interaction.fallbackBounds(width: 1728, height: 34, offsets: [755, 351, 313])?.valid == true)
precondition(Interaction.fallbackBounds(width: 1728, height: 34, offsets: [313, 351, 755]) == nil)
print("PASS · 三种触发、延迟迁移、重复悬停保护、菜单栏排除区域及分隔项回退")
let icon = CGRect(x: 600, y: -1, width: 32, height: 27)
precondition(Interaction.visibleIcon(icon, in: band) == icon.intersection(band))
precondition(Interaction.visibleIcon(icon.offsetBy(dx: -604, dy: 0), in: band) == nil)
precondition(Interaction.visibleIcon(icon.offsetBy(dx: 0, dy: 25), in: band) == nil)
precondition(Interaction.matchesIcon(icon, icon.insetBy(dx: -4, dy: 1)))
precondition(!Interaction.matchesIcon(icon, icon.offsetBy(dx: 28, dy: 0)))
print("PASS · 限制取图区域，排除相邻图标和越界窗口")

var tracking = MenuLifetime()
precondition(tracking.update(popup: false, selected: false, now: 0, delay: 5) == .waiting)
precondition(tracking.update(popup: true, selected: nil, now: 0.2, delay: 5) == .open)
precondition(tracking.update(popup: false, selected: nil, now: 1, delay: 5) == .countdown)
precondition(tracking.update(popup: true, selected: nil, now: 4, delay: 5) == .open)
precondition(tracking.update(popup: false, selected: nil, now: 8, delay: 5) == .countdown)
precondition(tracking.update(popup: false, selected: nil, now: 12.9, delay: 5) == .countdown)
precondition(tracking.update(popup: false, selected: nil, now: 13, delay: 5) == .done)
var axMenu = MenuLifetime()
precondition(axMenu.update(popup: false, selected: true, now: 0, delay: 15) == .open)
precondition(axMenu.update(popup: false, selected: nil, now: 20, delay: 15) == .waiting)
precondition(axMenu.update(popup: false, selected: false, now: 21, delay: 15) == .countdown)
precondition(axMenu.update(popup: false, selected: false, now: 36, delay: 15) == .done)
print("PASS · 菜单打开、关闭、再次展开、重置倒计时和未知状态")
