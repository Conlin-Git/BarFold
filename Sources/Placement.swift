import AppKit

extension Coordinator {
  var hideCandidates: [String] {
    guard let bounds = actualBounds(), state == .expanded, ax, !entryObstructed else { return [] }
    return items.filter { $0.movable && bounds.zone($0.frame.midX) == .pinned }.map(\.id)
  }
  func hideAll() {
    let ids = hideCandidates
    guard let first = ids.first, let item = items.first(where: { $0.id == first }) else { return }
    let alert = NSAlert()
    alert.messageText = "隐藏全部可移动的常驻图标？"
    alert.informativeText = "将依次移动 \(ids.count) 个图标到隐藏区。请暂时不要移动鼠标。遇到无法确认的图标会立即停止，已完成的移动会保留。"
    alert.addButton(withTitle: "全部隐藏")
    alert.addButton(withTitle: "取消")
    guard let window else { return }
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let self, response == .alertFirstButtonReturn, ids == hideCandidates else { return }
      place(item, in: .folded, remaining: Array(ids.dropFirst()))
    }
  }

  func reorderMenu(_ source: Item, onto target: Item) {
    guard let markers = actualBounds(), source.movable, target.movable,
      markers.zone(source.frame.midX) == markers.zone(target.frame.midX)
    else {
      message = "请在同一分组的可移动图标之间拖动。跨组请使用隐藏选项。"
      return
    }
    place(source, in: markers.zone(source.frame.midX), relativeTo: target)
  }

  // Never replay a drag on launch or after a failed check.
  func place(
    _ item: Item, in zone: Zone, remaining: [String] = [], relativeTo neighbor: Item? = nil
  ) {
    guard supported, ax, item.movable, !moving, !busy, state == .expanded, !entryObstructed,
      let main = NSScreen.screens.first
    else { return }
    guard let markers = actualBounds() else {
      message = "无法确认分隔位置，请按住 ⌘ 拖动图标后刷新。"
      return
    }
    guard neighbor != nil || markers.zone(item.frame.midX) != zone else { return }
    guard item.frame.minX >= 0,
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
    var to = CGPoint(x: zone == .pinned ? mark.maxX - 1 : mark.minX + 1, y: mark.midY)
    if let neighbor {
      to = CGPoint(
        x: item.frame.midX < neighbor.frame.midX
          ? neighbor.frame.maxX - 1 : neighbor.frame.minX + 1, y: neighbor.frame.midY)
    }
    if let notch = main.notchRect, notch.intersects(item.frame) || notch.contains(to) {
      message = "图标或目标位置被刘海遮挡，请调整图标顺序或间隙。"
      return
    }
    guard to.x > 1, to.x < main.frame.width, abs(from.y - to.y) < 8 else {
      message = "目标超出范围，请手动分组。"
      return
    }
    // An in-flight background layout refresh must not overwrite a manual move.
    rescanJob?.cancel()
    scanJob?.cancel()
    snapshotJob?.cancel()
    serial += 1
    let token = serial
    moving = true
    message = "正在核对位置，请暂时不要移动鼠标。"
    let initial = NSEvent.mouseLocation
    actionJob = Task {
      defer {
        if token == serial {
          moving = false
          if closeWhenFinished {
            closeWhenFinished = false
            collapse()
          }
        }
      }
      try? await Task.sleep(for: .milliseconds(380))
      guard token == serial, !Task.isCancelled else { return }
      let targets = [item] + (neighbor.map { [$0] } ?? [])
      let latest = await discovery.scan(ProcessInfoItem.targets(targets), y: from.y)
      guard token == serial, !Task.isCancelled else { return }
      if let neighbor {
        guard latest.contains(neighbor), await discovery.hitTest(neighbor) else {
          if token == serial { message = "目标位置已改变，请刷新后重试。" }
          return
        }
      }
      guard latest.contains(item), await discovery.hitTest(item),
        token == serial, !Task.isCancelled, !entryObstructed, AXIsProcessTrusted(),
        let now = actualBounds(), markers.matches(now),
        let process = NSRunningApplication(processIdentifier: item.pid),
        process.bundleIdentifier == item.bundle,
        NSEvent.pressedMouseButtons == 0,
        NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
        hypot(NSEvent.mouseLocation.x - initial.x, NSEvent.mouseLocation.y - initial.y) <= 10,
        let source = CGEventSource(stateID: .combinedSessionState)
      else {
        if token == serial { message = "位置或输入已变化，已取消分组。" }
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
      guard token == serial, !Task.isCancelled else { return }
      // A saved preferred position is not evidence that a native drag landed.
      // Only publish a scan bracketed by stable, live marker positions.
      let startBounds = actualBounds()
      let result = await discovery.scan(ProcessInfoItem.running(), y: from.y)
      guard token == serial, !Task.isCancelled else { return }
      guard !entryObstructed, AXIsProcessTrusted(), let startBounds,
        let after = actualBounds(), startBounds.matches(after),
        result.contains(where: { $0.id == item.id && $0.pid == item.pid && $0.unique })
      else {
        message = "无法核对移动后的排列，请刷新图标。"
        return
      }
      let success = Interaction.confirmMove(
        item, target: neighbor, zone: zone, in: result, bounds: after)
      let reusable = Layout.reusableIcons(previous: items, current: result)
      if !images.keys.allSatisfy(reusable.contains) {
        images = images.filter { reusable.contains($0.key) }
      }
      expandedBounds = after
      items = result
      layout.register(result, bounds: after, manual: true)
      metrics = "已识别 \(items.count) 个图标 · \(images.count) 个快照"
      save()
      message =
        success
        ? (neighbor == nil ? "分组已更新" : "菜单栏顺序已更新")
        : "没有确认移动成功，请按住 ⌘ 手动拖动后刷新。"
      defaults.set(false, forKey: "pending")
      if success, let next = remaining.first, hideCandidates.contains(next),
        let target = result.first(where: { $0.id == next })
      {
        moving = false
        place(target, in: zone, remaining: Array(remaining.dropFirst()))
      }
    }
  }
}
