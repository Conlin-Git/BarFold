import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable {
  let code: UInt32
  let modifiers: UInt32
  let label: String
  init?(_ event: NSEvent) {
    let flags = event.modifierFlags
    guard !flags.intersection([.control, .command, .option]).isEmpty,
      let char = event.charactersIgnoringModifiers?.uppercased(), char.count == 1
    else { return nil }
    var bits: UInt32 = 0
    var name = ""
    for (flag, mask, prefix) in [
      (NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
      (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
    ] where flags.contains(flag) {
      bits |= UInt32(mask)
      name += prefix
    }
    code = UInt32(event.keyCode)
    modifiers = bits
    label = name + (char == " " ? "空格" : char)
  }
}

@MainActor final class ShortcutHub: ObservableObject {
  private var handle: EventHandlerRef?
  private var registered = [String: EventHotKeyRef]()
  private var ids = [UInt32: String]()
  private var sequence: UInt32 = 0
  private var callback: ((String) -> Void)?
  @Published private(set) var keys = [String: Shortcut]()
  @Published var conflict = ""
  func start(_ callback: @escaping (String) -> Void) {
    self.callback = callback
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
        MainActor.assumeIsolated { if let key = target.ids[id] { target.callback?(key) } }
        return noErr
      }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handle)
    guard result == noErr else {
      conflict = "系统未能注册快捷键。"
      return
    }
    if let bytes = UserDefaults.standard.data(forKey: "shortcuts"),
      let entries = try? JSONDecoder().decode([String: Shortcut].self, from: bytes)
    {
      for (id, combo) in entries where !id.hasPrefix("session:") { bind(id, combo, save: false) }
    }
  }
  func bind(_ id: String, _ combo: Shortcut?, save: Bool = true) {
    conflict = ""
    if let combo, keys[id]?.code == combo.code, keys[id]?.modifiers == combo.modifiers { return }
    var next: EventHotKeyRef?
    if let combo {
      sequence += 1
      let hot = EventHotKeyID(signature: 0x4246_4C44, id: sequence)
      guard
        RegisterEventHotKey(combo.code, combo.modifiers, hot, GetApplicationEventTarget(), 0, &next)
          == noErr
      else {
        conflict = "快捷键已被占用，请重新设置。"
        return
      }
    }
    if let old = registered.removeValue(forKey: id) { UnregisterEventHotKey(old) }
    ids = ids.filter { $0.value != id }
    if let next {
      registered[id] = next
      ids[sequence] = id
    }
    keys[id] = combo
    if save {
      UserDefaults.standard.set(
        try? JSONEncoder().encode(keys.filter { !$0.key.hasPrefix("session:") }),
        forKey: "shortcuts")
    }
  }
  func stop() {
    for (_, h) in registered { UnregisterEventHotKey(h) }
    registered.removeAll()
    ids.removeAll()
    if let handle { RemoveEventHandler(handle) }
    handle = nil
  }
}

struct HotKeyControl: View {
  @ObservedObject var hub: ShortcutHub
  let id: String
  var body: some View {
    HStack(spacing: 4) {
      Recorder(hub: hub, id: id, label: hub.keys[id]?.label ?? "录制快捷键").frame(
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
    window?.makeFirstResponder(self)
    recording = true
    title = "按下组合键…"
  }
  override func resignFirstResponder() -> Bool {
    recording = false
    title = normal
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
    if event.keyCode == 51 {
      hub?.bind(key, nil)
    } else if event.keyCode != 53 {
      guard let combo = Shortcut(event) else {
        title = "请加修饰键"
        return
      }
      hub?.bind(key, combo)
    }
    recording = false
    title = hub?.keys[key]?.label ?? "录制快捷键"
    window?.makeFirstResponder(nil)
  }
}

extension Coordinator {
  func useShortcut(_ id: String) {
    guard supported, state != .paused, !moving, !busy, !menuOpen else { return }
    if id == "global" {
      if state == .closed { reveal() } else { collapse() }
      return
    }
    guard !ordinary, let item = items.first(where: { $0.id == id }), item.unique else { return }
    activate(item, shortcut: true)
  }
}
