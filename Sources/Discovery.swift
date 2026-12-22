import AppKit
import ApplicationServices
import ScreenCaptureKit

struct ProcessInfoItem: Sendable {
  let pid: pid_t
  let bundle: String
  let name: String

  @MainActor static func running() -> [Self] {
    NSWorkspace.shared.runningApplications.compactMap { Self.process($0) }
  }
  @MainActor static func process(_ app: NSRunningApplication) -> Self? {
    guard let bundle = app.bundleIdentifier, app != .current, !app.isTerminated,
      app.activationPolicy != .prohibited
        || ["com.apple.controlcenter", "com.apple.systemuiserver"].contains(bundle)
    else { return nil }
    return Self(pid: app.processIdentifier, bundle: bundle, name: app.localizedName ?? bundle)
  }
  @MainActor static func targets(_ items: [Item]) -> [Self] {
    var seen = Set<pid_t>()
    return items.compactMap { item in
      guard seen.insert(item.pid).inserted,
        let app = NSRunningApplication(processIdentifier: item.pid),
        app.bundleIdentifier == item.bundle
      else { return nil }
      return Self.process(app)
    }
  }

  // Launched outside LaunchServices, an app has no launch date.
  @MainActor var startedRecently: Bool {
    guard !bundle.hasPrefix("com.apple."),
      let app = NSRunningApplication(processIdentifier: pid) else { return false }
    return app.launchDate.map { $0.timeIntervalSinceNow > -120 } ?? true
  }

  // Count identifiers before dropping items whose frames are temporarily
  // unavailable. A hidden sibling still makes a repeated label ambiguous.
  func identify(_ rows: [(label: String, frame: CGRect?)]) -> [(index: Int, item: Item)] {
    let counts = rows.reduce(into: [String: Int]()) { $0[$1.label, default: 0] += 1 }
    return rows.enumerated().compactMap { index, row in
      guard !Task.isCancelled, let frame = row.frame else { return nil }
      let stable = !row.label.isEmpty && counts[row.label] == 1
      let unique = stable || rows.count == 1
      let key =
        stable
        ? bundle + "#" + row.label
        : (rows.count == 1 ? bundle + "#single" : "session:\(pid):\(index)")
      let suffix = rows.count > 1 ? " · \(index + 1)" : ""
      let item = Item(
        id: key,
        name: Item.displayName(bundle: bundle, identifier: row.label, fallback: name + suffix),
        pid: pid, bundle: bundle, frame: frame, stable: unique,
        movable: Item.canMove(bundle: bundle, identifier: row.label, unique: unique), unique: unique)
      return (index, item)
    }
  }
}

// Use monotonic deadlines. Scans often cover only the open strip's apps, so a
// PID missing from one scan need not have exited. Evict by age instead.
struct ScanBackoff {
  private var deadlines = [pid_t: (bundle: String, until: ContinuousClock.Instant)]()
  var count: Int { deadlines.count }
  mutating func expire(at now: ContinuousClock.Instant = .now) {
    guard !deadlines.isEmpty else { return }
    deadlines = deadlines.filter { $0.value.until > now }
  }
  mutating func record(_ process: ProcessInfoItem, at now: ContinuousClock.Instant = .now) {
    deadlines[process.pid] = (process.bundle, now + .seconds(30))
  }
  mutating func remove(_ process: ProcessInfoItem) { deadlines[process.pid] = nil }
  func skips(_ process: ProcessInfoItem) -> Bool {
    deadlines[process.pid]?.bundle == process.bundle
  }
}

