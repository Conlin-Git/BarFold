import CoreGraphics
import Foundation

let a = CGRect(x: 200, y: 0, width: 16, height: 24)
let b = CGRect(x: 340, y: 0, width: 16, height: 24)
let c = CGRect(x: 385, y: 0, width: 24, height: 24)
let bounds = Boundaries(a: a, b: b, entry: c)
let displays = [
  CGRect(x: 0, y: 0, width: 1728, height: 1117),
  CGRect(x: -1920, y: -180, width: 1920, height: 1080),
]
precondition(Interaction.entryVisible(c.offsetBy(dx: 0, dy: 1093), on: displays) == true)
precondition(Interaction.entryVisible(c.offsetBy(dx: -1000, dy: 876), on: displays) == true)
precondition(Interaction.entryVisible(c.offsetBy(dx: -1000, dy: 1093), on: displays) == false)
precondition(Interaction.entryVisible(c.offsetBy(dx: -4000, dy: 1093), on: displays) == false)
precondition(Interaction.entryVisible(.zero, on: displays) == nil)
precondition(Interaction.entryVisible(c, on: []) == nil)
print("PASS · 入口可见性覆盖主屏、错位副屏、屏幕外与暂缺位置")
precondition(bounds.valid)
precondition(bounds.matches(bounds))
precondition(!bounds.matches(Boundaries(a: a, b: b, entry: c.offsetBy(dx: 5, dy: 0))))
precondition(!bounds.matches(Boundaries(a: a.offsetBy(dx: -2000, dy: 0), b: b, entry: c)))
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
data.register(group, bounds: bounds)
precondition(data.ordered(group, in: .folded).map(\.id) == ["b", "c"])
data.move("c", onto: "b")
precondition(data.ordered(group, in: .folded).map(\.id) == ["c", "b"])
data.register([item("c", 445)], bounds: bounds)
precondition(data.rules.first { $0.id == "c" }?.zone == .pinned)
precondition(data.rules.count == 3)
data.register(group, bounds: bounds)
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: tmp) }
let file = tmp.appendingPathComponent("layout.json")
try data.save(file)
let saved = try Layout.load(file)
precondition(saved.rules.count == 3)
try data.save(file)
precondition(!FileManager.default.fileExists(atPath: file.appendingPathExtension("bak").path))
var changed = data
changed.rules[0].name = "改名"
try changed.save(file)
let last = try Layout.load(file)
precondition(last == changed.persisted && last != saved)
try changed.save(file)
try Data("broken".utf8).write(to: file)
let fallback = try Layout.load(file)
precondition(saved == fallback)
print("PASS · 内容相同不写盘，临时规则不持久化，保留上一次不同的有效布局")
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
    precondition(screen.contains(frame) && frame.maxY == 744)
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

let cc = "com.apple.controlcenter"
for (key, title) in [
  ("wifi", "Wi-Fi"), ("battery", "电池"), ("controlcenter", "控制中心"), ("clock", "日期与时间"),
] {
  let identifier = "com.apple.menuextra." + key
  precondition(Item.displayName(bundle: cc, identifier: identifier, fallback: "控制中心 · 9") == title)
  precondition(
    Item.canMove(bundle: cc, identifier: identifier, unique: true)
      == (key == "wifi" || key == "battery"))
  precondition(!Item.canMove(bundle: cc, identifier: identifier, unique: false))
}
precondition(!Item.canMove(bundle: cc, identifier: "com.apple.menuextra.siri", unique: true))
precondition(!Item.canMove(bundle: cc, identifier: "unknown", unique: true))
precondition(
  Item.displayName(bundle: "com.apple.TextInputMenuAgent", identifier: "", fallback: "unknown")
    == "输入法")
precondition(Item.displayName(bundle: "org.example", identifier: "wifi", fallback: "应用") == "应用")
print("PASS · 稳定名称、固定系统项与不明确身份保护")

