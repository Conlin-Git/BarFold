import AppKit
import ApplicationServices
import ScreenCaptureKit

struct ProcessInfoItem: Sendable {
  let pid: pid_t
  let bundle: String
  let name: String

  @MainActor static func running() -> [Self] {
    NSWorkspace.shared.runningApplications.compactMap { app in
      guard let bundle = app.bundleIdentifier, app != .current, !app.isTerminated,
        app.activationPolicy != .prohibited
          || ["com.apple.controlcenter", "com.apple.systemuiserver"].contains(bundle)
      else { return nil }
      return Self(pid: app.processIdentifier, bundle: bundle, name: app.localizedName ?? bundle)
    }
  }
}

// All AX handles stay on this serial executor, including when a process times out.
actor Discovery {
  private var retryAfter: [pid_t: Date] = [:]
  private struct Node {
    let item: Item
    let element: AXUIElement
  }
  private func read(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else { return nil }
    return value
  }
  private func frame(_ element: AXUIElement) -> CGRect? {
    guard let p = read(element, kAXPositionAttribute), let s = read(element, kAXSizeAttribute),
      CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
      AXValueGetValue(s as! AXValue, .cgSize, &size),
      size.width > 1, size.width < 800, size.height > 1, size.height < 100
    else { return nil }
    return CGRect(origin: point, size: size)
  }
  private func nodes(_ process: ProcessInfoItem) -> [Node] {
    let app = AXUIElementCreateApplication(process.pid)
    AXUIElementSetMessagingTimeout(app, 0.12)
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &value)
    if result == .cannotComplete { retryAfter[process.pid] = Date().addingTimeInterval(30) }
    guard result == .success, let bar = value, CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let children = read(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]
    else { return [] }
    let labels = children.map { read($0, kAXIdentifierAttribute) as? String ?? "" }
    return children.enumerated().compactMap { index, el in
      guard let box = frame(el) else { return nil }
      let label = labels[index]
      let stable = !label.isEmpty && labels.filter { $0 == label }.count == 1
      let unique = stable || children.count == 1
      let key =
        stable
        ? process.bundle + "#" + label
        : (children.count == 1 ? process.bundle + "#single" : "session:\(process.pid):\(index)")
      let suffix = children.count > 1 ? " · \(index+1)" : ""
      return Node(
        item: Item(
          id: key, name: process.name + suffix, pid: process.pid, bundle: process.bundle,
          frame: box, stable: unique, movable: unique && !process.bundle.hasPrefix("com.apple."),
          unique: unique), element: el)
    }
  }
  func scan(_ processes: [ProcessInfoItem], y: CGFloat) -> [Item] {
    guard AXIsProcessTrusted() else { return [] }
    var result = [Item]()
    for p in processes where (retryAfter[p.pid] ?? .distantPast) < Date() {
      if Task.isCancelled { return [] }
      result += nodes(p).map(\.item).filter { abs($0.frame.midY - y) < 8 }
    }
    let groups = Dictionary(grouping: result, by: \.id)
    return result.filter { groups[$0.id]?.count == 1 }.sorted { $0.frame.minX < $1.frame.minX }
  }
  private func resolve(_ item: Item) -> Node? {
    guard AXIsProcessTrusted(), item.unique else { return nil }
    let matches = nodes(.init(pid: item.pid, bundle: item.bundle, name: item.name)).filter {
      $0.item.id == item.id && $0.item.unique
    }
    guard matches.count == 1, let node = matches.first,
      Geometry.reliableMatch(item.frame, node.item.frame)
    else { return nil }
    return node
  }
  func hitTest(_ item: Item) -> Bool {
    guard resolve(item) != nil else { return false }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.12)
    var el: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(system, Float(item.frame.midX), Float(item.frame.midY), &el)
        == .success,
      let el, let actual = frame(el), Geometry.reliableMatch(item.frame, actual)
    else { return false }
    var pid: pid_t = 0
    return AXUIElementGetPid(el, &pid) == .success && pid == item.pid
  }
  enum PressResult: Equatable {
    case accepted, pending, unavailable, changed
    case failed(Int32)
  }
  func press(_ item: Item, secondary: Bool = false) -> PressResult {
    guard !Task.isCancelled, let node = resolve(item) else { return .changed }
    var actions: CFArray?
    guard AXUIElementCopyActionNames(node.element, &actions) == .success,
      let names = actions as? [String]
    else { return .unavailable }
    let choices = secondary ? [kAXShowMenuAction] : [kAXPressAction, kAXShowMenuAction]
    guard let action = choices.first(where: names.contains) else {
      // For a standard single-menu extra AXPress opens its only attached menu.
      if secondary, names.contains(kAXPressAction), hasAttachedMenu(node.element) {
        return perform(kAXPressAction, on: node.element)
      }
      return .unavailable
    }
    return perform(action, on: node.element)
  }
  private func hasAttachedMenu(_ element: AXUIElement) -> Bool {
    guard let children = read(element, kAXChildrenAttribute) as? [AXUIElement] else { return false }
    return children.contains { read($0, kAXRoleAttribute) as? String == kAXMenuRole }
  }
  private func perform(_ action: String, on element: AXUIElement) -> PressResult {
    guard !Task.isCancelled else { return .changed }
    // Tracking a native menu may block the target's reply. Never repeat an uncertain press.
    AXUIElementSetMessagingTimeout(element, 0.6)
    let result = AXUIElementPerformAction(element, action as CFString)
    switch result {
    case .success: return .accepted
    case .cannotComplete: return .pending
    default: return .failed(result.rawValue)
    }
  }
  // An attached AXMenu can exist even when closed. Track newly visible popups
  // of this owner separately, without reading their contents or names.
  func popups(_ pid: pid_t) -> Set<CGWindowID> {
    let list =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    return Set(
      list.compactMap { info -> CGWindowID? in
        guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
          let layer = info[kCGWindowLayer as String] as? Int,
          layer > CGWindowLevelForKey(.statusWindow),
          let box = info[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: box), rect.height > 12, rect.width > 12
        else { return nil }
        return info[kCGWindowNumber as String] as? CGWindowID
      })
  }
  func selected(_ item: Item) -> Bool? {
    guard let node = resolve(item) else { return nil }
    return read(node.element, kAXSelectedAttribute) as? Bool
  }
}

