import CoreGraphics
import Foundation

enum BarTrigger: String, CaseIterable, Identifiable {
  case icon = "点击 BarFold 菜单栏图标"
  case click = "点击系统菜单栏空白处"
  case hover = "光标进入系统菜单栏空白处停留 0.5 秒"
  var id: Self { self }
}

struct Interaction {
  static let pointerPoll: TimeInterval = 0.05
  static let normalLeaveDelay: TimeInterval = 0.2
  static let stripFade: TimeInterval = 0.15

  // AppKit status windows and screen frames both use global screen coordinates.
  static func entryVisible(_ frame: CGRect, on screens: [CGRect]) -> Bool? {
    guard !screens.isEmpty, !frame.isEmpty, frame.midX.isFinite, frame.maxY.isFinite else {
      return nil
    }
    return screens.contains {
      $0.minX <= frame.midX && frame.midX < $0.maxX && abs($0.maxY - frame.maxY) < 100
    }
  }

  static func refreshDelay(unchanged: Int, hovering: Bool, lowPower: Bool) -> Int {
    let base = hovering || unchanged < 3 ? 2 : (unchanged < 6 ? 5 : 10)
    return lowPower ? base * 2 : base
  }

  static func stripOpacity(elapsed: TimeInterval) -> CGFloat {
    min(1, max(0, 1 - elapsed / stripFade))
  }

  // NSStatusBar.thickness stays 22 while the menu bar itself can be taller,
  // for example 30 points on macOS 26. The visible frame starts below the bar.
  static func menuBarHeight(
    screen: CGRect, visible: CGRect, safeTop: CGFloat, thickness: CGFloat
  ) -> CGFloat {
    let measured = screen.maxY - visible.maxY
    return max(safeTop, thickness, measured.isFinite && measured < 100 ? measured : 0)
  }

  static func inMenuBar(_ point: CGPoint, screen: CGRect, height: CGFloat) -> Bool {
    // AppKit can report the exact top edge, which CGRect.contains excludes.
    point.x >= screen.minX && point.x < screen.maxX
      && point.y <= screen.maxY && point.y >= screen.maxY - height
  }

  // A collapsed bar puts both groups off the left edge. Never infer membership
  // in the visible strip if its boundary is still in transition.
  static func collapsedZone(_ icon: CGRect, left: CGRect?, screenMinX: CGFloat = 0) -> Zone {
    guard icon.maxX <= screenMinX else { return .pinned }
    guard let left, left.maxX <= screenMinX, icon.minX >= left.maxX - 1 else { return .hidden }
    return .folded
  }
  static func confirmMove(
    _ source: Item, target: Item?, zone: Zone, in items: [Item],
    bounds: Boundaries
  ) -> Bool {
    guard bounds.valid,
      let moved = items.first(where: {
        $0.id == source.id && $0.pid == source.pid && $0.unique
      }), bounds.zone(moved.frame.midX) == zone
    else { return false }
    guard let target else { return true }
    guard
      let next = items.first(where: {
        $0.id == target.id && $0.pid == target.pid && $0.unique
      }), bounds.zone(next.frame.midX) == zone
    else { return false }
    let sorted = items.sorted { $0.frame.midX < $1.frame.midX }
    guard let src = sorted.firstIndex(of: moved), let dst = sorted.firstIndex(of: next) else {
      return false
    }
    return src - dst == (source.frame.midX < target.frame.midX ? 1 : -1)
  }
  static func delay(_ seconds: Double) -> Double {
    seconds < 2 || !seconds.isFinite ? 15 : min(60, seconds.rounded())
  }
  static func hoverTime(normal: Bool, trigger: BarTrigger) -> TimeInterval? {
    normal ? 0.2 : (trigger == .hover ? 0.5 : nil)
  }
  static func permitsClick(normal: Bool, trigger: BarTrigger, onEntry: Bool) -> Bool {
    onEntry || (!normal && trigger == .click)
  }
  // Icons the notch hides even while the bar is folded. Folded icons only matter
  // when they unfold into the menu bar instead of the strip.
  static func covered(_ items: [Item], by notch: CGRect, bounds: Boundaries, folded: Bool) -> [Item] {
    items.filter { item in
      let zone = bounds.zone(item.frame.midX)
      return (zone == .pinned || (folded && zone == .folded))
        && item.frame.intersection(notch).width > item.frame.width / 3
    }
  }
  static func blank(_ point: CGPoint, on band: CGRect, excluding regions: [CGRect]) -> Bool {
    band.contains(point) && !regions.contains { $0.insetBy(dx: -2, dy: -2).contains(point) }
  }
  static func titleRegion(on band: CGRect, menuWidth: CGFloat?) -> CGRect {
    // AX describes the active menu bar. Its global x coordinate is not the
    // width to exclude on a different display (which may have a negative x).
    let fallback = min(600, band.width * 0.46)
    let width = menuWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? fallback
    return CGRect(x: band.minX, y: band.minY, width: min(band.width, max(72, width)), height: band.height)
  }
  // The accessibility frame may omit the horizontal padding of the status window.
  static func matchesIcon(_ frame: CGRect, _ window: CGRect) -> Bool {
    frame.width > 1 && window.width > 1 && window.height > 1 && abs(frame.midX - window.midX) <= 3
      && abs(frame.midY - window.midY) <= 6 && abs(frame.width - window.width) <= 18
      && abs(frame.height - window.height) <= 12
  }
  // Folded icons sit left of the entry's display. On a display that is not the
  // leftmost one, those positions belong to a neighbour and are not negative.
  static func unfolded(_ icon: CGRect, on display: CGRect) -> Bool {
    icon.minX >= display.minX && icon.maxX <= display.maxX
  }
  // A popover keeps the level of the status item it hangs from, and a panel may
  // sit even lower. Up to that level, only the place below the icon tells an
  // open interface apart from the status items and from ordinary windows.
  static func hangs(_ box: CGRect, layer: Int, under x: CGFloat, bands: [CGRect]) -> Bool {
    layer > CGWindowLevelForKey(.normalWindow) && layer <= CGWindowLevelForKey(.statusWindow)
      && box.width >= 20 && box.height >= 20 && x >= box.minX - 40 && x <= box.maxX + 40
      && bands.contains { band in
        x >= band.minX && x < band.maxX && box.minY > band.midY && box.minY < band.maxY + 24
      }
  }
  // A menu closes soon. A popover can stay open for hours, so look less often.
  static func popupPoll(openFor elapsed: TimeInterval) -> TimeInterval {
    elapsed < 10 ? 0.2 : (elapsed < 60 ? 1 : 2)
  }
  static func visibleIcon(_ frame: CGRect, in band: CGRect) -> CGRect? {
    guard frame.width >= 6, frame.width <= 300, frame.height >= 8,
      frame.minX >= band.minX, frame.maxX <= band.maxX,
      abs(frame.midY - band.midY) <= 6, frame.height <= band.height + 6
    else { return nil }
    let result = frame.intersection(band)
    return result.height >= 8 ? result : nil
  }
  static func fallbackBounds(width: CGFloat, height: CGFloat, offsets: [CGFloat], origin: CGPoint = .zero) -> Boundaries? {
    guard offsets.count == 3, offsets.allSatisfy({ $0 > 0 && $0 < width }), offsets[0] > offsets[1],
      offsets[1] > offsets[2]
    else { return nil }
    let rects = offsets.map { CGRect(x: origin.x + width - $0, y: origin.y, width: 16, height: height) }
    let value = Boundaries(a: rects[0], b: rects[1], entry: rects[2])
    return value.valid ? value : nil
  }
}