var edits = saved
edits.rules[0].name = "过期名称"
edits.register(group, bounds: bounds)
precondition(edits.rules[0].name == "a")
edits.move("c", onto: "b")
precondition(edits.ordered(group, in: .folded).map(\.id) == ["b", "c"])
edits.move("b", onto: "c")
precondition(edits.ordered(group, in: .folded).map(\.id) == ["c", "b"])
edits.resetOrder([group[1], group[2]])
precondition(edits.rules.map(\.id) == ["b", "c", "a", "session:4321:2"])
precondition(edits.ordered(group, in: .hidden).map(\.id) == ["a"])
let swapped = [item("c", 218), item("b", 265)]
precondition(
  Interaction.confirmMove(group[1], target: group[2], zone: .folded, in: swapped, bounds: bounds))
precondition(
  Interaction.confirmMove(group[2], target: group[1], zone: .folded, in: swapped, bounds: bounds))
precondition(
  !Interaction.confirmMove(group[1], target: group[2], zone: .folded, in: group, bounds: bounds))
precondition(
  !Interaction.confirmMove(
    group[1], target: group[2], zone: .folded, in: swapped + [item("d", 239)], bounds: bounds))
precondition(
  !Interaction.confirmMove(group[1], target: group[2], zone: .pinned, in: swapped, bounds: bounds))
precondition(
  !Interaction.confirmMove(
    group[1], target: group[2], zone: .folded, in: [group[1]], bounds: bounds))
print("PASS · 布局排序、离线项保留、拖动后核对目标位置和邻居")

let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
let actual = Geometry.anchor(
  screen: primary, pointer: CGPoint(x: 1506, y: 1100), height: Geometry.stripHeight, width: 554,
  top: 33)
precondition(actual == CGRect(x: 1174, y: 1048, width: 554, height: 36))
precondition(Geometry.cellWidth(24, gap: 4) == 38)
precondition(Geometry.cellWidth(18, gap: 4) == 32)
precondition(Geometry.cellWidth(30, gap: 4) == 44)
precondition(Geometry.cellWidth(38, gap: 4) == 36)
precondition(Geometry.cellWidth(46, gap: 4) == 44)
let indicator = Item(
  id: cc + "#com.apple.menuextra.audiovideo", name: "音视频控制",
  pid: 1, bundle: cc, frame: group[1].frame, stable: true, movable: false, unique: true)
var display = Layout()
display.register(group + [indicator], bounds: bounds)
precondition(display.strip(group + [indicator]).map(\.id) == ["b", "c"])
print("PASS · 实机浮条贴边、36 点高度、原生图标宽度")

let marker = CGRect(x: -874, y: 0, width: 32, height: 33)
precondition(Interaction.collapsedZone(marker.offsetBy(dx: -41, dy: 0), left: marker) == .hidden)
precondition(Interaction.collapsedZone(marker.offsetBy(dx: 41, dy: 0), left: marker) == .folded)
precondition(Interaction.collapsedZone(marker, left: nil) == .hidden)
precondition(Interaction.collapsedZone(marker, left: bounds.a) == .hidden)
precondition(Interaction.collapsedZone(bounds.entry, left: marker) == .pinned)
print("PASS · 折叠期间新图标分区与不确定位置保护")

