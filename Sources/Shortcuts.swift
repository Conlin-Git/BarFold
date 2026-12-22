import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable {
  let code: UInt32
  let modifiers: UInt32
  let label: String
  // Codable bypasses the event initializer. A damaged preference must not
  // register a plain character or a Shift-only combination system-wide.
  var canRegister: Bool {
    let base = UInt32(controlKey | cmdKey | optionKey)
    return modifiers & base != 0 && modifiers & ~(base | UInt32(shiftKey)) == 0
      && code <= UInt16.max && !label.isEmpty
  }
  private static let symbols: [(flag: NSEvent.ModifierFlags, mask: Int, prefix: String)] = [
    (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"),
    (.command, cmdKey, "⌘"),
  ]
  // AppKit reports function and navigation keys as private-use characters and
  // Tab or Return as control characters. Name these keys by their key code.
  static let keyNames: [Int: String] = [
    kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
    kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
    kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
    kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    kVK_Tab: "⇥", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌅", kVK_Space: L("空格"),
    kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
  ]
  static func printable(_ scalar: Unicode.Scalar) -> Bool {
    !(0...0x1F).contains(scalar.value) && scalar.value != 0x7F
      && !(0xF700...0xF8FF).contains(scalar.value)
  }
  private init(code: UInt32, modifiers: UInt32, label: String) {
    self.code = code
    self.modifiers = modifiers
    self.label = label
  }
  init?(_ event: NSEvent) {
    let flags = event.modifierFlags
    guard !flags.intersection([.control, .command, .option]).isEmpty else { return nil }
    let key: String
    if let special = Self.keyNames[Int(event.keyCode)] {
      key = special
    } else {
      // charactersIgnoringModifiers keeps the effect of Shift. Label ⇧⌘1 as 1, not !.
      guard let char = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
        char.count == 1
      else { return nil }
      key = Self.keyLabel(char, code: event.keyCode)
    }
    var bits: UInt32 = 0
    var name = ""
    for symbol in Self.symbols where flags.contains(symbol.flag) {
      bits |= UInt32(symbol.mask)
      name += symbol.prefix
    }
    code = UInt32(event.keyCode)
    modifiers = bits
    label = name + key
  }
  static func keyLabel(_ char: String, code: UInt16) -> String {
    guard char.unicodeScalars.allSatisfy(printable) else { return L("键码 \(code)") }
    let upper = char.uppercased()
    return upper.count == 1 ? upper : char
  }
  // Earlier versions saved the private-use or control character of a special key.
  var repaired: Shortcut {
    guard let key = Self.keyNames[Int(code)],
      label.unicodeScalars.contains(where: { !Self.printable($0) })
    else { return self }
    let prefix = Self.symbols.filter { modifiers & UInt32($0.mask) != 0 }.map(\.prefix).joined()
    return Shortcut(code: code, modifiers: modifiers, label: prefix + key)
  }
}

@MainActor final class ShortcutHub: ObservableObject {
  private var handle: EventHandlerRef?
  private var registered = [String: EventHotKeyRef]()
  private var ids = [UInt32: String]()
  private var sequence: UInt32 = 0
  private var callback: ((String) -> Void)?
  private var record: ((Shortcut) -> Void)?
  private var enabled = Set<String>()
  private let occupiedMessage = L("快捷键已被占用，请重新设置。")
  @Published private(set) var keys = [String: Shortcut]()
  @Published private(set) var recordingID: String?
  @Published var conflict = ""
  func start(_ callback: @escaping (String) -> Void) {
    self.callback = callback
    guard handle == nil else { return }
    var type = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let result = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let context, let event else { return OSStatus(eventNotHandledErr) }
        var hotID = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &hotID) == noErr,
          hotID.signature == 0x4246_4C44
        else { return OSStatus(eventNotHandledErr) }
        let target = Unmanaged<ShortcutHub>.fromOpaque(context).takeUnretainedValue()
        let id = hotID.id
        MainActor.assumeIsolated { if let key = target.ids[id] { target.receive(key) } }
        return noErr
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handle)
    guard result == noErr else {
      conflict = L("系统未能注册快捷键。")
      return
    }
    if let bytes = UserDefaults.standard.data(forKey: "shortcuts"),
      let entries = try? JSONDecoder().decode([String: Shortcut].self, from: bytes)
    {
      keys = entries.filter { !$0.key.hasPrefix("session:") && $0.value.canRegister }
        .mapValues(\.repaired)
    }
  }
  // Carbon delivers an existing binding before NSButton.keyDown. Route it
  // through the recorder so retyping it never opens an app or the strip.
  func receive(_ id: String) {
    guard let combo = keys[id] else { return }
    if let record { record(combo) } else { callback?(id) }
  }
  func beginRecording(_ id: String, accept: @escaping (Shortcut) -> Void) {
    if !conflict.isEmpty { conflict = "" }
    record = accept
    recordingID = id
  }
  func endRecording(_ id: String) {
    guard recordingID == id else { return }
    record = nil
    recordingID = nil
  }
  // Do not consume shortcuts for an inactive mode, a missing app or a paused manager.
  func enable(_ targets: Set<String>) {
    // A conflicting owner may have quit without changing our target IDs.
    guard enabled != targets || targets.contains(where: { keys[$0] != nil && registered[$0] == nil })
    else { return }
    enabled = targets
    for id in Set(registered.keys).subtracting(targets) {
      if let old = registered.removeValue(forKey: id) { UnregisterEventHotKey(old) }
      ids = ids.filter { $0.value != id }
    }
    for id in targets where registered[id] == nil {
      if let combo = keys[id] { bind(id, combo, save: false) }
    }
    if conflict == occupiedMessage,
      targets.allSatisfy({ keys[$0] == nil || registered[$0] != nil }) {
      conflict = ""
    }
  }
  func bind(_ id: String, _ combo: Shortcut?, save: Bool = true) {
    if save { conflict = "" }
    if let combo, !combo.canRegister {
      conflict = L("请使用带有 ⌃、⌥ 或 ⌘ 的组合键。")
      return
    }
    if let combo, registered[id] != nil, keys[id]?.code == combo.code,
      keys[id]?.modifiers == combo.modifiers
    {
      return
    }
    if let combo,
      keys.contains(where: {
        $0.key != id && $0.value.code == combo.code && $0.value.modifiers == combo.modifiers
      })
    {
      conflict = L("这个组合已分配给其他图标或全局快捷键。")
      return
    }
    var next: EventHotKeyRef?
    if let combo, enabled.contains(id) || save {
      sequence += 1
      let hot = EventHotKeyID(signature: 0x4246_4C44, id: sequence)
      guard
        RegisterEventHotKey(combo.code, combo.modifiers, hot, GetApplicationEventTarget(), 0, &next)
          == noErr
      else {
        conflict = occupiedMessage
        return
      }
    }
    if !enabled.contains(id), let probe = next {
      UnregisterEventHotKey(probe)
      next = nil
    }
    if let old = registered.removeValue(forKey: id) { UnregisterEventHotKey(old) }
    ids = ids.filter { $0.value != id }
    if let next {
      registered[id] = next
      ids[sequence] = id
    }
    keys[id] = combo
    if save { persist() }
  }
  private func persist() {
    UserDefaults.standard.set(
      try? JSONEncoder().encode(keys.filter { !$0.key.hasPrefix("session:") }),
      forKey: "shortcuts")
  }
  // From a backup. The first of two equal combinations wins, as when recording.
  func replaceAll(_ entries: [String: Shortcut]) {
    if let recordingID { endRecording(recordingID) }
    let targets = enabled
    enable([])
    conflict = ""
    var used = Set<[UInt32]>()
    keys = [:]
    for (id, combo) in entries.sorted(by: { $0.key < $1.key })
    where !id.hasPrefix("session:") && combo.canRegister
      && used.insert([combo.code, combo.modifiers]).inserted {
      keys[id] = combo.repaired
    }
    persist()
    enable(targets)
  }
  func stop() {
    callback = nil
    if let recordingID { endRecording(recordingID) }
    unregister()
  }
  private func unregister() {
    enabled.removeAll()
    for (_, h) in registered { UnregisterEventHotKey(h) }
    registered.removeAll()
    ids.removeAll()
    if let handle { RemoveEventHandler(handle) }
    handle = nil
  }
  isolated deinit { unregister() }
}

