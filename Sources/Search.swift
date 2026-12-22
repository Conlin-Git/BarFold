import AppKit
import SwiftUI

// Splits a name into the parts a user may type. A Chinese name becomes pinyin
// syllables, so "wx", "weixin" and "weix" all find 微信.
struct SearchKey {
  let name: String
  let tokens: [String]
  let bundle: String

  init(name: String, bundle: String) {
    self.name = Self.fold(name)
    self.bundle = Self.fold(bundle)
    var tokens = [String]()
    var run = ""
    var han = false
    func flush() {
      guard !run.isEmpty else { return }
      let text = han ? Self.pinyin(run) : run
      tokens += Self.fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
      run = ""
    }
    for character in name {
      let isHan = character.unicodeScalars.allSatisfy(\.properties.isIdeographic)
      if isHan != han {
        flush()
        han = isHan
      }
      run.append(character)
    }
    flush()
    self.tokens = tokens
  }
  // The system reads each of these with its other pronunciation. ü is typed as v.
  private static let readings = [("音乐", "音月"), ("银行", "银航"), ("长", "常")]
  private static func pinyin(_ text: String) -> String {
    let spelled = readings.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    let latin = spelled.applyingTransform(.mandarinToLatin, reverse: false) ?? text
    return String(latin.map { "üǖǘǚǜ".contains($0) ? "v" : $0 })
  }
  static func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
  }
  // Lower is better. Every word of the query has to match somewhere.
  func rank(_ query: String) -> Int? {
    let words = Self.fold(query).split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return 0 }
    var worst = 0
    for word in words {
      guard let rank = rank(word: word) else { return nil }
      worst = max(worst, rank)
    }
    return worst
  }
  private func rank(word: Substring) -> Int? {
    if name.hasPrefix(word) { return 0 }
    if !tokens.isEmpty && consumes(word, from: 0) { return 1 }
    if tokens.indices.dropFirst().contains(where: { consumes(word, from: $0) }) { return 2 }
    if name.contains(word) { return 3 }
    // One letter would match almost every bundle identifier.
    return word.count > 1 && bundle.contains(word) ? 4 : nil
  }
  // Consecutive tokens each give up a prefix of at least one letter. Track every
  // position that can be reached, so repeated letters cannot multiply the work.
  private func consumes(_ word: Substring, from index: Int) -> Bool {
    let letters = Array(word)
    var reached: Set<Int> = [0]
    for token in tokens[index...] {
      var next = Set<Int>()
      for start in reached {
        var end = start
        for letter in token {
          guard end < letters.count, letters[end] == letter else { break }
          end += 1
          next.insert(end)
        }
      }
      if next.contains(letters.count) { return true }
      if next.isEmpty { return false }
      reached = next
    }
    return false
  }
}

@MainActor final class SearchContent: ObservableObject {
  struct Row: Identifiable {
    let item: Item
    let zone: Zone
    var title = ""
    let key: SearchKey
    var id: String { item.id }
  }
  static let maxRows = 8, rowHeight: CGFloat = 34, fieldHeight: CGFloat = 46
  static let footerHeight: CGFloat = 28, width: CGFloat = 460
  private(set) var rows = [Row]()
  private var recent = [String]()
  @Published private(set) var results = [Row]()
  @Published private(set) var selected = 0
  @Published var note = ""
  // The field edits this icon's name instead of the query.
  @Published private(set) var renaming: Row?
  @Published var query = "" {
    didSet {
      guard query != oldValue else { return }
      if !note.isEmpty { note = "" }
      update(keeping: nil)
    }
  }
  weak var field: NSTextField?
  var changed: (() -> Void)?