// All AX handles stay on this serial executor, including when a process times out.
actor Discovery {
  private var backoff = ScanBackoff()
  private var knownEmpty = ScanBackoff()
  private struct Timeout: Error {}
  private struct Node {
    let item: Item
    let element: AXUIElement
  }
  private func read(_ el: AXUIElement, _ key: String) throws -> CFTypeRef? {
    try Task.checkCancellation()
    // AX timeouts belong to individual handles. A child does not inherit
    // the timeout of the application or the menu bar we obtained it from.
    AXUIElementSetMessagingTimeout(el, 0.12)
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(el, key as CFString, &value)
    if status == .cannotComplete { throw Timeout() }
    return status == .success ? value : nil
  }
  private func frame(_ position: CFTypeRef?, _ sizeValue: CFTypeRef?) -> CGRect? {
    guard let p = position, let s = sizeValue,
      CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
      AXValueGetValue(s as! AXValue, .cgSize, &size),
      point.x.isFinite, point.y.isFinite,
      size.width > 1, size.width < 800, size.height > 1, size.height < 100
    else { return nil }
    return CGRect(origin: point, size: size)
  }
  private func attributes(_ element: AXUIElement) throws -> (label: String, frame: CGRect?) {
    try Task.checkCancellation()
    AXUIElementSetMessagingTimeout(element, 0.12)
    let keys = [kAXIdentifierAttribute, kAXPositionAttribute, kAXSizeAttribute]
    var values: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values)
    if status == .cannotComplete { throw Timeout() }
    if status == .success, let fields = values as? [AnyObject], fields.count == keys.count {
      return (fields[0] as? String ?? "", frame(fields[1], fields[2]))
    }
    // Some third-party extras only implement individual attribute requests.
    return try (
      read(element, kAXIdentifierAttribute) as? String ?? "",
      frame(read(element, kAXPositionAttribute), read(element, kAXSizeAttribute)))
  }
  private func nodes(_ process: ProcessInfoItem) -> [Node] {
    // A timeout, cancellation or failed lookup must never inherit a previous empty result.
    knownEmpty.remove(process)
    do {
      let result = try readNodes(process)
      if result.isEmpty && !Task.isCancelled { knownEmpty.record(process) }
      return result
    } catch is Timeout {
      backoff.record(process)
      return []
    } catch {
      return []
    }
  }
  private func readNodes(_ process: ProcessInfoItem) throws -> [Node] {
    let app = AXUIElementCreateApplication(process.pid)
    guard let bar = try read(app, kAXExtrasMenuBarAttribute),
      CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let children = try read(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]
    else { return [] }
    let rows = try children.map(attributes)
    return process.identify(rows).map { Node(item: $0.item, element: children[$0.index]) }
  }
  // A fresh scan serves a bounded launch check or a request the user is waiting
  // for. One late or empty reply must not hide the app from it for 30 seconds.
  func scan(_ processes: [ProcessInfoItem], y: CGFloat, fresh: Bool = false) -> [Item] {
    guard !Task.isCancelled, AXIsProcessTrusted() else { return [] }
    backoff.expire()
    knownEmpty.expire()
    // Never skip a first encounter or a targeted scan. Hosted extras may lack a window.
    let broad = !fresh && processes.count > 12
    var owners = Set<pid_t>()
    if broad, let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] {
      owners = Set(windows.compactMap { w -> pid_t? in
        guard let layer = w[kCGWindowLayer as String] as? Int,
          layer >= CGWindowLevelForKey(.mainMenuWindow), layer <= CGWindowLevelForKey(.statusWindow) + 1
        else { return nil }
        return w[kCGWindowOwnerPID as String] as? pid_t
      })
    }
    var result = [Item]()
    // Startup can briefly block AX. The bounded launch checks must be able
    // to recover before the normal 30-second timeout expires.
    for p in processes where fresh || !backoff.skips(p) {
      if broad && !owners.isEmpty && !owners.contains(p.pid) && !p.bundle.hasPrefix("com.apple.")
        && knownEmpty.skips(p) { continue }
      if Task.isCancelled { return [] }
      result += autoreleasepool {
        let found = nodes(p)
        if !found.isEmpty { backoff.remove(p) }
        return found.map(\.item).filter { abs($0.frame.midY - y) < 16 }
      }
    }
    let groups = Dictionary(grouping: result, by: \.id)
    return result.filter { groups[$0.id]?.count == 1 }.sorted { $0.frame.minX < $1.frame.minX }
  }
  private func resolve(_ item: Item) -> Node? {
    guard !Task.isCancelled, AXIsProcessTrusted(), item.unique,
      NSRunningApplication(processIdentifier: item.pid)?.bundleIdentifier == item.bundle
    else { return nil }
    let matches = nodes(.init(pid: item.pid, bundle: item.bundle, name: item.name)).filter {
      $0.item.id == item.id && $0.item.unique
    }
    guard matches.count == 1, let node = matches.first,
      Geometry.reliableMatch(item.frame, node.item.frame)
    else { return nil }
    return node
  }
  func stillMatches(_ item: Item) -> Bool {
    resolve(item) != nil
  }
  func hitTest(_ item: Item) -> Bool {
    guard resolve(item) != nil else { return false }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.12)
    var el: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(system, Float(item.frame.midX), Float(item.frame.midY), &el)
        == .success,
      let el, let actual = try? attributes(el).frame, Geometry.reliableMatch(item.frame, actual)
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
    if item.requiresAXPress {
      guard names.contains(kAXPressAction) else { return .unavailable }
      return perform(kAXPressAction, on: node.element)
    }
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
    guard let children = try? read(element, kAXChildrenAttribute) as? [AXUIElement] else { return false }
    return children.contains { (try? read($0, kAXRoleAttribute)) as? String == kAXMenuRole }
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
  func popups(_ pid: pid_t, under icon: CGRect, bands: [CGRect]) -> Set<CGWindowID> {
    Self.popups(in: Self.windowsOnScreen(), pid: pid, under: icon.midX, bands: bands)
  }
  static func popups(
    in list: [[String: Any]], pid: pid_t, under x: CGFloat, bands: [CGRect]
  ) -> Set<CGWindowID> {
    Set(
      list.compactMap { info -> CGWindowID? in
        guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
          let layer = info[kCGWindowLayer as String] as? Int,
          let box = info[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: box), rect.height > 12, rect.width > 12,
          layer > CGWindowLevelForKey(.statusWindow)
            || Interaction.hangs(rect, layer: layer, under: x, bands: bands)
        else { return nil }
        return info[kCGWindowNumber as String] as? CGWindowID
      })
  }
  private static func windowsOnScreen() -> [[String: Any]] {
    CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
  }
  func visibleWindows() -> Set<CGWindowID> {
    Set(Self.windowsOnScreen().compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
  }
  // The owner of an icon the user clicked directly is unknown. Compare every
  // panel below that point with the windows that were there before.
  func panels(under x: CGFloat, bands: [CGRect]) -> Set<CGWindowID> {
    Self.panels(in: Self.windowsOnScreen(), under: x, bands: bands)
  }
  static func panels(
    in list: [[String: Any]], under x: CGFloat, bands: [CGRect]
  ) -> Set<CGWindowID> {
    Set(
      list.compactMap { info -> CGWindowID? in
        guard info[kCGWindowOwnerPID as String] as? pid_t != getpid(),
          let layer = info[kCGWindowLayer as String] as? Int,
          let box = info[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: box),
          Interaction.hangs(rect, layer: layer, under: x, bands: bands)
        else { return nil }
        return info[kCGWindowNumber as String] as? CGWindowID
      })
  }
  func selected(_ item: Item) -> Bool? {
    guard let node = resolve(item) else { return nil }
    return (try? read(node.element, kAXSelectedAttribute)) as? Bool
  }

  // Observe the presence of a popup, without reading menu contents or keyboard input.
  func trackingMenu(near bands: [CGRect]) -> Bool {
    guard !bands.isEmpty else { return false }
    let windows =
      CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return windows.contains { w in
      guard let level = w[kCGWindowLayer as String] as? Int,
        level > CGWindowLevelForKey(.statusWindow),
        level <= CGWindowLevelForKey(.popUpMenuWindow),
        let info = w[kCGWindowBounds as String] as? NSDictionary,
        let box = CGRect(dictionaryRepresentation: info)
      else { return false }
      return box.height >= 20 && box.width >= 20 && bands.contains { band in
        abs(box.minY - band.maxY) < 24 && box.midX > band.minX && box.midX < band.maxX
      }
    }
  }
}

