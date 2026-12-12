import CoreGraphics
import Foundation

enum BarTrigger: String, CaseIterable, Identifiable {
  case icon = "点击 BarFold 菜单栏图标"
  case click = "点击系统菜单栏空白处"
  case hover = "光标进入系统菜单栏空白处停留 0.5 秒"
  var id: Self { self }
}

struct Interaction {
  static func delay(_ seconds: Double) -> Double {
    seconds < 5 || !seconds.isFinite ? 15 : min(60, seconds.rounded())
  }
  static func hoverTime(normal: Bool, trigger: BarTrigger) -> TimeInterval? {
    normal ? 0.2 : (trigger == .hover ? 0.5 : nil)
  }
  static func permitsClick(normal: Bool, trigger: BarTrigger, onEntry: Bool) -> Bool {
    onEntry || (!normal && trigger == .click)
  }
  static func blank(_ point: CGPoint, on band: CGRect, excluding regions: [CGRect]) -> Bool {
    band.contains(point) && !regions.contains { $0.insetBy(dx: -2, dy: -2).contains(point) }
  }
  // The accessibility frame may omit the horizontal padding of the status window.
  static func matchesIcon(_ frame: CGRect, _ window: CGRect) -> Bool {
    frame.width > 1 && window.width > 1 && window.height > 1 && abs(frame.midX - window.midX) <= 3
      && abs(frame.midY - window.midY) <= 6 && abs(frame.width - window.width) <= 18
      && abs(frame.height - window.height) <= 12
  }
  static func visibleIcon(_ frame: CGRect, in band: CGRect) -> CGRect? {
    guard frame.width >= 6, frame.width <= 300, frame.height >= 8,
      frame.minX >= band.minX, frame.maxX <= band.maxX,
      abs(frame.midY - band.midY) <= 6, frame.height <= band.height + 6
    else { return nil }
    let result = frame.intersection(band)
    return result.height >= 8 ? result : nil
  }
  static func fallbackBounds(width: CGFloat, height: CGFloat, offsets: [CGFloat]) -> Boundaries? {
    guard offsets.count == 3, offsets.allSatisfy({ $0 > 0 && $0 < width }), offsets[0] > offsets[1],
      offsets[1] > offsets[2]
    else { return nil }
    let rects = offsets.map { CGRect(x: width - $0, y: 0, width: 16, height: height) }
    let value = Boundaries(a: rects[0], b: rects[1], entry: rects[2])
    return value.valid ? value : nil
  }
}

struct Dwell {
  private var start: TimeInterval?
  private var latched = false
  mutating func reset() {
    start = nil
    latched = false
  }
  mutating func suppress() {
    start = nil
    latched = true
  }
  mutating func fire(_ eligible: Bool, now: TimeInterval, interval: TimeInterval?) -> Bool {
    guard eligible, let interval else {
      reset()
      return false
    }
    guard !latched else { return false }
    guard let start else {
      self.start = now
      return false
    }
    if now - start + 0.00001 >= interval {
      suppress()
      return true
    }
    return false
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
