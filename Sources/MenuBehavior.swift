import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum StatusIcon {
  enum ImportError: Error { case invisible }
  private static var cache = [String: NSImage]()
  static let symbols = [
    "macwindow", "ellipsis", "circle.fill", "capsule.lefthalf.filled", "cube", "leaf.fill",
    "flame.fill", "heart.fill", "chevron.down", "rectangle.compress.vertical", "square.stack.3d.up",
  ]
  static var file: URL {
    URL.applicationSupportDirectory.appendingPathComponent("BarFold/status.png")
  }
  static func image(_ name: String) -> NSImage? {
    if let existing = cache[name] { return existing }
    let result = load(name)
    cache[name] = result
    return result
  }
  static func reload() { cache.removeValue(forKey: "custom") }
  private static func load(_ name: String) -> NSImage? {
    if name == "transparent" { return NSImage(size: NSSize(width: 16, height: 16)) }
    if name == "custom", let rep = try? thumbnail(from: file),
      let template = try? isTemplate(rep)
    {
      let size = scale(CGSize(width: rep.pixelsWide, height: rep.pixelsHigh), to: 17)
      let out = NSImage(size: size)
      rep.size = size
      out.addRepresentation(rep)
      out.isTemplate = template
      return out
    }
    return NSImage(systemSymbolName: name, accessibilityDescription: "BarFold")
      ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: "BarFold")
  }
  static func scale(_ size: CGSize, to length: CGFloat) -> CGSize {
    let ratio = length / max(1, max(size.width, size.height))
    return CGSize(width: size.width * ratio, height: size.height * ratio)
  }
  static func choose() throws -> Bool {
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [.image]
    picker.allowsMultipleSelection = false
    picker.prompt = L("用作菜单栏图标")
    guard picker.runModal() == .OK, let url = picker.url else { return false }
    try importIcon(from: url, to: file)
    cache.removeValue(forKey: "custom")
    return true
  }
  private static func thumbnail(from url: URL) throws -> NSBitmapImageRep {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 64,
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return NSBitmapImageRep(cgImage: cg)
  }
  static func isTemplate(_ rep: NSBitmapImageRep) throws -> Bool {
    var visible = false, transparent = false
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
        if c.alphaComponent == 0 {
          transparent = true
          continue
        }
        visible = true
        if abs(c.redComponent - c.blueComponent) > 0.04
          || abs(c.redComponent - c.greenComponent) > 0.04 { return false }
      }
    }
    guard visible else { throw ImportError.invisible }
    return transparent
  }
  static func importIcon(from url: URL, to destination: URL) throws {
    let rep = try thumbnail(from: url)
    _ = try isTemplate(rep)
    guard let data = rep.representation(using: .png, properties: [:]) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: destination, options: .atomic)
  }
}

