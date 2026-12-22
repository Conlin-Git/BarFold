import AppKit
import QuartzCore
import SwiftUI

private extension Boundaries {
  // A and the folded icons are offscreen. B spans the left edge.
  var collapsed: Bool {
    valid && !a.isEmpty && !b.isEmpty && !entry.isEmpty
      && a.maxX <= screenMinX && b.minX < screenMinX && b.maxX > screenMinX
  }
  // The folded icons are on screen between the markers. A is wide and spans the left edge.
  var opened: Bool {
    valid && a.width > 100 && b.width < 100 && a.minX < screenMinX && b.minX >= screenMinX
  }
}
extension Boundaries {
  // Where an icon is while one of the markers is wide.
  func zone(of item: Item) -> Zone {
    opened ? zone(item.frame.midX)
      : Interaction.collapsedZone(item.frame, left: a, screenMinX: screenMinX)
  }
}

extension Layout {
  func activationZone(for item: Item, shortcut: Bool) -> Zone? {
    guard !item.isSystemIndicator, let rule = rules.first(where: { $0.id == item.id }),
      shortcut || rule.inStrip else { return nil }
    return rule.physicalZone
  }

  // The first launch sample may be a transient placement. Never turn a
  // saved pin into a hidden rule just because the app restarted. In strip mode a
  // folded icon keeps its group as well, as it does in a full scan.
  mutating func registerCollapsed(
    _ additions: [Item], before: Boundaries, after: Boundaries, knownPins: Set<String>? = nil,
    keepFolded: Bool = false
  )
    -> [Item]
  {
    // A transitional marker or an icon overlapping a marker cannot prove a zone.
    guard before.collapsed && after.collapsed || before.opened && after.opened,
      before.matches(after) else { return [] }
    let confirmed = additions.filter { item in
      let frame = item.frame
      guard item.unique, !frame.isEmpty, abs(frame.midY - after.entry.midY) < 16,
        frame.maxX <= after.entry.minX + 1 || frame.minX >= after.entry.maxX - 1
      else { return false }
      return frame.maxX <= after.a.minX + 1 || frame.minX >= after.b.maxX - 1
        || (frame.minX >= after.a.maxX - 1 && frame.maxX <= after.b.minX + 1)
    }
    let established = !rules.isEmpty
    for item in confirmed {
      let zone = after.zone(of: item)
      var rule = Rule(id: item.id, name: item.name, zone: zone)
      rule.isNew = established && zone == .hidden && item.canRestorePin
      if let i = rules.firstIndex(where: { $0.id == item.id }) {
        let preserve = keepFolded && rules[i].zone == .folded || knownPins?.contains(item.id) ?? true
        rules[i].observe(item, in: zone, preservePin: preserve, keepFolded: keepFolded)
      } else {
        rules.append(rule)
      }
    }
    return confirmed
  }
}

private extension Discovery {
  func stripAccessGranted() -> Bool { AXIsProcessTrusted() }
}

@MainActor final class StripContent: ObservableObject {
  @Published var items = [Item]()
  @Published var focused = -1
  @Published var images = [String: NSImage]()
  @Published var folders = [IconFolder]()
  @Published var open: UUID?
  // The widest row that fits the display. Set when the panel is placed.
  @Published var limit: CGFloat = 1200
  // What the strip shows. The items stay a flat list for everything else.
  var cells: [StripCell] { StripCell.make(items, folders: folders, open: open) }
  func rows(gap: CGFloat, columns: Int) -> [Range<Int>] {
    Geometry.rows(cells.map { $0.width(gap: gap) }, columns: columns, limit: limit)
  }
  // Unread badges by icon.
  @Published var badges = [String: String]()
  // Shown when the strip was opened from the keyboard.
  @Published var numbered = false

  func moveFocus(_ direction: Int) {
    let count = cells.count
    guard count > 0 else { focused = -1; return }
    focused = min(count - 1, max(0, focused + direction))
  }
  func moveRow(_ direction: Int, gap: CGFloat, columns: Int) {
    let rows = rows(gap: gap, columns: columns)
    guard let row = rows.firstIndex(where: { $0.contains(focused) }) else {
      moveFocus(1)
      return
    }
    guard rows.indices.contains(row + direction) else { return }
    let next = rows[row + direction]
    focused = min(next.upperBound - 1, next.lowerBound + focused - rows[row].lowerBound)
  }
}

