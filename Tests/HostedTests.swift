import AppKit

// Otoha draws the settings from Resources/OtohaSettings.json and writes the
// preferences itself. The file has to agree with the code.
@MainActor struct HostedTests {
  static func run() async throws {
    let domain = UserDefaults.argumentDomain
    let saved = UserDefaults.standard.volatileDomain(forName: domain)
    FakeAX.on = true
    defer {
      FakeAX.on = false
      use(saved)
    }
    try manifest()
    launches()
    await changes()
    shortcuts()
    print("PASS · 音羽设置清单、改动生效和快捷键")
  }
  private static func use(_ values: [String: Any]) {
    UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
  }
  private static func manifest() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: "Resources/OtohaSettings.json"))
    let file = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    precondition(file["schema"] as? Int == 1)
    let rows = (file["pages"] as! [[String: Any]]).flatMap { $0["sections"] as! [[String: Any]] }
      .flatMap { $0["rows"] as! [[String: Any]] }
    let byKey = Dictionary(
      uniqueKeysWithValues: rows.compactMap { row in (row["key"] as? String).map { ($0, row) } })
    func values(_ key: String) -> [String] {
      (byKey[key]!["options"] as! [[String: Any]]).map { "\($0["value"]!)" }
    }
    precondition(values("trigger") == BarTrigger.allCases.map(\.rawValue))
    precondition(values("symbol") == StatusIcon.symbols + ["transparent"])
    // The defaults in the file must read the same as an empty preferences domain.
    let name = "barfold.hosted." + UUID().uuidString
    let empty = UserDefaults(suiteName: name)!
    let filled = UserDefaults(suiteName: name + ".filled")!
    defer {
      empty.removePersistentDomain(forName: name)
      filled.removePersistentDomain(forName: name + ".filled")
    }
    // Other tests register defaults, which every domain of this process would see.
    let shared = UserDefaults.registrationDomain
    let registered = UserDefaults.standard.volatileDomain(forName: shared)
    UserDefaults.standard.setVolatileDomain([:], forName: shared)
    defer { UserDefaults.standard.setVolatileDomain(registered, forName: shared) }
    for (key, row) in byKey { filled.set(row["default"]!, forKey: key) }
    precondition(Profile.Settings(filled) == Profile.Settings(empty), "清单默认值与代码不同")
    for key in ["showItemNames", "unreadBadges"] { precondition(byKey[key]!["default"] as? Bool == true) }
    precondition(byKey["foldOnSwitch"]!["default"] as? Bool == false)
    let state = Coordinator().hostedState
    precondition(JSONSerialization.isValidJSONObject(state))
    let permissions = state["permissions"] as! [String: String]
    let combos = state["shortcuts"] as! [String: String]
    for row in rows {
      let id = row["id"] as? String ?? ""
      switch row["type"] as! String {
      case "permission": precondition(permissions[id] != nil, id)
      case "shortcut": precondition(combos[id] != nil, id)
      default: break
      }
    }
  }
  private static func launches() {
    precondition(OtohaBridge.launch(["BarFold", "--otoha-host"]) == .menu)
    precondition(OtohaBridge.launch(["BarFold", "--otoha-host", "--otoha-background"]) == .background)
    precondition(OtohaBridge.launch(["BarFold", "--otoha-action", "layout"]) == .action("layout"))
    precondition(!OtohaBridge.hosted)
  }
  private static func changes() async {
    use(["normal": false, "keepStrip": false])
    let model = Coordinator()
    model.ax = true
    model.state = .closed
    // Otoha has stored the ordinary mode already.
    use(["normal": true, "keepStrip": false])
    model.hostedChange("normal")
    try? await Task.sleep(for: .milliseconds(50))
    precondition(model.ordinary && model.state == .closed)
    // The pin has no effect in the ordinary mode.
    use(["normal": true, "keepStrip": true, "skipPinHint": true])
    model.hostedChange("keepStrip")
    precondition(model.state == .closed && !model.persistent)
    use(["normal": false, "keepStrip": false, "unreadBadges": false])
    model.hostedChange("unreadBadges")
    precondition(model.badgeJob == nil)
    model.hostedChange("unknown")
  }
  private static func shortcuts() {
    let model = Coordinator()
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ text: String) -> NSEvent? {
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code)
    }
    model.hostedShortcut("global", press(11, [.shift], "b"))
    precondition(model.shortcuts.keys["global"] == nil && !model.shortcuts.conflict.isEmpty)
    model.hostedShortcut("profile:x", press(11, [.command], "b"))
    precondition(model.shortcuts.keys.isEmpty)
    // Keys are off while Otoha records, and none are registered in this test.
    model.recordingInOtoha = true
    model.syncShortcuts()
    model.recordingInOtoha = false
  }
}