extension NSScreen {
  var quartzBand: CGRect {
    CGRect(x: frame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - frame.maxY,
      width: frame.width, height: menuBarHeight)
  }
  var notchRect: CGRect? {
    guard let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea,
      right.minX > left.maxX else { return nil }
    return CGRect(x: left.maxX, y: quartzBand.minY, width: right.minX - left.maxX,
      height: quartzBand.height)
  }
  var menuBarHeight: CGFloat {
    Interaction.menuBarHeight(
      screen: frame, visible: visibleFrame, safeTop: safeAreaInsets.top,
      thickness: NSStatusBar.system.thickness)
  }
}

// Whether capturing is allowed is answered by another process, which can take 15 ms.
// Within one batch an answer holds for half a second instead of for a single icon.
struct AccessCheck {
  private var confirmed: ContinuousClock.Instant?
  mutating func allowed(
    at now: ContinuousClock.Instant = .now, ask: () -> Bool = { CGPreflightScreenCaptureAccess() }
  ) -> Bool {
    if let confirmed, now - confirmed < .milliseconds(500) { return true }
    guard ask() else {
      confirmed = nil
      return false
    }
    confirmed = now
    return true
  }
}

// macOS 26 cannot capture most icons while they are folded. After three misses in a
// row an icon is tried only every 30 seconds, until a capture succeeds again.
struct CaptureMisses {
  private var missed = [String: (count: Int, next: ContinuousClock.Instant)]()
  func due(_ ids: Set<String>, at now: ContinuousClock.Instant = .now) -> Set<String> {
    ids.filter { id in missed[id].map { $0.count < 3 || now >= $0.next } ?? true }
  }
  mutating func record(
    _ tried: Set<String>, captured: Set<String>, at now: ContinuousClock.Instant = .now
  ) {
    for id in tried {
      missed[id] = captured.contains(id) ? nil : ((missed[id]?.count ?? 0) + 1, now + .seconds(30))
    }
  }
}

