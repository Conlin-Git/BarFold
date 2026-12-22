import AppKit
import Carbon.HIToolbox

extension Coordinator {
  var hideCandidates: [String] {
    guard let bounds = actualBounds(), state == .expanded, ax, !entryObstructed else { return [] }
    return items.filter { $0.movable && bounds.zone($0.frame.midX) == .pinned }.map(\.id)
  }
  func hideAll() {
    let ids = hideCandidates
    guard !ids.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = L("隐藏全部可移动的常驻图标？")
    alert.informativeText = L("将依次移动 \(ids.count) 个图标到隐藏区。请暂时不要移动鼠标。被刘海遮挡或不在主屏上的图标会跳过。移动被打断或无法确认时会停止，已完成的移动会保留。")
    alert.addButton(withTitle: L("全部隐藏"))
    alert.addButton(withTitle: L("取消"))
    guard let window else { return }
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let self, response == .alertFirstButtonReturn, ids == hideCandidates else { return }
      hideIcons(ids)
    }
  }
  // One icon behind the notch must not stop the others.
  func hideIcons(_ ids: [String]) {
    let zones = Dictionary(uniqueKeysWithValues: ids.map { ($0, Zone.folded) })
    requestMoves(MoveRequest(title: L("全部隐藏"), zones: zones) { [weak self] left in
      if left.unreachable > 0 { self?.message = Self.remaining(left) }
    })
  }

  func reorderMenu(_ source: Item, onto target: Item) {
    guard let markers = actualBounds(), source.movable, target.movable,
      markers.zone(source.frame.midX) == markers.zone(target.frame.midX)
    else {
      message = L("请在同一分组的可移动图标之间拖动。跨组请使用隐藏选项。")
      return
    }
    place(source, in: markers.zone(source.frame.midX), relativeTo: target)
  }

  // Only a newly launched, unambiguous third-party extra can enqueue a
  // restore. Loading a file, refreshing or waking never replays a drag.
  private var canRestore: Bool {
    supported && ax && !quiet && !screenLocked && !entryObstructed && !layoutSession
      && !busy && !moving && !menuOpen && !stripHover && !defaults.bool(forKey: "pending")
      && (state == .closed || (state == .floating && persistent))
  }
  private var physicalInputIdle: Bool {
    guard let any = CGEventType(rawValue: ~0) else { return false }
    return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any) >= 1.5
  }
  private var inputIdle: Bool {
    assumeIdle || physicalInputIdle && NSEvent.pressedMouseButtons == 0
      && NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
      && menuScreen(NSEvent.mouseLocation) == nil
  }
  private func ownsPin(_ item: Item) -> Bool {
    item.canRestorePin && items.contains { $0.id == item.id && $0.pid == item.pid && $0.bundle == item.bundle }
      && layout.rules.contains { $0.id == item.id && $0.zone == .pinned && $0.displacedTo != nil }
      && NSRunningApplication.runningApplications(withBundleIdentifier: item.bundle)
        .filter { !$0.isTerminated }.map(\.processIdentifier) == [item.pid]
  }
  func schedulePinRestore() {
    guard pinJob == nil, !pendingPins.isEmpty, !screenLocked, ax else { return }
    pinJob = Task { [weak self] in
      defer { if !Task.isCancelled { self?.pinJob = nil } }
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self, !Task.isCancelled, let candidate = pendingPins.values.first else { return }
        if state == .floating && !persistent { return }
        guard ownsPin(candidate) else { pendingPins[candidate.id] = nil; continue }
        guard canRestore, inputIdle, let before = collapsedMarkers(),
          NSScreen.screens.first?.quartzBand.contains(before.entry) == true,
          await menuInteractionIdle(), !Task.isCancelled, canRestore, inputIdle,
          let after = collapsedMarkers(), before.matches(after),
          pendingPins[candidate.id] == candidate, ownsPin(candidate)
        else { continue }
        // Consume this request before expanding. A cancellation, including a
        // failed hit test, leaves the original reachable from the strip.
        pendingPins[candidate.id] = nil
        pendingApps[candidate.pid] = nil
        pinJob = nil
        beginPinRestore(candidate)
        return
      }
    }
  }
  // On macOS 26 Control Center draws most icons, and folded ones cannot be
  // captured. Unfold once in an idle moment within a minute after the change.
  // Earlier systems renew the snapshots behind the strip.
  func renewSnapshots() {
    guard #available(macOS 26, *), !ordinary, capture, outdatedTint else { return }
    renewJob?.cancel()
    renewJob = Task { [weak self] in
      for _ in 0..<30 {
        guard let wait = self?.renewDelay else { return }
        try? await Task.sleep(for: wait)
        guard let self, !Task.isCancelled, outdatedTint, !ordinary, capture else { return }
        guard canRestore, inputIdle, await menuInteractionIdle(), !Task.isCancelled,
          canRestore, inputIdle, collapsedMarkers() != nil else { continue }
        expand()
        rescanSoon(close: true)
        return
      }
    }
  }
  private func beginPinRestore(_ candidate: Item) {
    expand()
    restoringPin = true
    moving = true
    let ticket = serial
    actionJob = Task {
      defer { if ticket == serial { finishPinRestore() } }
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled, ticket == serial, inputIdle, ownsPin(candidate),
        let before = actualBounds() else { return }
      let found = await discovery.scan(
        ProcessInfoItem.targets([candidate]), y: before.entry.midY, fresh: true)
      guard !Task.isCancelled, ticket == serial, inputIdle, ownsPin(candidate),
        let after = actualBounds(), before.matches(after),
        let item = found.first(where: { $0.id == candidate.id && $0.pid == candidate.pid }),
        item.canRestorePin else { return }
      if after.zone(item.frame.midX) != layout.rules.first(where: { $0.id == item.id })?.displacedTo {
        recordPinPosition(item, bounds: after)
        return
      }
      moving = false
      place(item, in: .pinned, automatic: true)
    }
  }
  private func recordPinPosition(_ item: Item, bounds: Boundaries) {
    guard let index = items.firstIndex(where: { $0.id == item.id && $0.pid == item.pid }),
      let rule = layout.rules.firstIndex(where: { $0.id == item.id && $0.zone == .pinned })
    else { return }
    items[index] = item
    layout.rules[rule].observe(item, in: bounds.zone(item.frame.midX), preservePin: true)
    expandedBounds = bounds
    save()
  }
  private func finishPinRestore() {
    moving = false
    restoringPin = false
    if !screenLocked, state == .expanded, !entryObstructed, ax { closeMarkers() }
  }

  // An icon to the right got wider or narrower since the last scan. Read the page once
  // more. Nothing is dragged until the user repeats the action.
  private func rescanMoved() {
    presentHint(self)(L("图标位置已变化，正在重新识别，请稍后再试一次。"))
    rescanSoon(fresh: true)
  }

  func place(
    _ item: Item, in zone: Zone, relativeTo neighbor: Item? = nil,
    automatic: Bool = false, batch: String? = nil, chained: Bool = false,
    undoing: LayoutUndo? = nil
  ) {
    guard supported, ax, item.movable, !moving, !busy, state == .expanded, !entryObstructed, !screenLocked,
      let main = NSScreen.screens.first
    else { return }
    guard let markers = actualBounds() else {
      message = L("无法确认分隔位置，请按住 ⌘ 拖动图标后刷新。")
      return
    }
    if !automatic, layoutSession, moveRequest == nil, expandedBounds?.matches(markers) == false {
      rescanMoved()
      return
    }
    if neighbor == nil && markers.zone(item.frame.midX) == zone {
      if !automatic, items.contains(item),
        let index = layout.rules.firstIndex(where: { $0.id == item.id && $0.displacedTo == zone }) {
        layout.rules[index].observe(item, in: zone, preservePin: false)
        pendingPins[item.id] = nil
        save()
      }
      return
    }
    guard item.frame.minX >= 0,
      item.frame.maxX < main.frame.width,
      item.frame.minY >= 0, item.frame.minY < main.safeAreaInsets.top + 32
    else {
      trace.notice("move rejected: off the main bar")
      message = L("图标不在主屏可操作范围内，请按住 ⌘ 手动拖动。")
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
      trace.notice("move rejected: notch, icon=\(notch.intersects(item.frame))")
      message = L("图标或目标位置被刘海遮挡，请调整图标顺序或间隙。")
      return
    }
    guard to.x > 1, to.x < main.frame.width, abs(from.y - to.y) < 8 else {
      message = L("目标超出范围，请手动分组。")
      return
    }
    // An in-flight background layout refresh must not overwrite a manual move.
    rescanJob?.cancel()
    scanJob?.cancel()
    snapshotJob?.cancel()
    serial += 1
    let token = serial
    let origin = LayoutUndo.Move(item, in: items, bounds: markers)
    moving = true
    if !automatic { message = L("正在核对位置，请暂时不要移动鼠标。") }
    let initial = NSEvent.mouseLocation
    actionJob = Task {
      var confirmed = false, stale = false
      defer {
        // Keep an undo that did not go through, so it can be tried again.
        if let undoing, !confirmed { undoStack.append(undoing) }
        if token == serial {
          moving = false
          if automatic {
            finishPinRestore()
          } else if moveRequest != nil {
            finishMoves()
          } else if closeWhenFinished {
            closeWhenFinished = false
            collapse()
          }
          if stale && layoutSession { rescanMoved() }
        }
      }
      try? await Task.sleep(for: .milliseconds(automatic ? 65 : 380))
      guard token == serial, !Task.isCancelled else { return }
      let targets = [item] + (neighbor.map { [$0] } ?? [])
      let latest = await discovery.scan(ProcessInfoItem.targets(targets), y: from.y, fresh: true)
      guard token == serial, !Task.isCancelled else { return }
      if let neighbor {
        guard latest.contains(neighbor), await discovery.hitTest(neighbor) else {
          trace.notice("move cancelled: neighbour changed")
          stale = !latest.contains(neighbor) && latest.contains { $0.id == neighbor.id }
          if token == serial { message = L("目标位置已改变，请刷新后重试。") }
          return
        }
      }
      if automatic, !(await menuInteractionIdle()) { return }
      guard latest.contains(item), await discovery.hitTest(item),
        token == serial, !Task.isCancelled, !screenLocked, !entryObstructed, AXIsProcessTrusted(),
        !automatic || (restoringPin && ownsPin(item) && inputIdle && NSMenu.menuBarVisible()),
        let now = actualBounds(), markers.matches(now),
        let process = NSRunningApplication(processIdentifier: item.pid),
        process.bundleIdentifier == item.bundle,
        NSEvent.pressedMouseButtons == 0,
        NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
        hypot(NSEvent.mouseLocation.x - initial.x, NSEvent.mouseLocation.y - initial.y) <= 10,
        let source = CGEventSource(stateID: .combinedSessionState)
      else {
        let live = latest.contains(item), steady = actualBounds().map(markers.matches) == true
        let pointer = hypot(NSEvent.mouseLocation.x - initial.x, NSEvent.mouseLocation.y - initial.y)
        let keys = NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).rawValue
        trace.notice("move cancelled: icon=\(live) markers=\(steady) pointer=\(Int(pointer)) buttons=\(NSEvent.pressedMouseButtons) keys=\(keys) current=\(token == self.serial)")
        stale = !(live && steady) && latest.contains { $0.id == item.id && $0.pid == item.pid }
        if token == serial { message = L("位置或输入已变化，已取消分组。") }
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
      // Only an actual interruption of the process should leave this flag
      // for the next launch. Normal failures already report their result.
      defer { defaults.set(false, forKey: "pending") }
      // Our own mouse-down resets the system idle time. Check the pointer
      // against the last posted location and watch unrelated input instead.
      let original = CGEvent(source: nil)?.location
      func at(_ expected: CGPoint) -> Bool {
        guard let p = CGEvent(source: nil)?.location else { return false }
        return hypot(p.x - expected.x, p.y - expected.y) < 1.5
      }
      let otherInput: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .scrollWheel,
        .mouseMoved, .rightMouseDown, .otherMouseDown, .leftMouseUp]
      let tap: CGEventTapLocation = automatic ? .cgSessionEventTap : .cghidEventTap
      if automatic { source.localEventsSuppressionInterval = 0 }
      var expected = from
      down.post(tap: tap)
      for (step, delay) in [(start, 45), (drag, 45), (end, 60)] {
        try? await Task.sleep(for: .milliseconds(delay))
        guard !Task.isCancelled, !screenLocked, token == serial, !process.isTerminated,
          !automatic || (at(expected) && otherInput.allSatisfy {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) > 0.25
          })
        else {
          let returnTo = at(expected) ? original : CGEvent(source: nil)?.location
          event(.leftMouseUp, from)?.post(tap: tap)
          if automatic, let returnTo {
            try? await Task.sleep(for: .milliseconds(20))
            if at(from) { CGWarpMouseCursorPosition(returnTo) }
          }
          break
        }
        step.post(tap: tap)
        expected = step.location
      }
      // The drag leaves ⌘ set for the whole session until the next real event. The
      // next step and other apps would take it for a key that is still held.
      let release = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: false)
      release?.flags = []
      release?.post(tap: tap)
      if automatic, let original {
        try? await Task.sleep(for: .milliseconds(20))
        if at(to) { CGWarpMouseCursorPosition(original) }
      }
      try? await Task.sleep(for: .milliseconds(340))
      guard token == serial, !Task.isCancelled else { return }
      // A saved preferred position is not evidence that a native drag landed.
      // Only publish a scan bracketed by stable, live marker positions.
      let startBounds = actualBounds()
      let result = await discovery.scan(
        automatic ? ProcessInfoItem.targets([item]) : ProcessInfoItem.running(), y: from.y,
        fresh: true)
      guard token == serial, !Task.isCancelled else { return }
      guard !entryObstructed, AXIsProcessTrusted(), let startBounds,
        let after = actualBounds(), startBounds.matches(after),
        result.contains(where: { $0.id == item.id && $0.pid == item.pid && $0.unique })
      else {
        trace.notice("move unverified")
        message = L("无法核对移动后的排列，请刷新图标。")
        return
      }
      if automatic {
        if let current = result.first(where: { $0.id == item.id && $0.pid == item.pid }) {
          recordPinPosition(current, bounds: after)
        }
        return
      }
      let success = Interaction.confirmMove(
        item, target: neighbor, zone: zone, in: result, bounds: after)
      let reusable = Layout.reusableIcons(previous: items, current: result)
      if !images.keys.allSatisfy(reusable.contains) {
        images = images.filter { reusable.contains($0.key) }
      }
      trace.notice("move ended: success=\(success)")
      expandedBounds = after
      layout.register(
        result, bounds: after, previous: items, moved: success ? item.id : nil,
        keepFolded: !ordinary)
      items = result
      metrics = L("已识别 \(items.count) 个图标 · \(images.count) 个快照")
      save()
      message =
        success
        ? (neighbor == nil ? L("分组已更新") : L("菜单栏顺序已更新"))
        : L("没有确认移动成功，请按住 ⌘ 手动拖动后刷新。")
      confirmed = success
      if success && undoing == nil {
        recordMove(origin, to: zone, batch: batch, chained: chained)
      }
      if success && moveRequest != nil && undoing == nil {
        moving = false
        moveRequest?.moved += 1
        startMoves()
      } else if success, let undoing, case .moves(let moves) = undoing.change {
        moving = false
        undoMoves(Array(moves.dropFirst()), of: undoing)
      }
    }
  }
}
