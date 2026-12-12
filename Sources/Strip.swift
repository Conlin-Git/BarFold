import AppKit
import SwiftUI

final class StripPanel: NSPanel {
  weak var owner: Coordinator?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func keyDown(with event: NSEvent) {
    guard let app = owner, app.state == .floating, !app.stripItems.isEmpty else { return }
    switch event.keyCode {
    case 123: app.focused = max(0, app.focused - 1)
    case 124: app.focused = min(app.stripItems.count - 1, app.focused + 1)
    case 36, 76: app.activate(app.stripItems[app.focused])
    case 53: app.collapse()
    default: super.keyDown(with: event)
    }
  }
}

extension Coordinator {
  func reveal(hover: Bool = false) {
    updatePermissions()
    guard state == .closed else { return }
    let hidden = layout.ordered(items, in: .folded)
    if ax && !defaults.bool(forKey: "normal") && !hidden.isEmpty {
      showStrip(hidden, hover: hover)
    } else {
      cancelJobs()
      narrow()
      widen(a)
      state = .normal
      normalArmed = true
      verifyEntry()
    }
  }
  private func showStrip(_ hidden: [Item], hover: Bool) {
    let mouse = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    else { return }
    stripItems = hidden
    focused = 0
    let p =
      panel
      ?? StripPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
    panel = p
    p.owner = self
    p.level = .popUpMenu
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    p.contentView = NSHostingView(rootView: StripView(model: self))
    let width = hidden.reduce(CGFloat(56)) {
      $0 + max(28, $1.frame.width) + defaults.double(forKey: "gap")
    }
    let rect = Geometry.anchor(
      screen: screen.frame, pointer: mouse, height: 38, width: width,
      top: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness))
    p.setFrame(rect, display: true)
    p.orderFrontRegardless()
    if !hover { p.makeKey() }
    state = .floating
    takeSnapshots(hidden, live: true)
  }
  func takeSnapshots(_ targets: [Item], live: Bool) {
    snapshotJob?.cancel()
    guard capture && ax else { return }
    let scale = entry.button?.window?.backingScaleFactor ?? 2
    let ticket = serial
    snapshotJob = Task {
      repeat {
        let fresh =
          live
          ? await discovery.scan(
            ProcessInfoItem.running().filter { p in targets.contains { $0.pid == p.pid } },
            y: targets.first?.frame.midY ?? 0) : targets
        let values = await Snapshots.collect(
          fresh.filter { c in targets.contains { $0.id == c.id } }, scale: scale)
        guard !Task.isCancelled, ticket == serial, CGPreflightScreenCaptureAccess() else { return }
        for (id, img) in values {
          images[id] = NSImage(
            cgImage: img,
            size: NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale))
        }
        if !live { return }
        // Remove stale frames rather than displaying an outdated badge indefinitely.
        let stale = Set(targets.map(\.id)).subtracting(values.keys)
        if !stale.isEmpty {
          try? await Task.sleep(for: .seconds(4))
          guard !Task.isCancelled, ticket == serial else { return }
          for id in stale { images[id] = nil }
        }
        try? await Task.sleep(for: .seconds(3))
      } while !Task.isCancelled && state == .floating
    }
  }
  func activate(_ item: Item) {
    guard state == .floating else { return }
    cancelJobs()
    narrow()
    widen(a)
    state = .interacting
    let ticket = serial
    actionJob = Task {
      try? await Task.sleep(for: .milliseconds(280))
      guard serial == ticket, !Task.isCancelled else { return }
      let found = await discovery.scan(
        ProcessInfoItem.running().filter { $0.pid == item.pid }, y: item.frame.midY)
      guard serial == ticket, !Task.isCancelled else { return }
      guard
        let current = found.first(where: {
          $0.id == item.id && $0.unique && $0.bundle == item.bundle
        }),
        let display = NSScreen.screens.first(where: { s in
          let top = NSScreen.screens.first?.frame.maxY ?? 0
          return s.frame.contains(NSPoint(x: current.frame.midX, y: top - current.frame.midY))
        }), display.frame.contains(NSEvent.mouseLocation),
        await discovery.press(current)
      else {
        if ticket == serial { manual("请直接点击原图标，完成后点 BarFold 收起。") }
        return
      }
      var seen = false
      for _ in 0..<150 {
        try? await Task.sleep(for: .milliseconds(200))
        guard serial == ticket, !Task.isCancelled else { return }
        let active = await discovery.selected(current)
        guard serial == ticket else { return }
        if active == true { seen = true }
        if seen && active == false {
          try? await Task.sleep(for: .seconds(defaults.double(forKey: "delay")))
          guard serial == ticket, await discovery.selected(current) == false, serial == ticket
          else { return }
          collapse()
          return
        }
        if !seen && active == nil { break }
      }
      if ticket == serial { manual("菜单状态不可确认，点入口可收起。") }
    }
  }
  private func manual(_ text: String) {
    message = text
    entry.button?.toolTip = text
    state = .interacting
  }
  func tick() {
    guard supported, !menuOpen, !moving, state == .closed || state == .floating || state == .normal
    else { return }
    let mouse = NSEvent.mouseLocation
    let over = entry.button?.window?.frame.contains(mouse) ?? false
    if state == .closed && defaults.bool(forKey: "hover") && over
      && NSEvent.pressedMouseButtons == 0
    {
      if insideSince == nil { insideSince = Date() }
      if let start = insideSince, Date().timeIntervalSince(start) >= 0.5 {
        insideSince = nil
        reveal(hover: true)
      }
    } else {
      insideSince = nil
    }
    guard state == .floating || state == .normal && normalArmed else {
      outsideSince = nil
      return
    }
    let onBar = NSScreen.screens.contains {
      $0.frame.contains(mouse)
        && mouse.y >= $0.frame.maxY - max($0.safeAreaInsets.top, NSStatusBar.system.thickness) - 5
    }
    let inside =
      state == .floating && (panel?.frame.insetBy(dx: -4, dy: -7).contains(mouse) ?? false)
    if state == .normal && NSEvent.pressedMouseButtons != 0 && onBar && !over {
      normalArmed = false
      return
    }
    if onBar || inside {
      outsideSince = nil
      return
    }
    if outsideSince == nil { outsideSince = Date() }
    if let start = outsideSince, Date().timeIntervalSince(start) >= defaults.double(forKey: "delay")
    {
      collapse()
    }
  }
}