  var height: CGFloat {
    let count = min(Self.maxRows, max(1, results.count))
    return Self.fieldHeight + CGFloat(count) * Self.rowHeight + Self.footerHeight
  }
  func load(_ rows: [Row], recent: [String]) {
    let current = results.indices.contains(selected) ? results[selected].id : nil
    self.rows = rows
    self.recent = recent
    update(keeping: current)
  }
  func beginRename() {
    guard renaming == nil, let row = current else { return }
    note = ""
    renaming = row
    field?.stringValue = row.title
    field?.selectText(nil)
  }
  func endRename() {
    renaming = nil
    field?.stringValue = query
    field?.currentEditor()?.moveToEndOfLine(nil)
  }
  func reset() {
    renaming = nil
    note = ""
    query = ""
    field?.stringValue = ""
    update(keeping: nil)
  }
  private func update(keeping id: String?) {
    let order = Dictionary(
      recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    results = rows.enumerated().compactMap { offset, row in
      row.key.rank(query).map { (row, $0, order[row.id] ?? recent.count, offset) }
    }.sorted { ($0.1, $0.2, $0.3) < ($1.1, $1.2, $1.3) }.map(\.0)
    selected = id.flatMap { id in results.firstIndex { $0.id == id } } ?? 0
    changed?()
  }
  func move(_ step: Int) {
    guard !results.isEmpty else { return }
    selected = (selected + step + results.count) % results.count
  }
  func select(_ id: String) {
    if let index = results.firstIndex(where: { $0.id == id }), index != selected { selected = index }
  }
  var current: Row? { results.indices.contains(selected) ? results[selected] : nil }
}

final class SearchPanel: NSPanel {
  weak var owner: Coordinator?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  // A click anywhere else, Mission Control or another window ends the search.
  override func resignKey() {
    super.resignKey()
    if isVisible { owner?.closeSearch() }
  }
  override func cancelOperation(_ sender: Any?) { owner?.cancelSearch() }
  // There is no Edit menu to provide the usual text commands.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let owner, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
    else { return super.performKeyEquivalent(with: event) }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "1": owner.moveSearched(to: .pinned)
    case "2": owner.moveSearched(to: .folded)
    case "3": owner.moveSearched(to: .hidden)
    case "e": owner.search.beginRename()
    case "a": firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: self)
    case "c": firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: self)
    case "x": firstResponder?.tryToPerform(#selector(NSText.cut(_:)), with: self)
    case "v": firstResponder?.tryToPerform(#selector(NSText.paste(_:)), with: self)
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }
}

// AppKit sends these commands only after the input method is done with the key,
// so Return and the arrows still work while a candidate window is open.
private struct SearchField: NSViewRepresentable {
  weak var model: Coordinator?
  let content: SearchContent
  final class Delegate: NSObject, NSTextFieldDelegate {
    weak var model: Coordinator?
    weak var content: SearchContent?
    func controlTextDidChange(_ note: Notification) {
      guard let field = note.object as? NSTextField, content?.renaming == nil else { return }
      content?.query = field.stringValue
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      let arrows = [
        #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)),
        #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)),
      ]
      if content?.renaming != nil && arrows.contains(command) { return true }
      switch command {
      case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
        content?.move(1)
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
        content?.move(-1)
      case #selector(NSResponder.insertNewline(_:)): model?.submitSearch()
      case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
        model?.submitSearch(secondary: true)
      case #selector(NSResponder.cancelOperation(_:)): model?.cancelSearch()
      default: return false
      }
      return true
    }
  }
  func makeCoordinator() -> Delegate { Delegate() }
  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 19)
    field.placeholderString = L("搜索菜单栏图标")
    field.cell?.isScrollable = true
    field.setAccessibilityLabel(L("搜索菜单栏图标"))
    field.delegate = context.coordinator
    context.coordinator.model = model
    context.coordinator.content = content
    content.field = field
    return field
  }
  func updateNSView(_ field: NSTextField, context: Context) {}
}

struct SearchView: View {
  // The coordinator already owns the panel and its hosting view.
  weak var model: Coordinator?
  @ObservedObject var content: SearchContent
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(.secondary)
        SearchField(model: model, content: content).frame(height: 24)
      }.padding(.horizontal, 16).frame(height: SearchContent.fieldHeight)
      Divider()
      if content.results.isEmpty {
        Text(content.rows.isEmpty ? "暂未识别到图标" : "没有匹配的图标").foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { reader in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(content.results) { result($0) }
            }
          }.onValueChange(of: content.selected) { _ in
            if let id = content.current?.id { reader.scrollTo(id) }
          }
        }
      }
      Divider()
      HStack {
        Text(footer).lineLimit(1)
        Spacer()
        if content.renaming == nil { Text("\(content.results.count) 个图标").monospacedDigit() }
      }.font(.system(size: 11)).foregroundStyle(content.note.isEmpty ? Color.secondary : .orange)
        .padding(.horizontal, 16).frame(height: SearchContent.footerHeight - 2)
    }
    .background(.regularMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 14))
    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.14)))
  }
  private var footer: String {
    if let row = content.renaming { return L("为“\(row.item.name)”输入新名称，↩ 保存，esc 取消，留空恢复原名") }
    return content.note.isEmpty ? L("↩ 打开　⌥↩ 右键菜单　⌘1–3 移到常驻、收纳、始终隐藏　⌘E 重命名") : content.note
  }
  private func result(_ row: SearchContent.Row) -> some View {
    let selected = content.current?.id == row.id
    return Button {
      content.select(row.id)
      model?.submitSearch()
    } label: {
      HStack(spacing: 10) {
        ItemIcon(item: row.item, image: model?.images[row.id]).frame(width: 48, height: 24).clipped()
        Text(row.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
        Spacer(minLength: 8)
        Text(row.zone.title).font(.system(size: 11)).foregroundStyle(.secondary)
      }.padding(.horizontal, 10).frame(height: SearchContent.rowHeight - 4)
        .background(
          selected ? Color.accentColor.opacity(0.24) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 6).frame(height: SearchContent.rowHeight).contentShape(Rectangle())
    }.buttonStyle(.plain).id(row.id)
      .accessibilityLabel(row.title + "，" + row.zone.title)
      .accessibilityAddTraits(selected ? [.isSelected] : [])
      .onHover { if $0 { content.select(row.id) } }
  }
}

