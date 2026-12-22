import AppKit

// One edit made in BarFold. Moves done by hand with ⌘ in the menu bar are the
// system's own and never appear here.
struct LayoutUndo {
  struct Move: Equatable {
    let id: String
    let name: String
    let zone: Zone
    // Neighbours in the same group before the move.
    let left: String?
    let right: String?
    let x: CGFloat
    init(_ item: Item, in items: [Item], bounds: Boundaries) {
      let zone = bounds.zone(item.frame.midX)
      let row = items.filter { bounds.zone($0.frame.midX) == zone }
        .sorted { $0.frame.midX < $1.frame.midX }
      let index = row.firstIndex { $0.id == item.id }
      func neighbour(_ offset: Int) -> String? {
        guard let index, row.indices.contains(index + offset) else { return nil }
        let id = row[index + offset].id
        return id.hasPrefix("session:") ? nil : id
      }
      id = item.id
      name = item.name
      self.zone = zone
      left = neighbour(-1)
      right = neighbour(1)
      x = item.frame.midX
    }
  }
  enum Change {
    // Regrouped are the groups the edit itself changed, without moving an icon.
    case rows(Layout, imported: Bool, shortcut: Shortcut?, regrouped: [String: Zone] = [:])
    case moves([Move])
  }
  let title: String
  var change: Change
  static let limit = 20

  // The next icon that is not back in place and the neighbour to drop it on.
  // An icon lands behind a neighbour on its right and before one on its left.
  static func step(_ moves: [Move], items: [Item], bounds: Boundaries)
    -> (item: Item, target: Item?, pending: [Move])?
  {
    var rest = moves.filter { move in
      items.contains { $0.id == move.id && $0.unique && $0.movable }
    }
    // The last icon dropped at a marker ends up next to it. Go through each
    // group from the far end, so the icons return in their old order.
    if rest.count > 1 {
      rest.sort { $0.zone == .pinned ? $1.zone != .pinned || $0.x > $1.x : $1.zone != .pinned && $0.x < $1.x }
    }
    while let move = rest.first, let item = items.first(where: { $0.id == move.id }) {
      func neighbour(_ id: String?) -> Item? {
        items.first { $0.id == id && $0.unique && bounds.zone($0.frame.midX) == move.zone }
      }
      var target: Item?
      if moves.count == 1 {
        if let left = neighbour(move.left), item.frame.midX < left.frame.midX {
          target = left
        } else if let right = neighbour(move.right), item.frame.midX > right.frame.midX {
          target = right
        }
      }
      if target != nil || bounds.zone(item.frame.midX) != move.zone { return (item, target, rest) }
      rest.removeFirst()
    }
    return nil
  }
}

extension Layout {
  // Put the rows back as they were. A running icon keeps the group it is really
  // in, because only a move in the menu bar can change that.
  func undone(
    to before: Layout, live: Set<String>, imported: Bool, regrouped: [String: Zone] = [:]
  ) -> Layout {
    let now = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })
    let old = Set(before.rules.map(\.id))
    var next = self
    next.folders = before.folders
    next.rules =
      before.rules.compactMap { rule in
        if var current = now[rule.id], live.contains(rule.id) || !imported {
          current.alias = rule.alias
          // Not if the group changed again since, or the app has started meanwhile.
          let running = live.contains(rule.id)
          if regrouped[rule.id] == current.zone, current.displacedTo == nil,
            !running || rule.displacedTo == current.zone
          {
            current.zone = rule.zone
            current.displacedTo = running ? rule.displacedTo : nil
          }
          return current
        }
        return rule.id.hasPrefix("session:") ? nil : rule
      } + rules.filter { !old.contains($0.id) && (!imported || live.contains($0.id)) }
    return next
  }
}

extension Coordinator {
  func recordRows(
    _ title: String, before: Layout, imported: Bool = false, shortcut: Shortcut? = nil,
    regrouped: [String: Zone] = [:]
  ) {
    guard before != layout else { return }
    push(LayoutUndo(
      title: title,
      change: .rows(before, imported: imported, shortcut: shortcut, regrouped: regrouped)))
  }
  // A batch moves one icon after another and is undone in one step.
  func recordMove(_ move: LayoutUndo.Move, to zone: Zone, batch: String?, chained: Bool) {
    if chained, case .moves(let moves) = undoStack.last?.change {
      undoStack[undoStack.count - 1].change = .moves(moves + [move])
      return
    }
    let title = batch ?? (move.zone == zone ? L("移动“\(move.name)”") : L("将“\(move.name)”移到\(zone.title)区"))
    push(LayoutUndo(title: title, change: .moves([move])))
  }
  func push(_ entry: LayoutUndo) {
    undoStack.append(entry)
    undoStack.removeFirst(max(0, undoStack.count - LayoutUndo.limit))
  }
  var canUndoLayout: Bool {
    !undoStack.isEmpty && supported && ax && state == .expanded && !moving && !busy
      && !entryObstructed && !screenLocked
  }
  func undoLayout() {
    guard canUndoLayout, let entry = undoStack.popLast() else { return }
    switch entry.change {
    case .rows(let before, let imported, let shortcut, let regrouped):
      let live = Set(items.map(\.id))
      let restored = layout.undone(
        to: before, live: live, imported: imported, regrouped: regrouped)
      let returned = Set(restored.rules.map(\.id)).subtracting(layout.rules.map(\.id))
      layout = restored
      if let shortcut, let id = returned.first { shortcuts.bind(id, shortcut) }
      save()
      syncShortcuts()
      message = L("已撤销：") + entry.title
    case .moves(let moves): undoMoves(moves, of: entry)
    }
  }
  // Every step is checked again, like a move made from the layout page.
  func undoMoves(_ moves: [LayoutUndo.Move], of entry: LayoutUndo) {
    guard let markers = actualBounds() else {
      undoStack.append(entry)
      message = L("无法确认分隔位置，请刷新图标后再撤销。")
      return
    }
    guard let step = LayoutUndo.step(moves, items: items, bounds: markers) else {
      message = moves.allSatisfy { move in items.contains { $0.id == move.id } }
        ? L("已撤销：") + entry.title : L("相关应用未运行，无法撤销这次移动。")
      return
    }
    let pending = LayoutUndo(title: entry.title, change: .moves(step.pending))
    place(step.item, in: step.pending[0].zone, relativeTo: step.target, undoing: pending)
    if !moving { undoStack.append(pending) }
  }
}
