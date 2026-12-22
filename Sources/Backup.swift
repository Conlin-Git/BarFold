import AppKit
import UniformTypeIdentifiers

// Everything a user set up, in one file. The login item, the update source and
// the system-wide spacing belong to the Mac and stay out of it.
struct Backup: Codable {
  struct Extras: Codable, Equatable {
    var symbol = "macwindow"
    var showItemNames = true, foldOnSwitch = false, unreadBadges = true
  }
  static let format = "barfold-backup"
  var format = Self.format
  var schema = 1
  var version = ""
  var date = Date()
  var layout: Layout
  var automation: Automation
  var settings: Profile.Settings
  var extras = Extras()
  var shortcuts = [String: Shortcut]()
  // The custom entry icon as PNG.
  var icon: Data?

  static func decode(_ data: Data) throws -> Self {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let value = try decoder.decode(Self.self, from: data)
    guard value.format == format, value.schema == 1, value.layout.isSound, value.automation.isSound,
      value.icon.map({ $0.count < 2_000_000 && NSBitmapImageRep(data: $0) != nil }) != false
    else { throw CocoaError(.fileReadCorruptFile) }
    return value
  }
  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }
}

extension Coordinator {
  static let safetyCopy = URL.applicationSupportDirectory.appendingPathComponent(
    "BarFold/before-restore.json")
  func makeBackup() -> Backup {
    var backup = Backup(
      version: version, layout: layout.persisted, automation: automation, settings: .init(defaults))
    backup.extras = .init(
      symbol: defaults.string(forKey: "symbol") ?? "macwindow",
      showItemNames: defaults.object(forKey: "showItemNames") as? Bool ?? true,
      foldOnSwitch: defaults.bool(forKey: "foldOnSwitch"), unreadBadges: watchesBadges)
    backup.shortcuts = shortcuts.keys.filter { !$0.key.hasPrefix("session:") }
    backup.icon = backup.extras.symbol == "custom" ? try? Data(contentsOf: StatusIcon.file) : nil
    return backup
  }
  func saveBackup() {
    guard let window else { return }
    let dialog = NSSavePanel()
    let day = Date().formatted(.iso8601.year().month().day())
    dialog.nameFieldStringValue = "BarFold-\(day).json"
    dialog.allowedContentTypes = [.json]
    dialog.beginSheetModal(for: window) { [weak self] result in
      guard let self, result == .OK, let url = dialog.url else { return }
      do {
        try makeBackup().encoded().write(to: url, options: .atomic)
        message = L("已备份到“\(url.lastPathComponent)”。")
      } catch { message = L("无法保存备份：") + error.localizedDescription }
    }
  }
  func openBackup() {
    guard let window else { return }
    let dialog = NSOpenPanel()
    dialog.allowedContentTypes = [.json]
    dialog.directoryURL = nil
    dialog.beginSheetModal(for: window) { [weak self] result in
      guard let self, result == .OK, let url = dialog.url else { return }
      dialog.orderOut(nil)
      do {
        let backup = try Backup.decode(Data(contentsOf: url))
        confirmRestore(backup, in: window)
      } catch { message = L("这不是有效的 BarFold 备份文件。") }
    }
  }
  private func confirmRestore(_ backup: Backup, in window: NSWindow) {
    let dialog = NSAlert()
    let date = backup.date.formatted(date: .abbreviated, time: .shortened)
    dialog.messageText = L("恢复 \(date) 的备份？")
    dialog.informativeText = L("将替换当前的图标顺序、名称、文件夹、配置、自动化、快捷键和显示设置。当前设置会先另存为 before-restore.json。需要移动的图标会再次询问。")
    dialog.addButton(withTitle: L("恢复"))
    dialog.addButton(withTitle: L("取消"))
    dialog.beginSheetModal(for: window) { [weak self] response in
      if response == .alertFirstButtonReturn { self?.restore(backup) }
    }
  }
  func restore(_ backup: Backup) {
    guard supported, !moving, !busy, !menuOpen, !screenLocked else {
      message = L("BarFold 正忙，请稍后再试。")
      return
    }
    do {
      try FileManager.default.createDirectory(
        at: Self.safetyCopy.deletingLastPathComponent(), withIntermediateDirectories: true)
      try makeBackup().encoded().write(to: Self.safetyCopy, options: .atomic)
      if let icon = backup.icon { try icon.write(to: StatusIcon.file, options: .atomic) }
    } catch {
      // Nothing has been replaced yet.
      message = L("无法保存当前设置，已取消恢复：") + error.localizedDescription
      return
    }
    let locked = persistent
    backup.settings.write(to: defaults)
    defaults.set(backup.extras.showItemNames, forKey: "showItemNames")
    defaults.set(backup.extras.foldOnSwitch, forKey: "foldOnSwitch")
    defaults.set(backup.extras.unreadBadges, forKey: "unreadBadges")
    let usable = StatusIcon.symbols + ["transparent"] + (backup.icon == nil ? [] : ["custom"])
    defaults.set(usable.contains(backup.extras.symbol) ? backup.extras.symbol : "macwindow", forKey: "symbol")
    StatusIcon.reload()
    redrawEntry()
    if ordinary != backup.settings.normal { selectMode(normal: backup.settings.normal) }
    shortcuts.replaceAll(backup.shortcuts)
    // Conditions that are true right now are the starting point, not a change.
    defaults.removeObject(forKey: "automationSeen")
    updateAutomation { $0 = backup.automation }
    let before = layout
    layout.adopt(
      backup.layout, live: Set(items.isEmpty ? before.rules.map(\.id) : items.map(\.id)))
    layout.adoptNames(backup.layout)
    recordRows(L("恢复备份"), before: before, imported: true)
    save()
    syncShortcuts()
    refreshVisibleStrip()
    schedulePointerCheck()
    if persistent && !locked && state == .closed { reveal(hover: true) }
    if watchesBadges { startBadges() } else { stopBadges() }
    message = L("已恢复备份。")
    let zones = backup.layout.zones
    let moves = moveList(zones)
    guard ax, !moves.isEmpty else { return }
    showPrompt(
      L("按备份移动图标？"),
      L("需要移动 \(moves.count) 个图标，请暂时不要移动鼠标。\n") + Self.summary(moves, limit: 4),
      confirm: L("移动")
    ) { [weak self] in
      self?.requestMoves(MoveRequest(title: L("恢复备份"), zones: zones) { [weak self] left in
        guard let self else { return }
        presentHint(self)(
          left.left == 0 ? L("已恢复图标分组。") : Self.remaining(left))
      })
    }
  }
}