enum Snapshots {
  struct Candidate {
    let pid: pid_t
    let hosted: Bool
    let frame: CGRect
  }
  static func match(_ item: Item, in candidates: [Candidate]) -> Int? {
    var direct: Int?, hosted: Int?
    var multipleHosted = false
    for (index, window) in candidates.enumerated()
    where (item.pid == window.pid || window.hosted)
      && Interaction.matchesIcon(item.frame, window.frame)
    {
      if window.pid == item.pid {
        guard direct == nil else { return nil }
        direct = index
      } else if hosted == nil {
        hosted = index
      } else {
        multipleHosted = true
      }
    }
    return direct ?? (multipleHosted || !item.unique ? nil : hosted)
  }
  static func hasVisiblePixels(_ image: CGImage) -> Bool {
    // ScreenCaptureKit returns 8-bit BGRA for SDR. Padded bytes at the end of
    // each row are not pixels and can be nonzero even for a transparent frame.
    guard image.bitsPerPixel == 32, image.bitsPerComponent == 8 else { return false }
    let littleEndian = image.byteOrderInfo == .order32Little
    let alpha: Int
    switch image.alphaInfo {
    case .premultipliedFirst, .first: alpha = littleEndian ? 3 : 0
    case .premultipliedLast, .last: alpha = littleEndian ? 0 : 3
    case .noneSkipFirst, .noneSkipLast: return true
    default: return false
    }
    let row = image.bytesPerRow, width = image.width, height = image.height
    guard row > 0, width <= row / 4, let data = image.dataProvider?.data,
      height <= CFDataGetLength(data) / row, let bytes = CFDataGetBytePtr(data)
    else { return false }
    return withExtendedLifetime(data) {
      for y in 0..<height {
        let start = bytes + y * row + alpha
        for x in 0..<width where start[x * 4] > 32 { return true }
      }
      return false
    }
  }
  static func pixelHash(_ image: CGImage) -> Int? {
    let stride = image.bytesPerRow
    let used = (image.width * image.bitsPerPixel + 7) / 8
    guard used > 0, used <= stride, let data = image.dataProvider?.data,
      image.height <= CFDataGetLength(data) / stride, let base = CFDataGetBytePtr(data)
    else { return nil }
    var hash = Hasher()
    hash.combine(image.bitmapInfo.rawValue)
    hash.combine(image.width)
    hash.combine(image.height)
    hash.combine(image.bitsPerPixel)
    return withExtendedLifetime(data) {
      for row in 0..<image.height {
        hash.combine(bytes: UnsafeRawBufferPointer(start: base + row * stride, count: used))
      }
      return hash.finalize()
    }
  }
  static func cropRect(_ frame: CGRect, in band: CGRect, excluding notches: [CGRect]) -> CGRect? {
    guard let rect = Interaction.visibleIcon(frame, in: band),
      !notches.contains(where: { $0.intersects(rect) }) else { return nil }
    return rect
  }
  static func collect(
    _ items: [Item], scale: CGFloat, visibleBand: CGRect? = nil, discovery: Discovery? = nil,
    cachedIDs: Set<String> = []
  ) async -> [String: CGImage] {
    let screens = await MainActor.run {
      NSScreen.screens.map { (band: $0.quartzBand, notch: $0.notchRect, scale: $0.backingScaleFactor) }
    }
    let notches = screens.compactMap(\.notch)
    let factors = screens.map { ($0.band, $0.scale) }
    var images = await captureBatch(items, factors: factors, notches: notches, scale: scale, visibleBand: visibleBand, discovery: discovery)
    guard !Task.isCancelled else { return [:] }
    // The system may recompose menu windows during the first layout scan.
    // Only retry visible, uncached, identifiable misses, never a pinned strip's polling loop.
    guard let visibleBand, let discovery, images.count < items.count else { return images }
    let missing = items.filter {
      $0.unique && images[$0.id] == nil && !cachedIDs.contains($0.id)
        && Interaction.visibleIcon($0.frame, in: visibleBand) != nil
    }
    guard !missing.isEmpty else { return images }
    do { try await Task.sleep(for: .milliseconds(75)) } catch { return [:] }
    var confirmed = [Item]()
    for item in missing where !Task.isCancelled {
      if await discovery.stillMatches(item) { confirmed.append(item) }
    }
    let retry = await captureBatch(confirmed, factors: factors, notches: notches, scale: scale, visibleBand: visibleBand, discovery: discovery)
    guard !Task.isCancelled, CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else { return [:] }
    images.merge(retry) { previous, _ in previous }
    return images
  }

