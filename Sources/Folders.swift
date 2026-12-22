import AppKit
import SwiftUI

extension Layout {
  func folder(of id: String) -> IconFolder? { folders?.first { $0.members.contains(id) } }
  private mutating func clean() {
    folders?.removeAll { $0.members.isEmpty }
    if folders?.isEmpty == true { folders = nil }
  }
  mutating func takeOut(_ ids: Set<String>) {
    guard folders != nil else { return }
    for index in folders!.indices { folders![index].members.removeAll(where: ids.contains) }
    clean()
  }
  // Nil makes a new folder. An icon is in one folder at most.
  mutating func put(_ ids: Set<String>, into folder: UUID?, named name: String = "") {
    let members = rules.map(\.id).filter(ids.contains)
    guard !members.isEmpty, folder == nil || folders?.contains(where: { $0.id == folder }) == true
    else { return }
    if folders != nil {
      for index in folders!.indices where folders![index].id != folder {
        folders![index].members.removeAll(where: ids.contains)
      }
    }
    if let index = folders?.firstIndex(where: { $0.id == folder }) {
      let known = Set(folders![index].members)
      folders![index].members += members.filter { !known.contains($0) }
    } else {
      folders = (folders ?? []) + [IconFolder(name: IconFolder.clean(name), members: members)]
    }
    clean()
  }
  mutating func renameFolder(_ id: UUID, to name: String) {
    guard let index = folders?.firstIndex(where: { $0.id == id }) else { return }
    folders![index].name = IconFolder.clean(name)
  }
  mutating func dissolve(_ id: UUID) {
    folders?.removeAll { $0.id == id }
    clean()
  }
}

enum StripCell: Identifiable, Equatable {
  case item(Item, folder: UUID?)
  case folder(IconFolder, [Item], open: Bool)
  var id: String {
    switch self {
    case .item(let item, _): return item.id
    case .folder(let folder, _, _): return "folder:" + folder.id.uuidString
    }
  }
  func width(gap: CGFloat) -> CGFloat {
    switch self {
    case .item(let item, _): return Geometry.cellWidth(item.frame.width, gap: gap)
    case .folder: return Geometry.cellWidth(26, gap: gap)
    }
  }
  // A folder sits where its first icon is. With one running icon it would only
  // add a click, so that icon stands for itself.
  static func make(_ items: [Item], folders: [IconFolder], open: UUID?) -> [Self] {
    var owner = [String: IconFolder]()
    for folder in folders { for id in folder.members where owner[id] == nil { owner[id] = folder } }
    var members = [UUID: [Item]]()
    for item in items { if let folder = owner[item.id] { members[folder.id, default: []].append(item) } }
    var placed = Set<UUID>()
    var result = [Self]()
    for item in items {
      guard let folder = owner[item.id], let inside = members[folder.id], inside.count > 1 else {
        result.append(.item(item, folder: nil))
        continue
      }
      guard placed.insert(folder.id).inserted else { continue }
      result.append(.folder(folder, inside, open: open == folder.id))
      if open == folder.id { result += inside.map { .item($0, folder: folder.id) } }
    }
    return result
  }
}

extension Geometry {
  // Zero columns means one row that scrolls sideways when it is too long.
  static func rows(_ widths: [CGFloat], columns: Int, limit: CGFloat) -> [Range<Int>] {
    guard columns > 0, !widths.isEmpty else { return widths.isEmpty ? [] : [0..<widths.count] }
    var rows = [Range<Int>]()
    var start = 0, used: CGFloat = 0
    for (index, width) in widths.enumerated() {
      if index > start && (index - start >= columns || used + width > limit) {
        rows.append(start..<index)
        start = index
        used = 0
      }
      used += width
    }
    return rows + [start..<widths.count]
  }
}

extension Badges {
  static func combined(_ badges: [String]) -> String? {
    guard !badges.isEmpty else { return nil }
    let numbers = badges.compactMap { Int($0) }
    return numbers.count == badges.count ? short(String(numbers.reduce(0, +))) : "•"
  }
}

struct FolderIcon: View {
  let items: [Item]
  let images: [String: NSImage]
  let open: Bool
  var body: some View {
    let shown = Array(items.prefix(4))
    VStack(spacing: 1.5) {
      ForEach([0, 2], id: \.self) { row in
        HStack(spacing: 1.5) {
          ForEach([0, 1], id: \.self) { column in
            Group {
              if shown.indices.contains(row + column), let image = AppIcons.icon(shown[row + column]) {
                Image(nsImage: image).resizable().scaledToFit()
              } else {
                Color.clear
              }
            }.frame(width: 10, height: 10)
          }
        }
      }
    }.padding(2.5)
      .background(
        open ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.13),
        in: RoundedRectangle(cornerRadius: 6))
  }
}

struct BadgeMark: View {
  let text: String
  var body: some View {
    Group {
      if text == "•" {
        Circle().fill(.red).frame(width: 7, height: 7)
      } else {
        Text(text).font(.system(size: 8, weight: .bold)).monospacedDigit().foregroundStyle(.white)
          .padding(.horizontal, 3.5).frame(minWidth: 13, minHeight: 12).background(.red, in: Capsule())
      }
    }.padding(1).allowsHitTesting(false).accessibilityHidden(true)
  }
}

extension Coordinator {
  func press(_ cell: StripCell, secondary: Bool = false) {
    switch cell {
    case .item(let item, _): activate(item, secondary: secondary)
    case .folder(let folder, _, let open): openFolder(open ? nil : folder.id)
    }
  }
  func openFolder(_ id: UUID?) {
    guard state == .floating, strip.open != id else { return }
    // Keep the keyboard on the folder, whose place can change with the cells before it.
    let folder = (id ?? strip.open).map { "folder:" + $0.uuidString }
    let focused = strip.focused >= 0
    strip.open = id
    strip.focused = focused ? strip.cells.firstIndex { $0.id == folder } ?? -1 : -1
    fitStrip(keepLeft: true)
  }
  func editFolders(_ title: String, _ change: (inout Layout) -> Void) {
    let before = layout
    change(&layout)
    recordRows(title, before: before)
    save()
    refreshVisibleStrip()
  }
  func askFolder(_ ids: Set<String>, rename folder: IconFolder? = nil) {
    askText(
      folder == nil ? L("新建文件夹") : L("重命名文件夹"),
      L("文件夹只在工具条中显示，不会移动菜单栏里的图标。"), folder?.name ?? "", placeholder: L("文件夹")
    ) { [weak self] name in
      self?.editFolders(folder == nil ? L("新建文件夹") : L("重命名文件夹")) {
        if let folder { $0.renameFolder(folder.id, to: name) } else { $0.put(ids, into: nil, named: name) }
      }
    }
  }
  func askText(
    _ title: String, _ detail: String, _ value: String, placeholder: String = "",
    done: @escaping (String) -> Void
  ) {
    guard let window else { return }
    let field = NSTextField(string: value)
    field.placeholderString = placeholder
    field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = detail
    dialog.accessoryView = field
    dialog.addButton(withTitle: L("保存"))
    dialog.addButton(withTitle: L("取消"))
    dialog.window.initialFirstResponder = field
    dialog.beginSheetModal(for: window) { response in
      if response == .alertFirstButtonReturn { done(field.stringValue) }
    }
  }
}
