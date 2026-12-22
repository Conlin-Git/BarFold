import AppKit

// BarFold as opened by Otoha. The settings are part of Otoha's window, which
// writes the preferences itself. Everything here makes such a change take effect.
extension Coordinator {
  func startHosted() {
    OtohaBridge.shared.start(
      .init(
        settings: { [weak self] in self?.hostedSettings() },
        action: { [weak self] in self?.hostedAction($0) },
        changed: { [weak self] in self?.hostedChange($0) },
        shortcut: { [weak self] in self?.hostedShortcut($0, $1) },
        recording: { [weak self] in
          self?.recordingInOtoha = $0
          self?.syncShortcuts()
        },
        state: { [weak self] in
          // Access is granted while no window of ours is open to notice it.
          self?.updatePermissions(checkLogin: false)
          return self?.hostedState ?? [:]
        }))
  }
  func presentHosted() {
    switch OtohaBridge.launch() {
    case .settings: hostedSettings()
    case .action(let id): hostedAction(id)
    case .menu: openMenu(fromOtoha: true)
    case .background: break
    }
  }
  func hostedSettings() {
    updatePermissions()
    show(ax ? 0 : 2)
  }
  func hostedAction(_ id: String) {
    switch id {
    case "layout": editLayout()
    case "refresh": refreshIcons()
    case "spacing": show(0)
    case "automation": show(5)
    case "learning": show(4)
    case "customIcon":
      NSApp.activate(ignoringOtherApps: true)
      selectSymbol("custom")
    case "permission:accessibility": request(false)
    case "permission:screen": request(true)
    default: break
    }
  }
  // Views that show these keys follow by themselves.
  func hostedChange(_ key: String) {
    switch key {
    case "normal":
      Task {
        // A mode switch refolds the bar and must not cut into a running move.
        while moving { try? await Task.sleep(for: .milliseconds(200)) }
        updatePermissions(checkLogin: false)
        modeChanged()
      }
    case "keepStrip": if !ordinary && ax { pinnedChanged() }
    case "unreadBadges": if watchesBadges { startBadges() } else { stopBadges() }
    case "symbol", "normalLeftMenu": updateSymbol()
    case "trigger", "scrollReveal", "autoRehide", "delay": schedulePointerCheck()
    default: break
    }
  }
  func hostedShortcut(_ id: String, _ event: NSEvent?) {
    guard ["global", "search", "quiet"].contains(id) else { return }
    guard let event else {
      shortcuts.bind(id, nil)
      return
    }
    if let combo = Shortcut(event) {
      shortcuts.bind(id, combo)
    } else {
      shortcuts.conflict = L("请使用带有 ⌃、⌥ 或 ⌘ 的组合键。")
    }
  }
  var hostedState: [String: Any] {
    var icons = (StatusIcon.symbols + ["transparent"]).map { ["value": $0, "title": $0] }
    if FileManager.default.fileExists(atPath: StatusIcon.file.path) {
      icons.append(["value": "custom", "title": L("自定义图标")])
    }
    return [
      "permissions": [
        "accessibility": AXIsProcessTrusted() ? "granted" : "denied",
        "screen": CGPreflightScreenCaptureAccess() ? "granted" : "denied",
      ],
      "shortcuts": ["global", "search", "quiet"].reduce(into: [String: String]()) {
        $0[$1] = shortcuts.keys[$1]?.label ?? ""
      },
      "options": ["symbol": icons],
      "notices": ["shortcuts": shortcuts.conflict],
    ]
  }
}