  private static func captureBatch(
    _ items: [Item], factors: [(CGRect, CGFloat)], notches: [CGRect], scale: CGFloat, visibleBand: CGRect?, discovery: Discovery?
  ) async -> [String: CGImage] {
    var access = AccessCheck()
    guard !Task.isCancelled, !items.isEmpty, access.allowed(),
      let content = try? await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: false)
    else { return [:] }
    guard !Task.isCancelled else { return [:] }
    let windows = content.windows.filter {
      $0.windowLayer >= CGWindowLevelForKey(.mainMenuWindow)
        && $0.windowLayer <= CGWindowLevelForKey(.statusWindow) + 1
    }
    let candidates = windows.map { window in
      let owner = window.owningApplication
      return Candidate(
        pid: owner?.processID ?? -1, hosted: owner?.bundleIdentifier == "com.apple.controlcenter",
        frame: window.frame)
    }
    let batch = CaptureBatch(windows, notches: notches)
    // At most two screenshots may be outstanding. Each task receives its own
    // filter/configuration, and the parent alone mutates the image cache.
    return await withTaskGroup(of: (String, CGImage?).self) { group in
      var output = [String: CGImage]()
      for (position, item) in items.enumerated() {
        if position >= 2, let (id, image) = await group.next() { output[id] = image }
        guard !Task.isCancelled, access.allowed() else {
          group.cancelAll()
          return [:]
        }
        let index = match(item, in: candidates)
        let scale = factors.first { $0.0.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) }?.1 ?? scale
        group.addTask {
          let image = await batch.capture(
            item, index: index, scale: scale,
            visibleBand: visibleBand, discovery: discovery)
          return (item.id, image)
        }
      }
      for await (id, image) in group { output[id] = image }
      return !Task.isCancelled && CGPreflightScreenCaptureAccess() ? output : [:]
    }
  }

  // SCWindow and SCContentFilter are non-Sendable. Keep the snapshot of
  // available windows isolated and overlap only the asynchronous captures.
  private actor CaptureBatch {
    let windows: [SCWindow]
    let notches: [CGRect]
    private var access = AccessCheck()
    init(_ windows: sending [SCWindow], notches: [CGRect]) {
      self.windows = windows
      self.notches = notches
    }

    func capture(
      _ item: Item, index: Int?, scale: CGFloat, visibleBand: CGRect?, discovery: Discovery?
    ) async -> CGImage? {
      guard !Task.isCancelled else { return nil }
      if let index {
        let window = windows[index]
        let captured: CGImage?
        if #available(macOS 14, *) {
          let filter = SCContentFilter(desktopIndependentWindow: window)
          let c = SCStreamConfiguration()
          c.showsCursor = false
          c.capturesAudio = false
          c.ignoreShadowsSingleWindow = true
          c.width = max(1, Int(window.frame.width * scale))
          c.height = max(1, Int(window.frame.height * scale))
          captured = try? await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: c)
        } else {
          // macOS 13 has no SCScreenshotManager.
          captured = CGWindowListCreateImage(
            .null, .optionIncludingWindow, window.windowID, [.boundsIgnoreFraming, .bestResolution])
        }
        if let image = captured, !Task.isCancelled, hasVisiblePixels(image) {
          // A hosted window can move to a different owner while a capture
          // is in flight. A position match alone does not identify its icon.
          if window.owningApplication?.processID != item.pid {
            guard let discovery, await discovery.stillMatches(item) else { return nil }
          }
          return image
        }
      }
      // Some menu extras are composited by Control Center and have no independent window.
      // Limit the fallback to a visible, identity-checked status item while expanded.
      guard !Task.isCancelled, let band = visibleBand, let discovery, item.unique,
        let rect = Snapshots.cropRect(item.frame, in: band, excluding: notches),
        await discovery.hitTest(item), !Task.isCancelled, access.allowed(),
        let image = await Self.areaImage(rect),
        !Task.isCancelled, await discovery.hitTest(item)
      else { return nil }
      return image
    }

    private static func areaImage(_ rect: CGRect) async -> CGImage? {
      if #available(macOS 15.2, *) { return try? await SCScreenshotManager.captureImage(in: rect) }
      // SCScreenshotManager.captureImage(in:) requires macOS 15.2.
      return CGWindowListCreateImage(rect, .optionOnScreenOnly, kCGNullWindowID, .bestResolution)
    }
  }
}