let topScreen = CGRect(x: -1440, y: 180, width: 1440, height: 900)
for point in [CGPoint(x: -1440, y: 1080), CGPoint(x: -1, y: 1047)] {
  precondition(Interaction.inMenuBar(point, screen: topScreen, height: 33))
}
for point in [
  CGPoint(x: -1441, y: 1080), CGPoint(x: 0, y: 1080), CGPoint(x: -50, y: 1081),
  CGPoint(x: -50, y: 1046),
] {
  precondition(!Interaction.inMenuBar(point, screen: topScreen, height: 33))
}
// macOS 26 外接屏实测：菜单栏 30 点，NSStatusBar.thickness 仍为 22。
let external = CGRect(x: 0, y: 0, width: 1920, height: 1080)
func barHeight(_ visibleTop: CGFloat, safeTop: CGFloat = 0) -> CGFloat {
  Interaction.menuBarHeight(
    screen: external, visible: CGRect(x: 0, y: 0, width: 1920, height: visibleTop),
    safeTop: safeTop, thickness: 22)
}
precondition(barHeight(1050) == 30 && barHeight(1056) == 24 && barHeight(1047, safeTop: 32) == 33)
precondition(barHeight(1080) == 22 && barHeight(1080, safeTop: 32) == 32)
precondition(barHeight(.infinity) == 22 && barHeight(500) == 22)
precondition(Interaction.inMenuBar(CGPoint(x: 900, y: 1052), screen: external, height: barHeight(1050)))
precondition(!Interaction.inMenuBar(CGPoint(x: 900, y: 1049), screen: external, height: barHeight(1050)))
precondition(Interaction.normalLeaveDelay == 0.2)
precondition(Interaction.stripFade == 0.15)
for (time, opacity) in [(-0.01, 1.0), (0, 1), (0.0375, 0.75), (0.075, 0.5), (0.15, 0), (0.2, 0)] {
  precondition(abs(Interaction.stripOpacity(elapsed: time) - opacity) < 0.00001)
}
print("PASS · 顶边悬停、多屏边界、普通模式移出缓冲、浮条线性淡出")

for interval in [0.2, 0.5] {
  var travel = Dwell()
  for index in 0...12 {
    let pt = CGPoint(x: 300 + index, y: 16)
    precondition(!travel.fire(true, now: Double(index) * 0.05, interval: interval, point: pt))
  }
  let stop = CGPoint(x: 312, y: 16)
  precondition(!travel.fire(true, now: 0.59 + interval, interval: interval, point: stop))
  precondition(travel.fire(true, now: 0.60 + interval, interval: interval, point: stop))
  precondition(!travel.fire(true, now: 2, interval: interval, point: .zero))
  precondition(!travel.fire(false, now: 3, interval: interval, point: stop))
  precondition(!travel.fire(true, now: 4, interval: interval, point: stop))
  precondition(travel.fire(true, now: 4 + interval, interval: interval, point: stop))
}
print("PASS · 移动途中不触发、停稳后计时、收起后移出才能重新悬停")

var pending = Dwell()
precondition(!pending.fire(true, now: 1.04, interval: 0.2, point: .zero, idle: 0.04))
precondition(!pending.fire(true, now: 1.19, interval: 0.2, point: .zero, idle: 0.19))
precondition(abs((pending.remaining(at: 1.19, interval: 0.2) ?? 0) - 0.01) < 0.00001)
precondition(pending.fire(true, now: 1.2, interval: 0.2, point: .zero))
precondition(pending.remaining(at: 1.2, interval: 0.2) == nil)
for invalid in [Double.infinity, .nan, -1, 10] {
  pending.reset()
  precondition(!pending.fire(true, now: 4, interval: 0.5, idle: invalid))
  precondition(pending.remaining(at: 4, interval: 0.5) == 0.5)
}
print("PASS · 悬停计入最近一次移动至采样的时间，忽略过期时间")

let pinnedIcon = item("menu.wifi", 490)
let foldedIcon = item("menu.mail", 280)
let restartedIcon = Item(
  id: pinnedIcon.id, name: "Wi-Fi", pid: 212, bundle: pinnedIcon.bundle, frame: pinnedIcon.frame,
  stable: true, movable: true, unique: true)
let ambiguousIcon = Item(
  id: "session:4321:0", name: "Unknown", pid: 4321, bundle: "test", frame: foldedIcon.frame,
  stable: false, movable: false, unique: false)
let cacheItems = [pinnedIcon, foldedIcon, ambiguousIcon]
precondition(
  Layout.reusableIcons(previous: cacheItems, current: cacheItems) == [pinnedIcon.id, foldedIcon.id])
precondition(
  Layout.reusableIcons(previous: cacheItems, current: [restartedIcon, foldedIcon]) == [foldedIcon.id])
precondition(Layout.reusableIcons(previous: cacheItems, current: []).isEmpty)
print("PASS · 保留常驻和收纳图标，排除退出、重启和身份不明确的项目")