enum IconSpacing: String, CaseIterable, Identifiable {
  case system = "默认间隙"
  case compact = "较小间隙"
  case small = "小间隙"
  case tight = "无间隙"
  var id: Self { self }
  var values: [Int]? {
    switch self {
    case .system: return nil
    case .compact: return [10, 8]
    case .small: return [6, 4]
    case .tight: return [0, 0]
    }
  }
  static let keys = ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"]
  private static func read() -> [Int?] {
    keys.map {
      (CFPreferencesCopyValue(
        $0 as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost) as? NSNumber)?.intValue
    }
  }
  static var current: Self {
    let existing = read()
    return allCases.first { $0.values?.map { Optional($0) } == existing } ?? .system
  }
  private static func store(_ values: [Int?]) -> Bool {
    for (key, n) in zip(keys, values) {
      CFPreferencesSetValue(
        key as CFString, n.map { NSNumber(value: $0) }, kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
    return CFPreferencesSynchronize(
      kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
      && read() == values
  }
  @MainActor func confirm(in window: NSWindow, completion: @escaping () -> Void) {
    let dialog = NSAlert()
    dialog.messageText = L("更改这台 Mac 的菜单栏图标间隙？")
    dialog.informativeText =
      L("“\(localized(rawValue))”将影响当前用户的所有应用。注销后重新登录可使设置生效，BarFold 不会自动重启其他应用。选择默认间隙可还原首次调整前的值。")
    dialog.addButton(withTitle: L("应用更改"))
    dialog.addButton(withTitle: L("取消"))
    dialog.beginSheetModal(for: window) { response in
      if response == .alertFirstButtonReturn && apply(in: window) { completion() }
    }
  }
  @MainActor private func apply(in window: NSWindow) -> Bool {
    let prefs = UserDefaults.standard
    let key = "originalSpacing"
    let old = Self.read()
    if prefs.data(forKey: key) == nil { prefs.set(try? JSONEncoder().encode(old), forKey: key) }
    let saved = prefs.data(forKey: key).flatMap { try? JSONDecoder().decode([Int?].self, from: $0) }
    let restore = saved?.count == 2 ? saved! : [nil, nil]
    guard Self.store(values?.map { Optional($0) } ?? restore) else {
      _ = Self.store(old)
      let err = NSAlert()
      err.messageText = L("无法保存菜单栏间隙")
      DispatchQueue.main.async { err.beginSheetModal(for: window) }
      return false
    }
    if self == .system { prefs.removeObject(forKey: key) }
    return true
  }
}

extension Coordinator {
  var trigger: BarTrigger {
    BarTrigger(rawValue: defaults.string(forKey: "trigger") ?? "") ?? .icon
  }
  var ordinary: Bool { defaults.bool(forKey: "normal") }
  var aggregationPending: Bool { !ordinary && !ax }
  var scrollReveal: Bool { defaults.bool(forKey: "scrollReveal") }
  var persistent: Bool { !quiet && !ordinary && ax && defaults.bool(forKey: "keepStrip") }
  var managementStatus: String {
    if state == .paused { return L("已暂停管理") }
    if quiet { return L("静默模式") }
    if entryObstructed { return L("等待入口恢复") }
    if aggregationPending { return L("聚合模式 · 等待授权") }
    return ordinary ? L("普通模式") : L("聚合模式")
  }
  var timeout: TimeInterval { Interaction.delay(defaults.double(forKey: "delay")) }
  func installObservers(hover: Bool) {
    var mask: NSEvent.EventTypeMask = []
    if !screenLocked && !aggregationPending && supported {
      if hover { mask.insert(.mouseMoved) }
      if (state == .normal && !heldOpen) || state == .floating || pendingReveal != nil
        || (state == .closed && !quiet && !ordinary && trigger == .click) {
        mask.formUnion([.leftMouseDown, .rightMouseDown])
      }
      if scrollReveal && ((state == .closed && !quiet) || state == .normal || state == .floating) {
        mask.insert(.scrollWheel)
      }
    }
    guard monitorMask != mask else { return }
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
    localMonitor = nil
    globalMonitor = nil
    monitorMask = mask
    guard !mask.isEmpty else { return }
    localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      MainActor.assumeIsolated { self?.observePointer(event) }
      return event
    }
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      MainActor.assumeIsolated { self?.observePointer(event) }
    }
  }
  private func observePointer(_ event: NSEvent) {
    switch event.type {
    case .mouseMoved: tick()
    case .scrollWheel: observeScroll(event)
    default: observeClick(event)
    }
  }
  private func observeScroll(_ event: NSEvent) {
    // Coasting after the fingers left the trackpad is not a new gesture.
    guard event.momentumPhase.isEmpty, let screen = menuScreen(NSEvent.mouseLocation) else { return }
    let vertical = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : 0
    guard let direction = scroll.feed(
      event.isDirectionInvertedFromDevice ? vertical : -vertical,
      precise: event.hasPreciseScrollingDeltas,
      began: !event.phase.isDisjoint(with: [.began, .mayBegin]),
      now: ProcessInfo.processInfo.systemUptime) else { return }
    scrolled(direction, at: NSEvent.mouseLocation, on: screen)
  }
  // Some menu bar apps react to scrolling themselves. Only the empty part counts.
  func scrolled(_ direction: ScrollGesture.Direction, at mouse: CGPoint, on screen: NSScreen) {
    func applies() -> Bool {
      guard scrollReveal, supported, !menuOpen, !moving, !screenLocked, !aggregationPending,
        !entryObstructed, NSEvent.pressedMouseButtons == 0 else { return false }
      return direction == .down
        ? state == .closed && !quiet : state == .normal || (state == .floating && !persistent)
    }
    guard applies() else { return }
    hoverJob?.cancel()
    hoverJob = Task {
      let blank = await blankPoint(mouse, screen: screen)
      guard !Task.isCancelled else { return }
      hoverJob = nil
      guard blank, applies() else { return }
      if direction == .down {
        dwell.suppress()
        reveal(hover: true)
      } else {
        dismissHold()
        collapse()
      }
    }
  }
  func menuScreen(_ point: NSPoint) -> NSScreen? {
    NSScreen.screens.first { screen in
      Interaction.inMenuBar(point, screen: screen.frame, height: screen.menuBarHeight)
    }
  }
  // Query only the menu strip. Avoid hit-testing over titles, status items, notches and system controls.
  func blankPoint(_ point: CGPoint, screen: NSScreen) async -> Bool {
    guard let primary = NSScreen.screens.first, NSMenu.menuBarVisible() else { return false }
    let band = CGRect(
      x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY, width: screen.frame.width,
      height: screen.menuBarHeight)
    let cg = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    let now = ProcessInfo.processInfo.systemUptime
    let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
    if now - cachedAt > 0.45 || cachedBand != band || activePID != pid {
      let regions = await menuProbe.regions(in: band, pid: ax ? pid : nil)
      guard !Task.isCancelled, pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
      else { return false }
      activePID = pid
      cachedAt = now
      cachedBand = band
      blocked = regions
      blocked.append(CGRect(x: band.maxX - 130, y: band.minY, width: 130, height: band.height))
      if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
        blocked.append(CGRect(x: l.maxX, y: band.minY, width: r.minX - l.maxX, height: band.height))
      }
      if let f = entry.button?.window?.frame, screen.frame.intersects(f) {
        blocked.append(
          CGRect(x: f.minX, y: band.minY, width: band.maxX - f.minX, height: band.height))
      }
    }
    return Interaction.blank(cg, on: band, excluding: blocked)
  }
  func observeClick(_ event: NSEvent) {
    guard supported, !moving, !menuOpen, state != .paused, !aggregationPending else { return }
    // The pointer can already be outside by the time a queued panel event arrives.
    // Never dismiss the strip before its own button receives the press.
    if let origin = event.window, origin === panel || origin === entry?.button?.window
      || origin === b?.button?.window || origin === a?.button?.window { return }
    let mouse: CGPoint
    if let window = event.window {
      mouse = window.convertPoint(toScreen: event.locationInWindow)
    } else if let point = event.cgEvent?.location, let primary = NSScreen.screens.first {
      mouse = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    } else {
      mouse = NSEvent.mouseLocation
    }
    let down = event.type == .leftMouseDown || event.type == .rightMouseDown
    if down { cancelQueuedEntry() }
    if state == .normal && down && !heldOpen {
      // A click inside an open panel must not end the watch on that panel.
      if menuScreen(mouse) != nil {
        monitorPopup = true
        clickedX = mouse.x
      }
      outsideSince = nil
      lastPopupCheck = 0
      timer?.fireDate = Date(timeIntervalSinceNow: Interaction.pointerPoll)
    }
    // The eye toggles on release. Don't dismiss on its mouse-down or the
    // same click would immediately reopen the preview.
    if event.window === window, let host = window?.contentView,
      previewButtonFrame.contains(host.convert(event.locationInWindow, from: nil))
    { return }
    if state == .floating, down, !persistent,
      !(entry.button?.window?.frame.contains(mouse) ?? false),
      !(panel?.isVisible == true && panel?.frame.contains(mouse) == true)
    {
      collapse()
      return
    }
    guard event.type == .leftMouseDown, state == .closed, !quiet,
      !ordinary, trigger == .click,
      !event.modifierFlags.contains(.command), let screen = menuScreen(mouse),
      !(entry.button?.window?.frame.contains(mouse) ?? false)
    else { return }
    hoverJob?.cancel()
    hoverJob = Task {
      let blank = await blankPoint(mouse, screen: screen)
      guard !Task.isCancelled else { return }
      hoverJob = nil
      guard blank, !ordinary, trigger == .click, !menuOpen, !moving else { return }
      if state == .closed { reveal() }
    }
  }
  func selectMode(normal: Bool) {
    guard supported, !moving else { return }
    let changed = ordinary != normal
    if changed { defaults.set(normal, forKey: "normal") }
    // A selected radio can be pressed again after granting access in Settings.
    updatePermissions(checkLogin: false)
    if changed { modeChanged() }
  }
  // The new mode is stored already. Otoha writes it without going through selectMode.
  func modeChanged() {
    closeSearch()
    updateSymbol()
    syncShortcuts()
    dwell.reset()
    hoverJob?.cancel()
    hoverJob = nil
    guard state != .paused else { return }
    if ordinary && (state == .floating || state == .closed) {
      stopMembership(clear: true)
      if state == .floating { collapse(force: true) }
      schedulePointerCheck()
      return
    }
    expand()
    rescanSoon(close: !layoutSession)
  }
  func setPinned(_ enabled: Bool) {
    guard !ordinary, ax, enabled != persistent else { return }
    defaults.set(enabled, forKey: "keepStrip")
    pinnedChanged()
  }
  func pinnedChanged() {
    if persistent && state == .closed {
      reveal(hover: true)
    } else if persistent && state == .expanded && !layoutSession {
      collapse()
    } else if !persistent && state == .floating {
      dismissStripOnExit = true
      outsideSince = nil
    }
    schedulePointerCheck()
    if defaults.bool(forKey: "keepStrip") && !defaults.bool(forKey: "skipPinHint") {
      showHint(L("工具条已锁定，再次点击锁形按钮即可解锁。"))
      defaults.set(true, forKey: "skipPinHint")
    }
  }
  func showHint(_ text: String) {
    guard let screen = panel?.screen ?? entry?.button?.window?.screen ?? NSScreen.main else { return }
    let label = NSTextField(labelWithString: text)
    label.sizeToFit()
    let frame = screen.visibleFrame
    let hint = NSPanel(contentRect: NSRect(x: frame.maxX - label.frame.width - 40,
      y: frame.maxY - 96, width: label.frame.width + 24, height: 40),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    hint.level = .floating
    hint.ignoresMouseEvents = true
    hint.hasShadow = true
    label.setFrameOrigin(NSPoint(x: 12, y: 11))
    hint.contentView?.addSubview(label)
    hint.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { hint.orderOut(nil) }
  }
}

extension Discovery {
  func regions(in band: CGRect, pid: pid_t?) -> [CGRect] {
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    var blocked = windows.compactMap { w -> CGRect? in
      guard let layer = w[kCGWindowLayer as String] as? Int,
        layer >= CGWindowLevelForKey(.mainMenuWindow),
        let info = w[kCGWindowBounds as String] as? NSDictionary,
        let r = CGRect(dictionaryRepresentation: info), r.intersects(band),
        r.width < band.width * 0.88, r.height <= band.height + 8
      else { return nil }
      return r
    }
    blocked.append(Interaction.titleRegion(on: band, menuWidth: pid.flatMap(Self.menuWidth)))
    return blocked
  }
  nonisolated static func menuWidth(_ pid: pid_t) -> CGFloat? {
    let app = AXUIElementCreateApplication(pid)
    func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
      AXUIElementSetMessagingTimeout(item, 0.04)
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else {
        return nil
      }
      return value
    }
    guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let menu = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]
    else { return nil }
    var origin = CGPoint.zero
    if let p = attribute(bar as! AXUIElement, kAXPositionAttribute),
      CFGetTypeID(p) == AXValueGetTypeID()
    {
      AXValueGetValue(p as! AXValue, .cgPoint, &origin)
    }
    for child in menu.reversed().prefix(4) {
      if Task.isCancelled { return nil }
      guard let p = attribute(child, kAXPositionAttribute),
        let s = attribute(child, kAXSizeAttribute),
        CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
      else { continue }
      var point = CGPoint.zero
      var size = CGSize.zero
      if AXValueGetValue(p as! AXValue, .cgPoint, &point),
        AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0
      {
        return point.x + size.width - origin.x
      }
    }
    return nil
  }
}