extension Coordinator {
  var searchVisible: Bool { searchPanel?.isVisible == true }
  private var searchRows: [SearchContent.Row] {
    let live = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    // Icons in the strip come first, then the ones that are harder to reach.
    let order: [Zone] = [.folded, .hidden, .pinned]
    return order.flatMap { zone in
      layout.rules.compactMap { rule in
        guard rule.zone == zone, let item = live[rule.id], item.unique, !item.isSystemIndicator
        else { return nil }
        let name = rule.alias.map { $0 + " " + item.name } ?? item.name
        return .init(
          item: item, zone: zone, title: rule.alias ?? item.name,
          key: SearchKey(name: name, bundle: item.bundle))
      }
    }
  }
  func refreshSearch() {
    guard searchVisible else { return }
    search.load(searchRows, recent: defaults.stringArray(forKey: "recentSearches") ?? [])
  }
  func toggleSearch() {
    if searchVisible { closeSearch(); return }
    guard supported, !ordinary, !aggregationPending, state != .paused, !moving, !menuOpen,
      !entryObstructed, !screenLocked else { return }
    if state == .floating && !persistent { collapse(force: true) }
    presentSearch()
    if state == .closed || state == .floating { findLateIcons() }
  }
  func prepareSearch() {
    search.load(searchRows, recent: defaults.stringArray(forKey: "recentSearches") ?? [])
    guard searchPanel == nil else { return }
    let p = SearchPanel(
      contentRect: CGRect(x: 0, y: 0, width: SearchContent.width, height: search.height),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    searchPanel = p
    p.owner = self
    p.setAccessibilityLabel(L("搜索菜单栏图标"))
    p.level = .statusBar
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.animationBehavior = .none
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    let host = NSHostingView(rootView: SearchView(model: self, content: search))
    host.autoresizingMask = [.width, .height]
    if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
    host.sizingOptions = []
    p.contentView = host
    host.layoutSubtreeIfNeeded()
    // The list grows and shrinks below a field that stays where it is.
    search.changed = { [weak self] in
      guard let self, let panel = searchPanel, panel.frame.height != search.height else { return }
      var frame = panel.frame
      frame.origin.y = frame.maxY - search.height
      frame.size.height = search.height
      panel.setFrame(frame, display: true)
      panel.invalidateShadow()
    }
  }
  private func presentSearch() {
    prepareSearch()
    search.reset()
    let mouse = NSEvent.mouseLocation
    guard let panel = searchPanel,
      let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    else { return }
    let area = screen.visibleFrame
    panel.setFrame(
      CGRect(
        x: (area.midX - SearchContent.width / 2).rounded(),
        y: (area.maxY - area.height * 0.2 - search.height).rounded(),
        width: SearchContent.width, height: search.height), display: true)
    panel.orderFrontRegardless()
    panel.makeKey()
    panel.makeFirstResponder(search.field)
  }
  func closeSearch() {
    guard searchVisible else { return }
    searchPanel?.orderOut(nil)
  }
  func cancelSearch() {
    if search.renaming != nil { search.endRename() } else { closeSearch() }
  }
  func moveSearched(to zone: Zone) {
    guard search.renaming == nil, let row = search.current, row.zone != zone else { return }
    guard row.item.movable, !busy, !moving else {
      search.note = busy || moving ? L("正在识别图标，请稍候再试。") : L("系统图标和无法唯一识别的图标不能自动移动。")
      return
    }
    closeSearch()
    moveIcons([row.id], to: zone)
  }
  func submitSearch(secondary: Bool = false) {
    if let row = search.renaming {
      let name = search.field?.stringValue ?? ""
      search.endRename()
      rename(row.id, to: name)
      return
    }
    guard let row = search.current else { return }
    // A click during a scan would be dropped without any sign of it.
    guard !busy, !moving, items.contains(row.item) else {
      search.note = L("正在识别图标，请稍候再试。")
      return
    }
    closeSearch()
    let recent = defaults.stringArray(forKey: "recentSearches") ?? []
    defaults.set([row.id] + recent.filter { $0 != row.id }.prefix(7), forKey: "recentSearches")
    activate(row.item, shortcut: true, secondary: secondary)
  }
}
