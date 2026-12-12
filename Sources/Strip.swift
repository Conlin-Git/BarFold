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
    case 36, 76:
      if app.stripItems.indices.contains(app.focused) { app.activate(app.stripItems[app.focused]) }
    case 53: app.collapse()
    default: super.keyDown(with: event)
    }
  }
}

extension Coordinator {
  func testEntry() {
    guard !moving && !busy else { return }
    if state == .expanded {
      expandedBounds = bounds()
      if ax && items.isEmpty && !ordinary {
        refresh(thenClose: true)
        return
      }
      if !ordinary && !layout.ordered(items, in: .folded).isEmpty { widen(b) }
      state = .closed
    }
    if state == .closed {
      reveal()
      visibleUntil = Date().addingTimeInterval(4)
    } else {
      collapse()
    }
  }
  func reveal(hover: Bool = false) {
    updatePermissions()
    guard state == .closed else { return }
    let hidden = layout.ordered(items, in: .folded)
    if ax && !defaults.bool(forKey: "normal") && !hidden.isEmpty {
      showStrip(hidden, hover: hover)
    } else {
      cancelJobs()
      narrow()
      if !ordinary { widen(a) }
      state = .normal
      normalArmed = true
      updateSymbol()
      verifyEntry()
    }
  }
  private func showStrip(_ hidden: [Item], hover: Bool) {
    let mouse =
      persistent
      ? (entry.button?.window?.frame.origin ?? NSEvent.mouseLocation) : NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    else { return }
    stripItems = hidden
    focused = hover ? -1 : 0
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
    let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    p.alphaValue = animate ? 0 : 1
    p.orderFrontRegardless()
    if animate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.12
        p.animator().alphaValue = 1
      }
    }
    if !hover { p.makeKey() }
    state = .floating
    entry.button?.highlight(true)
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
          fresh.filter { c in targets.contains { $0.id == c.id } }, scale: scale,
          visibleBand: live ? nil : menuBand, discovery: discovery)
        guard !Task.isCancelled, ticket == serial, CGPreflightScreenCaptureAccess() else { return }
        for (id, img) in values {
          images[id] = NSImage(
            cgImage: img,
            size: NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale))
        }
        if !live {
          images = images.filter { values[$0.key] != nil }
          metrics = "已识别 \(items.count) 个图标 · \(images.count) 个快照"
          return
        }
        // Retain the last verified snapshot while the original is offscreen.
        try? await Task.sleep(for: .seconds(3))
      } while !Task.isCancelled && state == .floating
    }
  }
  func activate(_ item: Item, shortcut: Bool = false, secondary: Bool = false) {
    guard state == .floating || shortcut else { return }
    cancelJobs()
    narrow()
    state = .interacting
    message = ""
    let ticket = serial
    actionJob = Task {
      var resolved: Item?
      for ms in [220, 140, 240] {
        try? await Task.sleep(for: .milliseconds(ms))
        guard serial == ticket, !Task.isCancelled else { return }
        let found = await discovery.scan(
          ProcessInfoItem.running().filter { $0.pid == item.pid && $0.bundle == item.bundle },
          y: item.frame.midY)
        guard serial == ticket, !Task.isCancelled else { return }
        resolved = found.first(where: { $0.id == item.id && $0.unique })
        if let current = resolved, current.frame.minX >= 0 { break }
      }
      guard let current = resolved else {
        manual("未能唯一确认“\(item.name)”的位置，请点击原图标。")
        return
      }
      // This is an AX action on a resolved element, never a coordinate click.
      let initial = await discovery.popups(current.pid)
      guard serial == ticket, !Task.isCancelled else { return }
      var result = await discovery.press(current, secondary: secondary)
      if result == .unavailable && secondary, let band = menuBand,
        Interaction.visibleIcon(current.frame, in: band) != nil,
        await discovery.hitTest(current), serial == ticket, !Task.isCancelled,
        NSRunningApplication(processIdentifier: current.pid)?.bundleIdentifier == current.bundle,
        let source = CGEventSource(stateID: .combinedSessionState)
      {
        // Right-clicks only, from an explicit strip gesture. Deliver to this PID,
        // never broadcast events or warp the user's pointer.
        let point = CGPoint(x: current.frame.midX, y: current.frame.midY)
        if let down = CGEvent(
          mouseEventSource: source, mouseType: .rightMouseDown,
          mouseCursorPosition: point, mouseButton: .right),
          let up = CGEvent(
            mouseEventSource: source, mouseType: .rightMouseUp,
            mouseCursorPosition: point, mouseButton: .right)
        {
          down.flags = []
          up.flags = []
          down.postToPid(current.pid)
          up.postToPid(current.pid)
          result = .pending
        }
      }
      guard serial == ticket, !Task.isCancelled else { return }
      switch result {
      case .unavailable:
        manual("“\(item.name)”不提供此菜单动作，请直接点击原图标。")
        return
      case .changed:
        manual("“\(item.name)”位置已变化，请刷新图标。")
        return
      case .failed(let code):
        manual("“\(item.name)”未响应菜单操作（\(code)），请点击原图标。")
        return
      case .accepted, .pending: break
      }
      var observed = MenuLifetime()
      for tick in 0..<600 {
        try? await Task.sleep(for: .milliseconds(200))
        guard serial == ticket, !Task.isCancelled else { return }
        let popup = !(await discovery.popups(current.pid)).subtracting(initial).isEmpty
        let selected = popup || observed.sawPopup ? nil : await discovery.selected(current)
        guard serial == ticket, !Task.isCancelled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let phase = observed.update(popup: popup, selected: selected, now: now, delay: timeout)
        switch phase {
        case .waiting: break
        case .open:
          let status = "\(item.name) 菜单已打开"
          if menuFeedback != status { menuFeedback = status }
        case .countdown:
          let status = "菜单已关闭，\(Int(timeout)) 秒后收起"
          if menuFeedback != status { menuFeedback = status }
        case .done:
          collapse()
          return
        }
        if phase == .waiting && tick >= 10 { break }
      }
      if ticket == serial {
        manual(result == .pending ? "应用未回报菜单状态，点入口可收起。" : "菜单状态不可确认，点入口可收起。")
      }
    }
  }
  private func manual(_ text: String) {
    menuFeedback = ""
    message = text
    entry.button?.toolTip = text
    state = .interacting
  }
  func tick() {
    guard supported, !menuOpen, !moving, state == .closed || state == .floating || state == .normal
    else { return }
    let mouse = NSEvent.mouseLocation
    let screen = menuScreen(mouse)
    let onBar = screen != nil
    let over = entry.button?.window?.frame.contains(mouse) ?? false
    if state == .closed {
      guard let screen else {
        dwell.reset()
        return
      }
      let interval = Interaction.hoverTime(normal: ordinary, trigger: trigger)
      let eligible =
        interval != nil && NSEvent.pressedMouseButtons == 0
        && (over || blankPoint(mouse, screen: screen))
      if dwell.fire(eligible, now: ProcessInfo.processInfo.systemUptime, interval: interval) {
        reveal(hover: true)
      }
      return
    }
    if state == .floating && persistent { return }
    if let limit = visibleUntil, Date() < limit && !onBar && panel?.frame.contains(mouse) != true {
      return
    }
    visibleUntil = nil
    if state == .normal && !normalArmed { return }
    let inside = state == .floating && panel?.frame.insetBy(dx: -5, dy: -8).contains(mouse) == true
    if onBar || inside || NSEvent.pressedMouseButtons != 0 {
      outsideSince = nil
      return
    }
    if outsideSince == nil { outsideSince = Date() }
    if let since = outsideSince,
      Date().timeIntervalSince(since) >= (state == .floating ? 0.28 : 0.55)
    {
      collapse()
    }
  }
}
