import AppKit

// barfold:// links for Shortcuts, launchers and scripts. A web page can open a
// link too, so nothing here changes files, permissions or the login item.
enum Command: Equatable {
  case toggle, show, hide, all, search, layout, settings, pause, resume, hold, quiet
  case profile(String)
  case open(String, secondary: Bool)

  init?(_ url: URL) {
    guard url.scheme?.lowercased() == "barfold",
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let action = (parts.host ?? "").lowercased()
    let extra = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    func value(_ name: String) -> String? {
      parts.queryItems?.first { $0.name == name }?.value
    }
    // barfold://open/微信 and barfold://open?name=微信 mean the same.
    let name = (value("name") ?? value("id") ?? extra).trimmingCharacters(in: .whitespacesAndNewlines)
    switch action {
    case "toggle": self = .toggle
    case "show": self = .show
    case "hide": self = .hide
    case "all": self = .all
    case "search": self = .search
    case "layout": self = .layout
    case "settings": self = .settings
    case "pause": self = .pause
    case "resume": self = .resume
    case "hold": self = .hold
    case "quiet": self = .quiet
    case "profile" where !name.isEmpty && name.count <= 200: self = .profile(name)
    case "open" where !name.isEmpty && name.count <= 200:
      self = .open(name, secondary: value("menu") == "right")
    default: return nil
    }
  }
}

extension Coordinator {
  func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls.prefix(4) {
      guard let command = Command(url) else {
        trace.notice("ignored link")
        continue
      }
      run(command)
    }
  }
  func run(_ command: Command) {
    // A link can start the app. Icons are only known after the first scan.
    if state == .expanded && foldAfterScan {
      switch command {
      case .layout, .settings, .all, .pause: break
      default:
        queuedCommand = command
        return
      }
    }
    switch command {
    case .toggle: useShortcut("global")
    case .show:
      if state == .closed { useShortcut("global") }
    case .hide:
      dismissHold()
      collapse(force: true)
    case .all:
      if state != .paused { expand() }
    case .search:
      if !searchVisible { toggleSearch() }
    case .layout: editLayout()
    case .settings: show(0)
    case .pause:
      if state != .paused { pause() }
    case .resume:
      if state == .paused { pause() }
    case .hold: toggleHold()
    case .quiet: setQuiet(!quiet)
    case .profile(let name):
      guard let profile = automation.profiles.first(where: {
        $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame || $0.name == name
      }) else {
        presentHint(self)(L("没有名为“\(name)”的配置。"))
        return
      }
      applyProfile(profile.id)
    case .open(let name, let secondary): openItem(name, secondary: secondary)
    }
  }
  // The same matching as the search panel, but only when there is a clear winner.
  func openItem(_ name: String, secondary: Bool) {
    guard !ordinary else {
      presentHint(self)(L("通过链接打开图标仅适用于聚合模式。"))
      return
    }
    let known = items.filter { $0.unique && !$0.isSystemIndicator }
    let item = known.first { $0.id == name } ?? known.compactMap { item in
      SearchKey(name: layout.title(item) + " " + item.name, bundle: item.bundle).rank(name)
        .map { (item, $0) }
    }.min { $0.1 < $1.1 }?.0
    guard let item else {
      presentHint(self)(L("没有找到“\(name)”的菜单栏图标。"))
      return
    }
    closeSearch()
    activate(item, shortcut: true, secondary: secondary)
  }
}