final class StripPanel: NSPanel {
  weak var owner: Coordinator?
  // CADisplayLink on macOS 14 and later. macOS 13 has no window display link and hides at once.
  private var fadeLink: AnyObject?
  private var fadeStart: CFTimeInterval = 0

  func presentStrip(hover: Bool) {
    endFade()
    ignoresMouseEvents = false
    alphaValue = 1
    orderFrontRegardless()
    if !hover { makeKey() }
  }

  func dismissStrip(animated: Bool) {
    endFade()
    guard isVisible else { return }
    guard animated, #available(macOS 14, *), occlusionState.contains(.visible),
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else {
      orderOut(nil)
      return
    }
    ignoresMouseEvents = true
    if isKeyWindow { resignKey() }
    fadeStart = CACurrentMediaTime()
    let link = displayLink(target: self, selector: #selector(fadeFrame(_:)))
    fadeLink = link
    link.add(to: .main, forMode: .common)
    // A window display link stops ticking when the window is occluded. Break
    // its strong target reference even if the final frame never arrives.
    DispatchQueue.main.asyncAfter(deadline: .now() + Interaction.stripFade + 0.08) {
      [weak self, weak link] in
      guard let self, let link, self.fadeLink === link else { return }
      self.endFade()
      self.orderOut(nil)
    }
  }

  // Only the current presentation can finish its fade. A second click must
  // not let a stale completion hide a newly reopened panel.
  @available(macOS 14, *)
  @objc private func fadeFrame(_ link: CADisplayLink) {
    guard link === fadeLink else { return }
    let opacity = Interaction.stripOpacity(elapsed: link.timestamp - fadeStart)
    alphaValue = opacity
    if opacity == 0 || !occlusionState.contains(.visible) {
      endFade()
      orderOut(nil)
    }
  }

  private func endFade() {
    if #available(macOS 14, *) { (fadeLink as? CADisplayLink)?.invalidate() }
    fadeLink = nil
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func keyDown(with event: NSEvent) {
    guard let app = owner, app.state == .floating else { return }
    switch event.keyCode {
    case 123: app.strip.moveFocus(-1)
    case 124: app.strip.moveFocus(1)
    case 125: app.strip.moveRow(1, gap: app.stripGap, columns: app.stripColumns)
    case 126: app.strip.moveRow(-1, gap: app.stripGap, columns: app.stripColumns)
    case 36, 76:
      let cells = app.strip.cells
      if cells.indices.contains(app.strip.focused) { app.press(cells[app.strip.focused]) }
    case 53:
      if app.strip.open != nil { app.openFolder(nil) } else { app.collapse() }
    default:
      // The first nine icons also answer to their number, with ⌥ for the right button.
      let cells = app.strip.cells
      if let digit = event.charactersIgnoringModifiers.flatMap(Int.init),
        event.modifierFlags.isDisjoint(with: [.command, .control]), cells.indices.contains(digit - 1)
      {
        app.press(cells[digit - 1], secondary: event.modifierFlags.contains(.option))
      } else {
        super.keyDown(with: event)
      }
    }
  }
}

extension Coordinator {
  func testEntry() {
    guard !moving && !busy && !aggregationPending else { return }
    guard !entryObstructed else { return }
    if state == .expanded {
      guard let markers = bounds() else {
        refreshIcons()
        return
      }
      cancelJobs()
      expandedBounds = markers
      if !ordinary { widen(b) }
      state = .closed
    }
    if state == .closed {
      reveal()
      if state == .floating {
        dismissStripOnExit = true
        schedulePointerCheck()
      }
      visibleUntil = Date().addingTimeInterval(4)
    } else {
      // The preview button only dismisses this presentation. The lock is a
      // user preference and applies again the next time the strip opens.
      dismissHold()
      collapse(force: persistent && state == .floating)
    }
  }
  func reveal(hover: Bool = false) {
    guard state == .closed, !entryObstructed, !aggregationPending else { return }
    if !ordinary {
      // Present the cached UI first. The refresh job rechecks permissions
      // off the main actor. Activation independently verifies its target.
      showStrip(layout.strip(items), hover: hover)
    } else {
      cancelJobs()
      windowsBefore = Task { [menuProbe] in await menuProbe.visibleWindows() }
      state = .normal
      updateSymbol()
      // Unfold only the section between A and B, including in ordinary mode.
      widen(a)
      narrow(b)
      verifyEntry()
    }
  }
  private func showStrip(_ hidden: [Item], hover: Bool) {
    let cursor = NSEvent.mouseLocation
    let entryFrame = entry.button?.window?.frame
    let pointer =
      menuScreen(cursor) == nil || persistent
      ? entryFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? cursor : cursor
    lastStripAnchor = pointer
    dismissStripOnExit = false
    prepareStrip(hidden)
    guard let p = panel else { return }
    fitStrip()
    state = .floating
    p.presentStrip(hover: hover)
    refreshStripImages(hidden)
    findLateIcons()
  }
  func prepareStrip(_ hidden: [Item]) {
    if strip.items != hidden { strip.items = hidden }
    if strip.folders != layout.folders ?? [] { strip.folders = layout.folders ?? [] }
    if strip.focused != -1 { strip.focused = -1 }
    guard panel == nil else { return }
    let p = StripPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel = p
    p.owner = self
    p.setAccessibilityLabel(L("BarFold 工具条"))
    p.level = .statusBar
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.animationBehavior = .none
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    let host = NSHostingView(rootView: StripView(model: self, strip: strip))
    host.autoresizingMask = [.width, .height]
    if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
    host.sizingOptions = []
    p.contentView = host
  }
  var stripGap: CGFloat { defaults.double(forKey: "gap") }
  var stripColumns: Int { max(0, defaults.integer(forKey: "stripColumns")) }
  func fitStrip(keepLeft: Bool = false) {
    guard let point = lastStripAnchor,
      let screen = menuScreen(point) ?? NSScreen.screens.first(where: { $0.frame.contains(point) })
        ?? NSScreen.main
    else { return }
    let limit = max(200, screen.frame.width - Geometry.stripControls)
    if strip.limit != limit { strip.limit = limit }
    let widths = strip.cells.map { $0.width(gap: stripGap) }
    let rows = strip.rows(gap: stripGap, columns: stripColumns)
    let width = (rows.map { widths[$0].reduce(0, +) }.max() ?? 0) + Geometry.stripControls
    var rect = Geometry.anchor(
      screen: screen.frame, pointer: point,
      height: Geometry.stripHeight * CGFloat(max(1, rows.count)),
      width: strip.items.isEmpty ? 208 : width,
      top: max(
        screen.safeAreaInsets.top, NSStatusBar.system.thickness,
        screen.frame.maxY - screen.visibleFrame.maxY))
    // An opening folder must not move away from the pointer.
    if keepLeft, let old = panel?.frame.minX {
      rect.origin.x = max(screen.frame.minX, min(old, screen.frame.maxX - rect.width))
    }
    if panel?.frame != rect { panel?.setFrame(rect, display: true) }
  }

  // Read the actual collapsed windows in the same coordinates as AX. Saved
  // offsets describe an expanded bar and cannot verify current membership.
  func collapsedMarkers() -> Boundaries? {
    guard NSMenu.menuBarVisible(), let primary = NSScreen.screens.first,
      let left = a?.button?.window?.frame, let right = b?.button?.window?.frame,
      let trigger = entry?.button?.window?.frame,
      let display = NSScreen.screens.first(where: {
        $0.frame.contains(CGPoint(x: trigger.midX, y: trigger.midY))
      })
    else { return nil }
    func frame(_ rect: CGRect) -> CGRect {
      CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
    let markers = Boundaries(a: frame(left), b: frame(right), entry: frame(trigger),
      screenMinX: display.frame.minX)
    return markers.collapsed || heldOpen && markers.opened ? markers : nil
  }

  func stopMembership(clear: Bool = false) {
    membershipJob?.cancel()
    membershipJob = nil
    pinJob?.cancel()
    pinJob = nil
    lookJob?.cancel()
    lookJob = nil
    if clear {
      pendingApps.removeAll()
      pendingPins.removeAll()
    }
  }

  // A section that a condition keeps open can be read as it is. An app with a pin
  // may need a drag as well, so that one waits for the fold.
  private var awaitedApps: [PendingApp] {
    pendingApps.values.filter { !heldOpen || $0.pins.isEmpty }
  }
  // A process can publish its extra seconds after launch. Retry only the
  // unresolved processes, and recheck the first result after AppKit settles.
  func refreshMembership() {
    guard ax, !screenLocked, expandedBounds != nil, !awaitedApps.isEmpty,
      state == .closed || state == .floating || heldOpen else { return }
    membershipJob?.cancel()
    membershipJob = Task { [weak self] in
      var sampled = Set<pid_t>()
      for wait in [700, 1800, 3500, 6000, 10000] {
        try? await Task.sleep(for: .milliseconds(wait))
        guard let self, !Task.isCancelled, !screenLocked, ax, !awaitedApps.isEmpty,
          state == .closed || state == .floating || heldOpen else { return }
        guard let before = collapsedMarkers() else { continue }
        let fresh = await discovery.scan(
          awaitedApps.map(\.process), y: before.entry.midY, fresh: true)
        guard !Task.isCancelled, !screenLocked, ax,
          state == .closed || state == .floating || heldOpen else { return }
        guard AXIsProcessTrusted() else {
          updatePermissions(checkLogin: false)
          return
        }
        guard let after = collapsedMarkers(), before.matches(after) else { continue }
        let live = Set(ProcessInfoItem.targets(fresh).map(\.pid))
        let candidates = fresh.filter { item in
          live.contains(item.pid) && pendingApps[item.pid]?.process.bundle == item.bundle
            && !items.contains { $0.id == item.id && $0.pid != item.pid }
        }
        var next = layout
        let knownPins = Set(candidates.compactMap { item in
          pendingApps[item.pid]?.pins.contains(item.id) == true ? item.id : nil
        })
        let confirmed = next.registerCollapsed(
          candidates, before: before, after: after, knownPins: knownPins, keepFolded: !ordinary)
        guard !confirmed.isEmpty else { continue }
        let ids = Set(confirmed.map(\.id))
        let updated = items.filter { !ids.contains($0.id) } + confirmed
        if items != updated { items = updated }
        if layout != next {
          layout = next
          save()
        }
        for item in confirmed {
          if knownPins.contains(item.id), pendingApps[item.pid]?.restores == true,
            layout.rules.contains(where: {
              $0.id == item.id && $0.zone == .pinned && $0.displacedTo != nil
            }) {
            pendingPins[item.id] = item
          } else {
            pendingPins[item.id] = nil
          }
        }
        for pid in Set(confirmed.map(\.pid)) where !sampled.insert(pid).inserted {
          pendingApps[pid] = nil
          announceNewIcons(Set(confirmed.filter { $0.pid == pid }.map(\.id)))
        }
        refreshVisibleStrip()
        if !heldOpen { schedulePinRestore() }
      }
      guard let self, !Task.isCancelled else { return }
      pendingApps = pendingApps.filter { heldOpen && !$0.value.pins.isEmpty }
    }
  }
  // Read every app behind the folded markers. Nothing moves on screen.
  func lookBehindFold() async -> (items: [Item], markers: Boundaries)? {
    guard ax, !screenLocked, let before = collapsedMarkers() else { return nil }
    let found = await discovery.scan(ProcessInfoItem.running(), y: before.entry.midY)
    guard !Task.isCancelled, !screenLocked, ax, AXIsProcessTrusted(),
      state == .closed || state == .floating || heldOpen,
      let after = collapsedMarkers(), before.matches(after)
    else { return nil }
    let live = Set(ProcessInfoItem.targets(found).map(\.pid))
    return (found.filter { live.contains($0.pid) }, after)
  }
  // An app can publish its icon long after it started, for example from its own
  // settings. Look once when the strip opens, at most once a minute. This never
  // reclassifies a known icon and never requests a drag.
  func findLateIcons() {
    guard lookJob == nil, expandedBounds != nil,
      ProcessInfo.processInfo.systemUptime - lookedAt > lookInterval else { return }
    lookJob = Task { [weak self] in
      let result = await self?.lookBehindFold()
      guard let self, !Task.isCancelled else { return }
      lookJob = nil
      guard let result else { return }
      lookedAt = ProcessInfo.processInfo.systemUptime
      // A fold during an unstable scan can leave an icon without a saved group.
      let known = Set(items.map(\.id)).intersection(layout.rules.map(\.id))
      var next = layout
      let confirmed = next.registerCollapsed(
        result.items.filter { !known.contains($0.id) && pendingApps[$0.pid] == nil },
        before: result.markers, after: result.markers, keepFolded: !ordinary)
      guard !confirmed.isEmpty else { return }
      let ids = Set(confirmed.map(\.id))
      items = items.filter { !ids.contains($0.id) } + confirmed
      layout = next
      save()
      announceNewIcons(ids)
      refreshVisibleStrip()
    }
  }
  // Ordinary mode folds without a scan. Remember once which running apps really
  // were pinned, so moving one by hand is not mistaken for a relaunch later.
  // The same look finds the folded icons whose apps can have an unread badge. It is
  // repeated after a launch or a display change, at most once a minute.
  func rememberPins() {
    let pins = !pinsRemembered && layout.rules.contains { $0.zone == .pinned }
    let badges = watchesBadges && !quiet && foldedStale
      && foldedAt.map { ProcessInfo.processInfo.systemUptime - $0 > lookInterval } != false
    guard ordinary, ax, lookJob == nil, pins || badges else { return }
    lookJob = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(700))
      guard !Task.isCancelled else { return }
      let result = await self?.lookBehindFold()
      guard let self, !Task.isCancelled else { return }
      lookJob = nil
      foldedAt = ProcessInfo.processInfo.systemUptime
      guard let result else { return }
      foldedItems = result.items.filter { result.markers.zone(of: $0) == .folded }
      foldedStale = false
      startBadges()
      guard pins, !pinsRemembered else { return }
      pinsRemembered = true
      lastSeen += result.items.filter { result.markers.zone(of: $0) == .pinned }
    }
  }
  func refreshVisibleStrip() {
    guard state == .floating else { return }
    let folded = layout.strip(items)
    guard folded != strip.items || strip.folders != layout.folders ?? [] else { return }
    prepareStrip(folded)
    fitStrip()
    refreshStripImages(folded)
  }
  func refreshImage(_ item: Item) {
    guard state == .expanded, !busy, !moving, capture, ax else { return }
    snapshotJob?.cancel()
    let ticket = serial
    let scale = snapshotScales([item], fallback: entry.button?.window?.backingScaleFactor ?? 2)[item.id] ?? 2
    message = ""
    snapshotJob = Task {
      // An icon behind a notch can still provide a unique independent window.
      // Snapshots.collect performs its own before/after hit tests for screen crops.
      let verified = await discovery.stillMatches(item)
      guard !Task.isCancelled, ticket == serial else { return }
      guard verified else {
        message = L("无法确认\(item.name)的位置，请先刷新图标。")
        return
      }
      let result = await Snapshots.collect(
        [item], scale: scale, visibleBand: menuBand,
        discovery: discovery)
      guard !Task.isCancelled, ticket == serial, items.contains(item),
        CGPreflightScreenCaptureAccess() else { return }
      let unchanged = await discovery.stillMatches(item)
      guard !Task.isCancelled, ticket == serial, items.contains(item),
        CGPreflightScreenCaptureAccess() else { return }
      guard unchanged, let image = result[item.id] else {
        message = L("未能更新\(item.name)图标，已保留上次快照。")
        return
      }
      images[item.id] = NSImage(
        cgImage: image,
        size: NSSize(
          width: CGFloat(image.width) / scale,
          height: CGFloat(image.height) / scale))
      metrics = L("已更新 \(item.name) · \(images.count) 个快照")
    }
  }
  func snapshotScales(_ items: [Item], fallback: CGFloat) -> [String: CGFloat] {
    let displays = NSScreen.screens.map { ($0.quartzBand, $0.backingScaleFactor) }
    var result = [String: CGFloat]()
    for item in items {
      let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
      result[item.id] = displays.first { $0.0.contains(point) }?.1 ?? fallback
    }
    return result
  }
  func refreshStripImages(_ targets: [Item]) {
    snapshotJob?.cancel()
    guard ax, !screenLocked else { return }
    let ticket = serial
    snapshotJob = Task { [weak self, discovery] in
      guard !Task.isCancelled else { return }
      let trusted = await discovery.stripAccessGranted()
      guard !Task.isCancelled, self?.serial == ticket, self?.state == .floating else { return }
      guard trusted else {
        self?.updatePermissions(checkLogin: false)
        return
      }
      guard self?.capture == true, !targets.isEmpty else { return }
      let scale = self?.entry?.button?.window?.backingScaleFactor ?? 2
      let ids = Set(targets.map(\.id))
      // Quick glances use the cached icons without waking ScreenCaptureKit.
      try? await Task.sleep(for: .milliseconds(280))
      var unchanged = 0
      var misses = CaptureMisses()
      while !Task.isCancelled, self?.screenLocked == false, self?.serial == ticket, self?.state == .floating {
        guard self?.panel?.occlusionState.contains(.visible) == true else {
          try? await Task.sleep(for: .seconds(2))
          continue
        }
        let due = misses.due(ids)
        guard !due.isEmpty else {
          guard AXIsProcessTrusted() else {
            self?.updatePermissions(checkLogin: false)
            return
          }
          try? await Task.sleep(for: .seconds(2))
          continue
        }
        let fresh = await discovery.scan(
          ProcessInfoItem.targets(targets.filter { due.contains($0.id) }), y: targets[0].frame.midY
        ).filter { due.contains($0.id) }
        guard !Task.isCancelled, self?.serial == ticket else { return }
        let values = await Snapshots.collect(fresh, scale: scale, discovery: discovery)
        guard !Task.isCancelled, self?.serial == ticket, self?.state == .floating else { return }
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else {
          self?.updatePermissions(checkLogin: false)
          return
        }
        misses.record(Set(fresh.map(\.id)), captured: Set(values.keys))
        let changed = self?.applyStripImages(values, from: fresh, scale: scale) == true
        self?.dropStaleImages(fresh, renewed: Set(values.keys))
        let active = self?.stripHover == true || self?.persistent != true
        unchanged = changed || active ? 0 : unchanged + 1
        let delay = Interaction.refreshDelay(unchanged: unchanged, hovering: active,
          lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        try? await Task.sleep(for: .seconds(delay))
      }
    }
  }
  // An icon that cannot be captured while folded must not keep the old tint.
  func dropStaleImages(_ fresh: [Item], renewed: Set<String>) {
    for item in fresh where staleImages.remove(item.id) != nil && !renewed.contains(item.id) {
      images[item.id] = nil
    }
  }
  @discardableResult
  func applyStripImages(_ values: [String: CGImage], from fresh: [Item], scale: CGFloat) -> Bool {
    guard !values.isEmpty, !screenLocked else { return false }
    let scales = snapshotScales(fresh, fallback: scale)
    var hashes = snapshotHashes
    let live = Layout.reusableIcons(previous: fresh, current: strip.items)
    var next = images
    var changed = false
    for (id, img) in values where live.contains(id) {
      let scale = scales[id] ?? scale
      // Compare verified snapshots before invalidating every SwiftUI button.
      let size = NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)
      if let value = Snapshots.pixelHash(img) {
        if next[id]?.size == size, hashes[id] == value { continue }
        hashes[id] = value
      } else { hashes[id] = nil }
      next[id] = NSImage(cgImage: img, size: size)
      changed = true
    }
    if changed { images = next; snapshotHashes = hashes }
    return changed
  }
  func activate(_ item: Item, shortcut: Bool = false, secondary: Bool = false) {
    guard state == .floating || shortcut, !shortcut || item.unique, state != .paused,
      !ordinary, !aggregationPending, !moving, !busy, !entryObstructed,
      items.contains(item), let zone = layout.activationZone(for: item, shortcut: shortcut)
    else { return }
    guard AXIsProcessTrusted() else {
      updatePermissions()
      return
    }
    cancelJobs()
    // Each request supersedes the previous interaction. A second shortcut
    // must not inherit an open always-hidden section from the first one.
    switch zone {
    case .pinned:
      widen(b)
      narrow(a)
    case .folded:
      widen(a)
      narrow(b)
    case .hidden:
      narrow()
    }
    state = .interacting
    message = ""
    guard item.unique else {
      manual(L("未能唯一确认“\(item.name)”的位置，请点击原图标。"))
      return
    }
    let ticket = serial
    actionJob = Task { [weak self, discovery] in
      var resolved: Item?
      let display = (self?.entry?.button?.window?.screen ?? NSScreen.screens.first)?.frame ?? .zero
      for ms in [45, 65, 110, 160, 220] {
        try? await Task.sleep(for: .milliseconds(ms))
        guard self?.serial == ticket, !Task.isCancelled else { return }
        let found = await discovery.scan(
          ProcessInfoItem.targets([item]),
          y: item.frame.midY, fresh: true)
        guard self?.serial == ticket, !Task.isCancelled else { return }
        resolved = found.first(where: { $0.id == item.id && $0.unique })
        if let current = resolved, Interaction.unfolded(current.frame, on: display) { break }
      }
      guard let current = resolved else {
        if self?.items.contains(item) != true {
          self?.collapse()
          return
        }
        self?.manual(L("未能唯一确认“\(item.name)”的位置，请点击原图标。"))
        return
      }
      // This is an AX action on a resolved element, never a coordinate click.
      let bands = self?.menuBands ?? []
      let initial = await discovery.popups(current.pid, under: current.frame, bands: bands)
      guard self?.serial == ticket, !Task.isCancelled else { return }
      guard let owner = NSRunningApplication(processIdentifier: current.pid), !owner.isTerminated,
        owner.bundleIdentifier == current.bundle, self?.items.contains(item) == true
      else {
        self?.collapse()
        return
      }
      var result = await discovery.press(current, secondary: secondary)
      if result == .unavailable && secondary && !current.requiresAXPress, let band = self?.menuBand,
        Interaction.visibleIcon(current.frame, in: band) != nil,
        await discovery.hitTest(current), self?.serial == ticket, !Task.isCancelled, !owner.isTerminated,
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
      guard self?.serial == ticket, !Task.isCancelled else { return }
      switch result {
      case .unavailable:
        self?.manual(L("“\(item.name)”不提供此菜单动作，请直接点击原图标。"))
        return
      case .changed:
        self?.manual(L("“\(item.name)”位置已变化，请刷新图标。"))
        return
      case .failed(let code):
        self?.manual(L("“\(item.name)”未响应菜单操作（\(code)），请点击原图标。"))
        return
      case .accepted, .pending: break
      }
      guard self?.shouldMonitorActivation(ticket) == true else { return }
      var observed = MenuLifetime()
      var tick = 0
      var openSince: TimeInterval?
      while !Task.isCancelled {
        tick += 1
        let openFor = openSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
        try? await Task.sleep(for: .seconds(Interaction.popupPoll(openFor: openFor)))
        guard self?.shouldMonitorActivation(ticket) == true else { return }
        if owner.isTerminated {
          self?.collapse()
          return
        }
        let popup = !(await discovery.popups(current.pid, under: current.frame, bands: bands))
          .subtracting(initial).isEmpty
        let selected = popup || observed.sawPopup ? nil : await discovery.selected(current)
        guard let self, shouldMonitorActivation(ticket) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let phase = observed.update(popup: popup, selected: selected, now: now, delay: timeout)
        openSince = phase == .open ? openSince ?? now : nil
        switch phase {
        case .waiting: break
        case .open:
          let status = L("\(item.name) 菜单已打开")
          if menuFeedback != status { menuFeedback = status }
        case .countdown:
          let status = L("菜单已关闭，\(Int(timeout)) 秒后收起")
          if menuFeedback != status { menuFeedback = status }
        case .done:
          let idle = await menuInteractionIdle()
          guard shouldMonitorActivation(ticket) else { return }
          guard idle else { continue }
          collapse()
          return
        }
        if phase == .waiting && tick >= 10 { break }
      }
      if self?.shouldMonitorActivation(ticket) == true, let delay = self?.timeout {
        // Some menu extras open a document, or directly toggle a setting. They
        // never get a selected state. Give them the same grace period without
        // interrupting a visible popup or repeating the original press.
        self?.menuFeedback = L("未检测到菜单，\(Int(delay)) 秒后收起")
        var quietSince = ProcessInfo.processInfo.systemUptime
        openSince = nil
        while !Task.isCancelled && self?.serial == ticket {
          let openFor = openSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
          try? await Task.sleep(for: .seconds(max(0.35, Interaction.popupPoll(openFor: openFor))))
          guard self?.shouldMonitorActivation(ticket) == true else { return }
          if owner.isTerminated {
            self?.collapse()
            return
          }
          let now = ProcessInfo.processInfo.systemUptime
          // A slow app can present its panel after the first two seconds.
          let popup = !(await discovery.popups(current.pid, under: current.frame, bands: bands))
            .subtracting(initial).isEmpty
          let idle = await self?.menuInteractionIdle()
          guard let self, shouldMonitorActivation(ticket) else { return }
          openSince = popup ? openSince ?? now : nil
          if popup || idle != true {
            quietSince = now
          } else if now - quietSince >= timeout {
            collapse()
            return
          }
        }
      }
    }
  }
  // A different menu may have opened during this icon's countdown.
  // Check once at expiry and revalidate the job after the asynchronous probe.
  func menuInteractionIdle() async -> Bool {
    guard !menuOpen, NSEvent.pressedMouseButtons == 0 else { return false }
    if await menuProbe.trackingMenu(near: menuBands) { return false }
    return !menuOpen && NSEvent.pressedMouseButtons == 0
  }
  // Ordinary mode only knows where the user clicked. Menus are above the status
  // items, while a popover or panel shares their level.
  func nativeInterfaceOpen() async -> Bool {
    if await menuProbe.trackingMenu(near: menuBands) { return true }
    guard let clickedX, let before = await windowsBefore?.value else { return false }
    return !(await menuProbe.panels(under: clickedX, bands: menuBands)).subtracting(before).isEmpty
  }
  func shouldMonitorActivation(_ ticket: Int) -> Bool {
    guard !screenLocked, serial == ticket, !Task.isCancelled, state == .interacting,
      !aggregationPending else { return false }
    guard autoRehide else {
      menuFeedback = L("点击入口可收起图标")
      entry?.button?.toolTip = menuFeedback
      return false
    }
    return true
  }
  private func manual(_ text: String) {
    menuFeedback = ""
    message = text
    entry.button?.toolTip = text
    state = .interacting
  }
  func schedulePointerCheck() {
    schedulePositionCheck()
    guard let timer else { return }
    let hover = state == .closed && !quiet && Interaction.hoverTime(normal: ordinary, trigger: trigger) != nil
    installObservers(hover: hover)
    if !hover { hoverJob?.cancel(); hoverJob = nil }
    if hover && menuScreen(NSEvent.mouseLocation) == nil { dwell.reset() }
    let watch =
      !screenLocked && supported && !aggregationPending
      && ((state == .normal && !heldOpen)
        || (state == .floating && dismissStripOnExit && !persistent))
    timer.tolerance = 0.008
    timer.fireDate = watch ? Date(timeIntervalSinceNow: Interaction.pointerPoll) : .distantFuture
  }
  // A timer can fire just before the deadline. Don't add a whole polling
  // interval to the last few milliseconds of a dwell or dismissal.
  private func checkBeforeNextTick(_ remaining: TimeInterval) {
    guard let timer, remaining > 0, remaining < timer.timeInterval else { return }
    timer.fireDate = Date(timeIntervalSinceNow: remaining)
  }
  // The panel is reused when hidden. Its last frame must never cancel
  // the four-second keyboard preview in ordinary mode.
  var visibleStripFrame: CGRect? {
    guard state == .floating, let panel, panel.isVisible else { return nil }
    return panel.frame
  }
  func tick() {
    guard supported, !menuOpen, !moving, !aggregationPending, !screenLocked,
      state == .closed || state == .floating || state == .normal
    else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let mouse = NSEvent.mouseLocation
    let screen = menuScreen(mouse)
    if state == .closed {
      guard let screen, let interval = Interaction.hoverTime(normal: ordinary, trigger: trigger),
        NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.command)
      else {
        dwell.reset()
        hoverJob?.cancel()
        hoverJob = nil
        return
      }
      guard !dwell.latched else { return }
      hoverJob?.cancel()
      hoverJob = Task {
        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        let blank = await blankPoint(mouse, screen: screen)
        guard !Task.isCancelled else { return }
        hoverJob = nil
        guard blank, !screenLocked, !menuOpen, !moving, state == .closed,
          NSEvent.mouseLocation == mouse, menuScreen(mouse) == screen,
          NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.command),
          Interaction.hoverTime(normal: ordinary, trigger: trigger) == interval else { return }
        dwell.suppress()
        reveal(hover: true)
      }
      return
    }
    if heldOpen || (state == .floating && (persistent || !dismissStripOnExit)) { return }
    let stripFrame = visibleStripFrame
    if let limit = visibleUntil,
      Date() < limit && screen == nil && stripFrame?.contains(mouse) != true
    {
      return
    }
    visibleUntil = nil
    let inside = stripFrame?.insetBy(dx: -5, dy: -8).contains(mouse) == true
    if screen != nil || inside || NSEvent.pressedMouseButtons != 0 {
      outsideSince = nil
      return
    }
    if outsideSince == nil { outsideSince = now }
    guard let since = outsideSince else { return }
    let remaining = since + (state == .floating ? 0.28 : Interaction.normalLeaveDelay) - now
    if remaining > 0 {
      checkBeforeNextTick(remaining)
      return
    }
    if state == .normal && monitorPopup, !menuBands.isEmpty {
      guard popupJob == nil, now - lastPopupCheck >= 0.22 else { return }
      lastPopupCheck = now
      popupJob = Task {
        let open = await nativeInterfaceOpen()
        guard !Task.isCancelled else { return }
        popupJob = nil
        openSince = open ? openSince ?? now : nil
        if let openSince {
          timer?.fireDate = Date(
            timeIntervalSinceNow: Interaction.popupPoll(openFor: now - openSince))
        }
        if !open && outsideSince == since && !menuOpen && !moving
          && NSEvent.pressedMouseButtons == 0 && menuScreen(NSEvent.mouseLocation) == nil
        {
          monitorPopup = false
          collapse()
        }
      }
      return
    }
    collapse()
  }
}