struct Dwell {
  private var start: TimeInterval?
  private(set) var latched = false
  private var anchor: CGPoint?
  mutating func reset() {
    start = nil
    anchor = nil
    latched = false
  }
  mutating func suppress() {
    start = nil
    anchor = nil
    latched = true
  }
  func remaining(at now: TimeInterval, interval: TimeInterval) -> TimeInterval? {
    start.map { max(0, $0 + interval - now) }
  }
  mutating func fire(
    _ eligible: Bool, now: TimeInterval, interval: TimeInterval?, point: CGPoint? = nil,
    idle: TimeInterval = 0
  ) -> Bool {
    guard eligible, let interval else {
      reset()
      return false
    }
    guard !latched else { return false }
    // Dwell starts when the pointer settles. Travelling across an empty bar
    // must not open it. Moving after a manual dismissal keeps the latch intact.
    guard let start, anchor == point else {
      anchor = point
      // Credit only movement observed within this polling interval. Stale
      // timestamps after a mode change must never bypass the dwell threshold.
      self.start = now - ((0...Interaction.pointerPoll).contains(idle) ? idle : 0)
      return false
    }
    if now - start + 0.00001 >= interval {
      suppress()
      return true
    }
    return false
  }
}

// One trackpad swipe or turn of the wheel opens or closes the bar at most once.
struct ScrollGesture {
  enum Direction { case down, up }
  private var total: CGFloat = 0
  private var fired = false
  private var last: TimeInterval?
  // A positive delta means the fingers or the wheel moved towards the user.
  mutating func feed(_ delta: CGFloat, precise: Bool, began: Bool, now: TimeInterval) -> Direction? {
    // A mouse wheel reports no phases. A pause separates its turns.
    if began || last.map({ now - $0 > 0.35 }) != false {
      total = 0
      fired = false
    }
    last = now
    guard !fired, delta.isFinite, delta != 0 else { return nil }
    if (delta < 0) != (total < 0) { total = 0 }
    total += delta
    // The slowest step of a wheel is a tenth of a line.
    guard abs(total) >= (precise ? 12 : 0.09) else { return nil }
    fired = true
    return total > 0 ? .down : .up
  }
}

struct MenuLifetime {
  enum Phase { case waiting, open, countdown, done }
  private(set) var sawPopup = false
  private var sawSelection = false
  private var closedAt: TimeInterval?
  mutating func update(popup: Bool, selected: Bool?, now: TimeInterval, delay: TimeInterval)
    -> Phase
  {
    sawPopup = sawPopup || popup
    sawSelection = sawSelection || selected == true
    if popup || (!sawPopup && selected == true) {
      closedAt = nil
      return .open
    }
    guard sawPopup || sawSelection else { return .waiting }
    if !sawPopup && selected == nil {
      closedAt = nil
      return .waiting
    }
    if closedAt == nil { closedAt = now }
    return now - (closedAt ?? now) >= delay ? .done : .countdown
  }
}
