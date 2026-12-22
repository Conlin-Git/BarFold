import AppKit

// Folded icons cannot always be captured, so a red dot drawn by the app itself
// may go unnoticed. The badge on its Dock icon tells the same without a permission.
enum Badges {
  private static let tool = URL(fileURLWithPath: "/usr/bin/lsappinfo")

  // The tool answers with another app when one is not running. Trust only the
  // identifier in the reply, never the order of the replies.
  static func parse(_ output: String) -> [String: String] {
    var result = [String: String]()
    var bundle: String?
    for line in output.split(separator: "\n") {
      if let value = quoted(line, after: "\"CFBundleIdentifier\"=") {
        bundle = value
      } else if line.hasPrefix("\"StatusLabel\"=") {
        if let bundle, let label = quoted(line, after: "\"StatusLabel\"={ \"label\"=") {
          let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty { result[bundle] = String(text.prefix(12)) }
        }
        bundle = nil
      }
    }
    return result
  }
  private static func quoted(_ line: Substring, after prefix: String) -> String? {
    guard line.hasPrefix(prefix) else { return nil }
    let rest = line.dropFirst(prefix.count)
    guard rest.first == "\"", let end = rest.lastIndex(of: "\""), end > rest.startIndex else {
      return nil
    }
    return String(rest[rest.index(after: rest.startIndex)..<end])
  }
  static func arguments(_ bundles: [String]) -> [String] {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
    return bundles.filter {
      $0.first?.isLetter == true && $0.unicodeScalars.allSatisfy(allowed.contains)
    }.flatMap { ["info", "-only", "bundleID,StatusLabel", $0] }
  }
  static func read(_ bundles: [String]) async -> [String: String] {
    let arguments = arguments(bundles)
    guard !arguments.isEmpty else { return [:] }
    return await withCheckedContinuation { done in
      DispatchQueue.global(qos: .utility).async {
        let process = Process(), pipe = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
          done.resume(returning: [:])
          return
        }
        let limit = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: limit)
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        limit.cancel()
        done.resume(returning: parse(String(decoding: data, as: UTF8.self)))
      }
    }
  }
  // The icon may belong to a helper such as com.example.app.helper, while the
  // badge belongs to the app that is in the Dock.
  static func owner(of bundle: String, among apps: Set<String>) -> String? {
    if apps.contains(bundle) { return bundle }
    return apps.filter { bundle.hasPrefix($0 + ".") }.max { $0.count < $1.count }
  }
  static func short(_ text: String) -> String {
    if let number = Int(text) { return number > 99 ? "99+" : text }
    return text.count > 3 ? "•" : text
  }
}

extension StatusIcon {
  // The dot keeps its color, so the symbol has to be drawn in the color the menu
  // bar would give it. The handler runs again whenever that appearance changes.
  static func dotted(_ image: NSImage) -> NSImage {
    let size = NSSize(width: max(18, image.size.width + 2), height: max(17, image.size.height))
    return NSImage(size: size, flipped: false) { bounds in
      let frame = NSRect(
        x: ((bounds.width - image.size.width) / 2).rounded(),
        y: ((bounds.height - image.size.height) / 2).rounded(),
        width: image.size.width, height: image.size.height)
      image.draw(in: frame)
      if image.isTemplate {
        NSColor.labelColor.set()
        frame.fill(using: .sourceAtop)
      }
      let dot = NSRect(x: bounds.maxX - 6.5, y: bounds.maxY - 6.5, width: 6, height: 6)
      NSGraphicsContext.current?.compositingOperation = .clear
      NSBezierPath(ovalIn: dot.insetBy(dx: -1.2, dy: -1.2)).fill()
      NSGraphicsContext.current?.compositingOperation = .sourceOver
      NSColor.systemRed.setFill()
      NSBezierPath(ovalIn: dot).fill()
      return true
    }
  }
}

extension Coordinator {
  var watchesBadges: Bool { defaults.object(forKey: "unreadBadges") as? Bool ?? true }
  // The folded icons whose app can have a badge, by the identifier of that app.
  var badgeOwners: [String: String] {
    let folded = Set(layout.rules.filter(\.inStrip).map(\.id)), known = Set(items.map(\.id))
    // Ordinary mode folds without a scan, so most of its icons are only in the second list.
    let unlisted = ordinary ? foldedItems.filter { !known.contains($0.id) } : []
    let targets = (items.filter { folded.contains($0.id) } + unlisted)
      .filter { !$0.bundle.hasPrefix("com.apple.") }
    guard !targets.isEmpty else { return [:] }
    let apps = dockApps()
    return Dictionary(
      targets.compactMap { item in
        Badges.owner(of: item.bundle, among: apps).map { (item.id, $0) }
      }, uniquingKeysWith: { first, _ in first })
  }
  private var canReadBadges: Bool {
    watchesBadges && !quiet && !screenLocked && state != .paused && supported
  }
  func startBadges() {
    guard badgeJob == nil, canReadBadges, !badgeOwners.isEmpty else { return }
    badgeJob = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let owners = badgeOwners
        guard canReadBadges, !owners.isEmpty else { break }
        let found = await readBadges(Array(Set(owners.values)).sorted())
        guard !Task.isCancelled else { return }
        applyBadges(owners.compactMapValues { found[$0] })
        let delay = ProcessInfo.processInfo.isLowPowerModeEnabled ? badgeDelay * 3 : badgeDelay
        try? await Task.sleep(for: delay)
      }
      guard !Task.isCancelled else { return }
      self?.badgeJob = nil
      self?.applyBadges([:])
    }
  }
  func stopBadges() {
    badgeJob?.cancel()
    badgeJob = nil
    applyBadges([:])
  }
  private func applyBadges(_ found: [String: String]) {
    guard strip.badges != found else { return }
    strip.badges = found
    updateSymbol()
  }
  // Icons that are in the menu bar already show their own state.
  var entryDot: Bool {
    !strip.badges.isEmpty && !quiet && (state == .closed || state == .floating)
  }
}