struct HotKeyControl: View {
  @ObservedObject var hub: ShortcutHub
  let id: String
  var body: some View {
    HStack(spacing: 4) {
      Recorder(hub: hub, id: id, label: hub.keys[id]?.label ?? L("录制快捷键")).frame(
        width: 108, height: 24)
      if hub.keys[id] != nil {
        Button {
          hub.bind(id, nil)
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(.plain).help("清除快捷键")
      }
    }.frame(width: 138)
  }
}
private struct Recorder: NSViewRepresentable {
  let hub: ShortcutHub
  let id: String
  let label: String
  func makeNSView(context: Context) -> RecordButton { RecordButton() }
  func updateNSView(_ view: RecordButton, context: Context) {
    if view.key != id || view.hub !== hub { view.cancelRecording() }
    view.key = id
    view.hub = hub
    view.normal = label
    if !view.recording { view.title = label }
  }
}
private final class RecordButton: NSButton {
  weak var hub: ShortcutHub?
  var key = "", normal = "", recording = false
  init() {
    super.init(frame: .zero)
    target = self
    action = #selector(begin)
    bezelStyle = .rounded
    controlSize = .small
  }
  required init?(coder: NSCoder) { fatalError() }
  override var acceptsFirstResponder: Bool { true }
  @objc private func begin() {
    guard !recording, let hub, let window, window.makeFirstResponder(self) else { return }
    recording = true
    title = L("按下组合键…")
    NotificationCenter.default.addObserver(
      self, selector: #selector(resignedKey(_:)), name: NSWindow.didResignKeyNotification,
      object: window)
    hub.beginRecording(key) { [weak self] combo in self?.commit(combo) }
  }
  @objc private func resignedKey(_ notification: Notification) { cancelRecording() }
  func cancelRecording() {
    guard recording else { return }
    NotificationCenter.default.removeObserver(
      self, name: NSWindow.didResignKeyNotification, object: window)
    recording = false
    title = normal
    hub?.endRecording(key)
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    cancelRecording()
    super.viewWillMove(toWindow: newWindow)
  }
  override func resignFirstResponder() -> Bool {
    cancelRecording()
    return super.resignFirstResponder()
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if recording && window?.firstResponder === self {
      keyDown(with: event)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  override func keyDown(with event: NSEvent) {
    guard recording else {
      super.keyDown(with: event)
      return
    }
    switch event.keyCode {
    case 51, 117: commit(nil)
    case 53:
      cancelRecording()
      window?.makeFirstResponder(nil)
    default:
      guard let combo = Shortcut(event) else {
        title = L("请加修饰键")
        return
      }
      commit(combo)
    }
  }
  private func commit(_ combo: Shortcut?) {
    guard recording else { return }
    hub?.bind(key, combo)
    normal = hub?.keys[key]?.label ?? L("录制快捷键")
    cancelRecording()
    window?.makeFirstResponder(nil)
  }
}

extension Coordinator {
  func syncShortcuts() {
    var targets = Set<String>()
    if supported && !recordingInOtoha && state != .paused && !entryObstructed && !aggregationPending {
      targets.formUnion(["global", "quiet"])
      targets.formUnion(automation.profiles.map(\.shortcutID))
      if !ordinary {
        targets.insert("search")
        targets.formUnion(items.filter { $0.unique && !$0.isSystemIndicator }.map(\.id))
      }
    }
    shortcuts.enable(targets)
  }
  func useShortcut(_ id: String) {
    if id == "search" {
      toggleSearch()
      return
    }
    if id == "quiet" {
      setQuiet(!quiet)
      return
    }
    guard supported, state != .paused, !moving, !menuOpen, !entryObstructed,
      !aggregationPending else {
      return
    }
    if let profile = automation.profiles.first(where: { $0.shortcutID == id }) {
      applyProfile(profile.id)
      return
    }
    if id == "global", queueRevealDuringScan(shortcut: true) { return }
    guard !busy else { return }
    if id == "global" {
      if state == .closed {
        reveal()
        if state == .floating { strip.numbered = true }
        if state == .normal { visibleUntil = Date().addingTimeInterval(4) }
      } else {
        dismissHold()
        collapse(force: true)
      }
      return
    }
    guard !ordinary, let item = items.first(where: { $0.id == id }), item.unique,
      !item.isSystemIndicator
    else { return }
    activate(item, shortcut: true)
  }
}
