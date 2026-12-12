import AppKit

extension Coordinator {
  // The picker is the only caller. Never automatically replay a drag on launch or after a failure.
  func place(_ item: Item, in zone: Zone) {
    guard supported, ax, item.movable, !moving, !busy, state == .expanded,
      let markers = bounds(), let main = NSScreen.screens.first
    else { return }
    guard markers.zone(item.frame.midX) != zone else { return }
    guard main.frame.contains(NSEvent.mouseLocation), item.frame.minX >= 0,
      item.frame.maxX < main.frame.width,
      item.frame.minY >= 0, item.frame.minY < main.safeAreaInsets.top + 32
    else {
      message = "图标不在主屏可操作范围内，请按住 ⌘ 手动拖动。"
      return
    }
    let mark: CGRect
    switch zone {
    case .pinned: mark = markers.entry
    case .folded: mark = markers.b
    case .hidden: mark = markers.a
    }
    let from = CGPoint(x: item.frame.midX, y: item.frame.midY)
    let to = CGPoint(x: zone == .pinned ? mark.maxX - 1 : mark.minX + 1, y: mark.midY)
    guard to.x > 1, to.x < main.frame.width, abs(from.y - to.y) < 8 else {
      message = "目标超出范围，请手动分组。"
      return
    }
    let token = serial
    moving = true
    message = "正在核对位置，请暂时不要移动鼠标。"
    let initial = NSEvent.mouseLocation
    actionJob = Task {
      defer { if token == serial { moving = false } }
      try? await Task.sleep(for: .milliseconds(380))
      let latest = await discovery.scan(
        ProcessInfoItem.running().filter { $0.pid == item.pid }, y: from.y)
      guard token == serial, !Task.isCancelled, AXIsProcessTrusted(), latest.contains(item),
        await discovery.hitTest(item), token == serial, !Task.isCancelled,
        let now = bounds(), Geometry.reliableMatch(markers.a, now.a),
        Geometry.reliableMatch(markers.b, now.b),
        Geometry.reliableMatch(markers.entry, now.entry),
        let process = NSRunningApplication(processIdentifier: item.pid),
        process.bundleIdentifier == item.bundle,
        NSEvent.pressedMouseButtons == 0,
        NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
        NSEvent.mouseLocation == initial, let source = CGEventSource(stateID: .combinedSessionState)
      else {
        message = "位置或输入已变化，已取消分组。"
        return
      }
      func event(_ type: CGEventType, _ point: CGPoint) -> CGEvent? {
        let e = CGEvent(
          mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        e?.flags = [.maskCommand]
        return e
      }
      guard let down = event(.leftMouseDown, from), let end = event(.leftMouseUp, to),
        let start = event(
          .leftMouseDragged, CGPoint(x: from.x + (from.x < to.x ? 6 : -6), y: from.y)),
        let drag = event(.leftMouseDragged, to)
      else { return }
      defaults.set(true, forKey: "pending")
      down.post(tap: .cghidEventTap)
      try? await Task.sleep(for: .milliseconds(45))
      if !Task.isCancelled { start.post(tap: .cghidEventTap) }
      try? await Task.sleep(for: .milliseconds(45))
      if !Task.isCancelled { drag.post(tap: .cghidEventTap) }
      try? await Task.sleep(for: .milliseconds(60))
      if Task.isCancelled {
        event(.leftMouseUp, from)?.post(tap: .cghidEventTap)
        return
      }
      end.post(tap: .cghidEventTap)
      try? await Task.sleep(for: .milliseconds(340))
      guard token == serial else { return }
      let result = await discovery.scan(ProcessInfoItem.running(), y: from.y)
      guard token == serial, let after = bounds() else { return }
      items = result
      layout.register(result, bounds: after, manual: true)
      save()
      let success = result.contains {
        $0.id == item.id && $0.pid == item.pid && after.zone($0.frame.midX) == zone
      }
      message = success ? "分组已更新" : "没有确认移动成功，请按住 ⌘ 手动拖动后读取排列。"
      defaults.set(false, forKey: "pending")
    }
  }
}