enum Snapshots {
  static func collect(
    _ items: [Item], scale: CGFloat, visibleBand: CGRect? = nil, discovery: Discovery? = nil
  ) async -> [String: CGImage] {
    guard !items.isEmpty, CGPreflightScreenCaptureAccess(),
      let content = try? await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: false)
    else { return [:] }
    let windows = content.windows.filter {
      $0.windowLayer >= CGWindowLevelForKey(.mainMenuWindow)
        && $0.windowLayer <= CGWindowLevelForKey(.statusWindow) + 1
    }
    var output = [String: CGImage]()
    for item in items where !Task.isCancelled {
      let matches = windows.filter { w in
        (w.owningApplication?.processID == item.pid
          || w.owningApplication?.bundleIdentifier == "com.apple.controlcenter")
          && Interaction.matchesIcon(item.frame, w.frame)
      }
      if matches.count == 1, let window = matches.first {
        let c = SCStreamConfiguration()
        c.showsCursor = false
        c.capturesAudio = false
        c.ignoreShadowsSingleWindow = true
        c.width = max(1, Int(window.frame.width * scale))
        c.height = max(1, Int(window.frame.height * scale))
        if let image = try? await SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: c),
          let data = image.dataProvider?.data, let pixels = CFDataGetBytePtr(data),
          image.bitsPerPixel == 32,
          stride(from: 3, to: CFDataGetLength(data), by: 4).contains(where: { pixels[$0] > 32 })
        {
          output[item.id] = image
          continue
        }
      }
      // Some menu extras are composited by Control Center and have no independent window.
      // Limit the fallback to a visible, identity-checked status item while expanded.
      guard let band = visibleBand, let discovery, item.unique,
        let rect = Interaction.visibleIcon(item.frame, in: band),
        await discovery.hitTest(item), !Task.isCancelled, CGPreflightScreenCaptureAccess(),
        let image = try? await SCScreenshotManager.captureImage(in: rect),
        !Task.isCancelled, await discovery.hitTest(item)
      else { continue }
      output[item.id] = image
    }
    return output
  }
}