for minX in [-1728.0, 0, 1920] {
  let display = CGRect(x: minX, y: 0, width: 1728, height: 1117)
  let open = CGRect(x: minX + 900, y: 0, width: 24, height: 24)
  precondition(Interaction.unfolded(open, on: display))
  precondition(!Interaction.unfolded(open.offsetBy(dx: -1100, dy: 0), on: display))
  precondition(!Interaction.unfolded(open.offsetBy(dx: 1100, dy: 0), on: display))
}
print("PASS · 左侧、主屏和右侧显示器按各自边界判断图标是否已展开")

for origin in [-1920.0, 0.0, 1728.0] {
  let bar = CGRect(x: origin, y: -300, width: 1920, height: 33)
  let menu = Interaction.titleRegion(on: bar, menuWidth: 460)
  precondition(menu.minX == origin && menu.maxX == origin + 460)
  precondition(!Interaction.blank(CGPoint(x: origin + 320, y: -288), on: bar, excluding: [menu]))
  precondition(Interaction.blank(CGPoint(x: origin + 660, y: -288), on: bar, excluding: [menu]))
  precondition(Interaction.titleRegion(on: bar, menuWidth: .nan).width == 600)
  precondition(Interaction.titleRegion(on: bar, menuWidth: 5000) == bar)
}
print("PASS · 副屏菜单标题按相对宽度排除，左右显示器和异常尺寸")

for cycle in 0..<10_000 {
  var lifetime = MenuLifetime()
  let start = Double(cycle * 100)
  let delay = Double(5 + cycle % 12 * 5)
  let usesWindow = cycle.isMultiple(of: 2)
  precondition(lifetime.update(popup: usesWindow, selected: !usesWindow, now: start, delay: delay) == .open)
  precondition(lifetime.update(popup: false, selected: false, now: start + 1, delay: delay) == .countdown)
  precondition(lifetime.update(popup: usesWindow, selected: !usesWindow, now: start + delay, delay: delay) == .open)
  precondition(lifetime.update(popup: false, selected: false, now: start + delay + 1, delay: delay) == .countdown)
  precondition(lifetime.update(popup: false, selected: false, now: start + 2 * delay, delay: delay) == .countdown)
  precondition(lifetime.update(popup: false, selected: false, now: start + 2 * delay + 1, delay: delay) == .done)
}
print("PASS · 一万轮原生菜单和辅助功能选中状态重开，覆盖 5–60 秒所有刻度")

precondition(Interaction.delay(2) == 2)
precondition([0, 3, 6].map { Interaction.refreshDelay(unchanged: $0, hovering: false, lowPower: false) } == [2, 5, 10])
precondition(Interaction.refreshDelay(unchanged: 8, hovering: true, lowPower: true) == 4)
precondition(Interaction.fallbackBounds(width: 1440, height: 24, offsets: [500, 300, 100],
  origin: CGPoint(x: -1440, y: -40))?.entry.origin == CGPoint(x: -100, y: -40))

var swipe = ScrollGesture()
precondition(swipe.feed(0, precise: true, began: true, now: 1) == nil)
precondition(swipe.feed(5, precise: true, began: false, now: 1.02) == nil)
precondition(swipe.feed(-2, precise: true, began: false, now: 1.03) == nil, "反向轻触不应累计")
precondition(swipe.feed(7, precise: true, began: false, now: 1.04) == nil)
precondition(swipe.feed(6, precise: true, began: false, now: 1.06) == .down)
for i in 0..<20 {
  precondition(swipe.feed(-30, precise: true, began: false, now: 1.08 + Double(i) * 0.02) == nil, "一次手势只响应一次")
}
precondition(swipe.feed(-14, precise: true, began: true, now: 1.6) == .up)
precondition(swipe.feed(.nan, precise: true, began: true, now: 1.7) == nil)
var wheel = ScrollGesture()
precondition(wheel.feed(0.1, precise: false, began: false, now: 5) == .down)
precondition(wheel.feed(-1, precise: false, began: false, now: 5.2) == nil)
precondition(wheel.feed(-1, precise: false, began: false, now: 5.6) == .up)
print("PASS · 触控板和滚轮每次手势只展开或收起一次，忽略抖动、余量和异常值")
