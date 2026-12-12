import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum StatusIcon {
  static let symbols = [
    "macwindow", "ellipsis", "circle.fill", "capsule.lefthalf.filled", "cube", "leaf.fill",
    "flame.fill", "heart.fill", "chevron.down", "rectangle.compress.vertical", "square.stack.3d.up",
  ]
  static var file: URL {
    URL.applicationSupportDirectory.appendingPathComponent("BarFold/status.png")
  }
  static func image(_ name: String) -> NSImage? {
    if name == "transparent" { return NSImage(size: NSSize(width: 16, height: 16)) }
    if name == "custom", let bytes = try? Data(contentsOf: file),
      let rep = NSBitmapImageRep(data: bytes)
    {
      let size = scale(CGSize(width: rep.pixelsWide, height: rep.pixelsHigh), to: 17)
      let out = NSImage(size: size)
      rep.size = size
      out.addRepresentation(rep)
      var mono = true
      var transparent = false
      for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
          guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
          if c.alphaComponent < 0.05 {
            transparent = true
            continue
          }
          if abs(c.redComponent - c.blueComponent) > 0.04
            || abs(c.redComponent - c.greenComponent) > 0.04
          {
            mono = false
          }
        }
      }
      out.isTemplate = mono && transparent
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
    picker.prompt = "用作菜单栏图标"
    guard picker.runModal() == .OK, let url = picker.url else { return false }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 64,
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileReadCorruptFile) }
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file, options: .atomic)
    return true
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
  @MainActor func confirm() -> Bool {
    let dialog = NSAlert()
    dialog.messageText = "更改这台 Mac 的菜单栏图标间隙？"
    dialog.informativeText =
      "“" + rawValue + "”将影响当前用户的所有应用。注销后重新登录可使设置生效，BarFold 不会自动重启其他应用。选择默认间隙可还原首次调整前的值。"
    dialog.addButton(withTitle: "应用更改")
    dialog.addButton(withTitle: "取消")
    guard dialog.runModal() == .alertFirstButtonReturn else { return false }
    let prefs = UserDefaults.standard
    let key = "originalSpacing"
    let old = Self.read()
    if prefs.data(forKey: key) == nil { prefs.set(try? JSONEncoder().encode(old), forKey: key) }
    let saved = prefs.data(forKey: key).flatMap { try? JSONDecoder().decode([Int?].self, from: $0) }
    let restore = saved?.count == 2 ? saved! : [nil, nil]
    guard Self.store(values?.map { Optional($0) } ?? restore) else {
      _ = Self.store(old)
      let err = NSAlert()
      err.messageText = "无法保存菜单栏间隙"
      err.runModal()
      return false
    }
    if self == .system { prefs.removeObject(forKey: key) }
    return true
  }
}

extension Coordinator {
  var trigger: BarTrigger {
    BarTrigger(rawValue: defaults.string(forKey: "trigger") ?? "") ?? .hover
  }
  var ordinary: Bool { defaults.bool(forKey: "normal") || !ax }
  var persistent: Bool { !ordinary && defaults.bool(forKey: "keepStrip") }
  var timeout: TimeInterval { Interaction.delay(defaults.double(forKey: "delay")) }
  func installObservers() {
    for local in [false, true] {
      let mask: NSEvent.EventTypeMask = [
        .leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp,
      ]
      if local {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
          MainActor.assumeIsolated { self?.observeClick(event) }
          return event
        }
      } else {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
          MainActor.assumeIsolated { self?.observeClick(event) }
        }
      }
    }
  }
  func menuScreen(_ point: NSPoint) -> NSScreen? {
    NSScreen.screens.first { screen in
      screen.frame.contains(point)
        && point.y >= screen.frame.maxY
          - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
    }
  }
  // Query only the menu strip. Avoid hit-testing over titles, status items, notches and system controls.
  func blankPoint(_ point: CGPoint, screen: NSScreen) -> Bool {
    guard let primary = NSScreen.screens.first, NSMenu.menuBarVisible() else { return false }
    let band = CGRect(
      x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY, width: screen.frame.width,
      height: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness))
    let cg = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
    let now = ProcessInfo.processInfo.systemUptime
    if now - cachedAt > 0.45 || cachedBand != band
      || activePID != NSWorkspace.shared.frontmostApplication?.processIdentifier
    {
      activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
      cachedAt = now
      cachedBand = band
      let windows =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
      blocked = windows.compactMap { w -> CGRect? in
        guard let layer = w[kCGWindowLayer as String] as? Int,
          layer >= CGWindowLevelForKey(.mainMenuWindow),
          let info = w[kCGWindowBounds as String] as? NSDictionary,
          let r = CGRect(dictionaryRepresentation: info),
          r.intersects(band), r.width < band.width * 0.88, r.height <= band.height + 8
        else { return nil }
        return r
      }
      var end = band.minX + min(600, band.width * 0.46)
      if ax, let pid = activePID, let edge = Discovery.menuEdge(pid) { end = edge }
      blocked.append(
        CGRect(x: band.minX, y: band.minY, width: max(72, end - band.minX), height: band.height))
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
    guard supported, !moving, !menuOpen, state != .paused else { return }
    let mouse = NSEvent.mouseLocation
    let down = event.type == .leftMouseDown || event.type == .rightMouseDown
    if state == .normal || state == .interacting {
      if down && menuScreen(mouse) != nil {
        normalArmed = false
      } else if down && menuScreen(mouse) == nil && state == .normal {
        normalArmed = true
        outsideSince = Date()
      }
    }
    if state == .floating, down, panel?.frame.contains(mouse) != true,
      menuScreen(mouse) == nil, !persistent
    {
      collapse()
      return
    }
    guard Interaction.permitsClick(normal: ordinary, trigger: trigger, onEntry: false),
      event.type == .leftMouseUp,
      !event.modifierFlags.contains(.command), let screen = menuScreen(mouse),
      !(entry.button?.window?.frame.contains(mouse) ?? false),
      blankPoint(mouse, screen: screen)
    else { return }
    if event.window != nil
      && (event.window === b.button?.window || event.window === a.button?.window)
    {
      return
    }
    if state == .closed { reveal() } else if state == .floating { collapse() }
  }
  func switchMode() {
    if state == .paused { return }
    expand()
    collapse()
  }
  func togglePinned() {
    if persistent && state == .closed {
      reveal(hover: true)
    } else if !persistent && state == .floating {
      collapse()
    }
  }
}

extension Discovery {
  nonisolated static func menuEdge(_ pid: pid_t) -> CGFloat? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.04)
    func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else {
        return nil
      }
      return value
    }
    guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let menu = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]
    else { return nil }
    for child in menu.reversed().prefix(4) {
      guard let p = attribute(child, kAXPositionAttribute),
        let s = attribute(child, kAXSizeAttribute),
        CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
      else { continue }
      var point = CGPoint.zero
      var size = CGSize.zero
      if AXValueGetValue(p as! AXValue, .cgPoint, &point),
        AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0
      {
        return point.x + size.width
      }
    }
    return nil
  }
}
