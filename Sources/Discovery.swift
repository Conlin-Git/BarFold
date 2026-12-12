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
      let key = stable ? process.bundle + "#" + label : "session:\(process.pid):\(index)"
      let suffix = children.count > 1 ? " · \(index+1)" : ""
      return Node(
        item: Item(
          id: key, name: process.name + suffix, pid: process.pid, bundle: process.bundle,
          frame: box, stable: stable, movable: unique && !process.bundle.hasPrefix("com.apple."),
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
  func press(_ item: Item) -> Bool {
    guard !Task.isCancelled, let node = resolve(item) else { return false }
    var actions: CFArray?
    guard AXUIElementCopyActionNames(node.element, &actions) == .success,
      let names = actions as? [String],
      let action = [kAXPressAction, kAXShowMenuAction].first(where: names.contains)
    else { return false }
    guard !Task.isCancelled else { return false }
    return AXUIElementPerformAction(node.element, action as CFString) == .success
  }
  // A positive selection followed by a negative one is useful evidence for standard menus.
  // Custom panels that expose no AX state are left open for manual folding.
  func selected(_ item: Item) -> Bool? {
    guard let node = resolve(item) else { return nil }
    return read(node.element, kAXSelectedAttribute) as? Bool
  }
}

enum Snapshots {
  static func collect(_ items: [Item], scale: CGFloat) async -> [String: CGImage] {
    guard !items.isEmpty, CGPreflightScreenCaptureAccess(),
      let content = try? await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: false)
    else { return [:] }
    let windows = content.windows.filter {
      $0.windowLayer == CGWindowLevelForKey(.statusWindow)
        || $0.windowLayer == CGWindowLevelForKey(.mainMenuWindow)
    }
    var output = [String: CGImage]()
    for item in items where !Task.isCancelled {
      let matches = windows.filter { w in
        (w.owningApplication?.processID == item.pid
          || w.owningApplication?.bundleIdentifier == "com.apple.controlcenter")
          && Geometry.reliableMatch(item.frame, w.frame)
          && abs(w.frame.height - item.frame.height) < 4
      }
      guard matches.count == 1, let window = matches.first else { continue }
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
      }
    }
    return output
  }
}
