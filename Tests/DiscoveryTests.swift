import CoreGraphics
import Foundation

// Isolated fixtures only. No AX permission, live status items or screen captures.
@main struct DiscoveryTests {
  private static func image(
    alpha: CGImageAlphaInfo, order: CGImageByteOrderInfo, visibleAt offset: Int? = nil, padding: UInt8 = 255
  ) -> CGImage {
    // Three pixels per row, padded to 16 bytes. The padding is deliberately
    // nonzero to expose a false positive when scanning all provider bytes.
    var data = Data(repeating: 0, count: 32)
    data[15] = padding
    data[31] = padding
    if let offset { data[16 + 8 + offset] = 255 }
    return CGImage(
      width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: order.rawValue | alpha.rawValue),
      provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false,
      intent: .defaultIntent)!
  }

  static func main() {
    var backoff = ScanBackoff()
    let origin = ContinuousClock.now
    let item = ProcessInfoItem(pid: 1, bundle: "one", name: "One")
    backoff.record(item, at: origin)
    precondition(backoff.skips(item))
    precondition(!backoff.skips(ProcessInfoItem(pid: 1, bundle: "two", name: "Two")))
    for id in 2...10_000 {
      let app = ProcessInfoItem(pid: pid_t(id), bundle: "example", name: "Example")
      let now = origin + .seconds(id - 1)
      backoff.expire(at: now)
      backoff.record(app, at: now)
      precondition(backoff.count <= 30)
    }
    backoff.expire(at: origin + .seconds(10_029))
    precondition(backoff.count == 0)
    print("PASS · 一万个模拟超时进程，过期记录回收且 PID 复用不误判")

    for (alpha, order, offset) in [
      (CGImageAlphaInfo.premultipliedFirst, CGImageByteOrderInfo.order32Little, 3),
      (.premultipliedLast, .order32Big, 3), (.premultipliedFirst, .order32Big, 0),
      (.premultipliedLast, .order32Little, 0),
    ] {
      let empty = image(alpha: alpha, order: order)
      let visible = image(alpha: alpha, order: order, visibleAt: offset)
      let zeroPadded = image(alpha: alpha, order: order, padding: 0)
      precondition(Snapshots.pixelHash(empty) == Snapshots.pixelHash(zeroPadded))
      precondition(Snapshots.pixelHash(visible) != Snapshots.pixelHash(empty))
      precondition(!Snapshots.hasVisiblePixels(empty))
      precondition(Snapshots.hasVisiblePixels(visible))
    }
    print("PASS · 四种字节序与透明通道组合，忽略非零行填充并识别末行像素")

    let frame = CGRect(x: 80, y: 0, width: 24, height: 30)
    func extra(
      _ bundle: String, _ label: String, unique: Bool = true, id: String? = nil
    ) -> Item {
      Item(
        id: id ?? bundle + "#" + label, name: label, pid: 10, bundle: bundle, frame: frame,
        stable: unique, movable: Item.canMove(bundle: bundle, identifier: label, unique: unique),
        unique: unique)
    }
    let band = CGRect(x: 0, y: 0, width: 300, height: 30)
    let notch = CGRect(x: 100, y: 0, width: 100, height: 30)
    precondition(Snapshots.cropRect(frame, in: band, excluding: [notch]) == nil)
    precondition(Snapshots.cropRect(frame, in: band, excluding: []) == frame)
    let app = extra("example", "a")
    let direct = Snapshots.Candidate(pid: 10, hosted: false, frame: frame)
    let proxy = Snapshots.Candidate(pid: 20, hosted: true, frame: frame)
    let other = Snapshots.Candidate(pid: 30, hosted: false, frame: frame)
    let adjacent = Snapshots.Candidate(pid: 10, hosted: false, frame: frame.offsetBy(dx: 24, dy: 0))
    precondition(Snapshots.match(app, in: [other, adjacent]) == nil)
    precondition(Snapshots.match(app, in: [proxy, direct, adjacent]) == 1)
    precondition(Snapshots.match(app, in: [direct, proxy, direct]) == nil)
    precondition(Snapshots.match(app, in: [proxy, proxy]) == nil)
    precondition(Snapshots.match(app, in: [proxy]) == 0)
    let ambiguous = extra("example", "a", unique: false)
    precondition(Snapshots.match(ambiguous, in: [proxy]) == nil)
    precondition(Layout.reusableIcons(previous: [ambiguous], current: [app]).isEmpty)
    let recycled = extra("other", "a", id: app.id)
    precondition(Layout.reusableIcons(previous: [recycled], current: [app]).isEmpty)
    print("PASS · 独立窗口优先，拒绝同位歧义窗口、相邻窗口和已换归属的缓存")

    // Real window layers of a menu, an NSPopover under a status item and a panel.
    let bands = [CGRect(x: 0, y: 0, width: 900, height: 30), CGRect(x: 900, y: 0, width: 900, height: 24)]
    func window(_ id: Int, _ layer: Int, _ box: CGRect, pid: pid_t = 10) -> [String: Any] {
      [
        kCGWindowNumber as String: CGWindowID(id), kCGWindowOwnerPID as String: pid,
        kCGWindowLayer as String: layer,
        kCGWindowBounds as String: box.dictionaryRepresentation as NSDictionary,
      ]
    }
    let popover = CGRect(x: 40, y: 27, width: 200, height: 160)
    let windows = [
      window(1, 101, CGRect(x: 500, y: 300, width: 90, height: 90)), window(2, 25, popover),
      window(3, 3, popover), window(4, 25, frame), window(5, 25, CGRect(x: 80, y: 0, width: 24, height: 38)),
      window(6, 0, popover), window(7, 25, popover.offsetBy(dx: 0, dy: 60)),
      window(8, 3, popover.offsetBy(dx: 300, dy: 0)), window(9, 25, popover, pid: 11),
    ]
    precondition(Discovery.popups(in: windows, pid: 10, under: frame.midX, bands: bands) == [1, 2, 3])
    precondition(Discovery.popups(in: windows, pid: 10, under: frame.midX, bands: []) == [1])
    precondition(Discovery.panels(in: windows, under: frame.midX, bands: bands) == [2, 3, 9])
    precondition(Discovery.panels(in: windows, under: 1000, bands: bands).isEmpty)
    let polls = [0, 9.9, 10, 60, 7200].map { Interaction.popupPoll(openFor: $0) }
    precondition(polls == [0.2, 0.2, 1, 2, 2])
    print("PASS · 识别与状态项同层的弹出面板，排除状态项、普通窗口和远处窗口，久开后降低检查频率")

    let system = "com.apple.systemuiserver"
    for name in ["Siri", "com.apple.menuextra.siri"] {
      let siri = extra(system, name)
      precondition(siri.requiresAXPress && !siri.isSystemIndicator && !siri.movable)
    }
    precondition(extra(system, "Clock").isSystemIndicator)
    precondition(extra("com.apple.controlcenter", "com.apple.menuextra.siri").isSystemIndicator)
    precondition(!extra("example", "Siri").requiresAXPress)
    let appID = "com.bjango.istatmenus.status"
    let process = ProcessInfoItem(pid: 10, bundle: appID, name: "iStat Menus")
    let labels = ["com.bjango.istatmenus.cpu", "com.bjango.istatmenus.network"]
    let modules = process.identify(labels.map { ($0, frame) }).map(\.item)
    precondition(modules.map(\.id) == labels.map { appID + "#" + $0 })
    precondition(modules.allSatisfy { $0.unique && $0.movable })
    let repeated = process.identify([("duplicate", nil), ("duplicate", frame)])
    precondition(repeated.count == 1 && repeated[0].index == 1)
    precondition(!repeated[0].item.unique && !repeated[0].item.movable)
    precondition(repeated[0].item.id.hasPrefix("session:"))
    let markers = Boundaries(
      a: frame.offsetBy(dx: -40, dy: 0), b: frame.offsetBy(dx: 40, dy: 0),
      entry: frame.offsetBy(dx: 80, dy: 0))
    var layout = Layout()
    layout.register(modules, bounds: markers)
    layout.resetOrder(modules + modules)
    precondition(layout.strip(modules).map(\.id) == modules.map(\.id))
    precondition(layout.persisted.rules.count == 2)
    for gap in [CGFloat.nan, .infinity, -12, 999] {
      precondition(Geometry.cellWidth(24, gap: gap) == Geometry.cellWidth(24, gap: 4))
    }
    precondition(Geometry.cellWidth(24, gap: 0) == 34)
    precondition(Geometry.cellWidth(24, gap: 10) == 44)
    print("PASS · Siri 专属 AX 动作、系统保留项、多模块菜单栏图标重排与去重")
  }
}
