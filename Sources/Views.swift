import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum AppIcons {
  private static var cache: [pid_t: (String, NSImage)] = [:]
  static func clear(_ pid: pid_t) { cache[pid] = nil }
  static func icon(_ item: Item) -> NSImage? {
    if let hit = cache[item.pid], hit.0 == item.bundle { return hit.1 }
    guard let app = NSRunningApplication(processIdentifier: item.pid), app.bundleIdentifier == item.bundle,
      let image = app.icon else { return nil }
    cache[item.pid] = (item.bundle, image)
    return image
  }
}

struct ItemIcon: View {
  let item: Item
  let image: NSImage?
  var inStrip = false
  var body: some View {
    if let value = image ?? AppIcons.icon(item) {
      Image(nsImage: value).resizable().scaledToFit().frame(
        width: image == nil ? 19 : (inStrip ? max(18, item.frame.width + 10) : 48),
        height: image == nil ? 19 : (inStrip ? 32 : 24))
    } else {
      Image(systemName: "app.dashed").frame(width: 20)
    }
  }
}

struct StripView: View {
  // The coordinator already owns the panel and its hosting view.
  weak var model: Coordinator?
  @ObservedObject var strip: StripContent
  @Environment(\.colorScheme) private var scheme
  @State private var pressed: String?
  @AppStorage("glassStrip") private var glass = false
  @AppStorage("gap") var gap = 4.0
  @AppStorage("keepStrip") var keep = false
  var body: some View {
    HStack(spacing: 0) {
      if strip.items.isEmpty {
        Button("选择要隐藏的图标") { model?.editLayout() }
          .buttonStyle(.plain).frame(maxWidth: .infinity)
      } else {
        ScrollViewReader { reader in
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
              ForEach(Array(strip.items.enumerated()), id: \.element.id) { i, item in
                Button {
                  model?.activate(item)
                } label: {
                  ItemIcon(item: item, image: strip.images[item.id], inStrip: true)
                    .frame(width: Geometry.cellWidth(item.frame.width, gap: gap), height: 34)
                    .clipped()
                    .background(
                      strip.focused == i ? Color.accentColor.opacity(0.19) : .clear,
                      in: RoundedRectangle(cornerRadius: 6)
                    )
                    .contentShape(Rectangle())
                }.buttonStyle(StripButtonStyle()).help(item.name).accessibilityLabel(item.name).id(
                  i
                )
                .scaleEffect(pressed == item.id ? 0.9 : 1)
                .overlay(SecondaryClick {
                  pressed = item.id
                  DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { pressed = nil }
                  model?.activate(item, secondary: true)
                })
                .onHover {
                  if $0 { strip.focused = i } else if strip.focused == i { strip.focused = -1 }
                }
              }
            }
          }.mask {
            GeometryReader { proxy in
              let width = strip.items.reduce(CGFloat.zero) { $0 + Geometry.cellWidth($1.frame.width, gap: gap) }
              if width > proxy.size.width {
                let edge = min(0.15, 12 / max(1, proxy.size.width))
                LinearGradient(stops: [
                  .init(color: .black.opacity(0.3), location: 0),
                  .init(color: .black, location: edge),
                  .init(color: .black, location: 1 - edge),
                  .init(color: .black.opacity(0.3), location: 1)
                ], startPoint: .leading, endPoint: .trailing)
              } else { Color.black }
            }
          }.onValueChange(of: strip.focused) { value in if value >= 0 { reader.scrollTo(value) } }
        }
      }
      Button {
        model?.setPinned(!keep)
      } label: {
        Image(systemName: keep ? "lock.open.fill" : "lock.fill")
          .font(.system(size: 14)).frame(width: 34, height: 34).contentShape(Rectangle())
      }.buttonStyle(StripButtonStyle())
        .accessibilityLabel(keep ? "解除锁定" : "锁定工具条")
        .help(keep ? "解除锁定" : "锁定工具条，始终显示并刷新图标")
      Button {
        model?.openMenu(fromStrip: true)
      } label: {
        Image(systemName: "gearshape").font(.system(size: 17)).frame(width: 36, height: 34)
          .contentShape(Rectangle())
      }.buttonStyle(StripButtonStyle()).help("BarFold 菜单").accessibilityLabel("BarFold 菜单")
    }.frame(height: Geometry.stripHeight)
      .onHover { inside in
        guard let model else { return }
        // Let the running capture loop adjust its cadence without restarting a scan.
        model.stripHover = inside && model.state == .floating && !model.screenLocked
      }
      .background {
        if glass { Rectangle().fill(.regularMaterial) }
        else { scheme == .dark
          ? Color(red: 0.27, green: 0.505, blue: 0.715).opacity(0.96)
          : Color(red: 0.79, green: 0.87, blue: 0.94).opacity(0.96) }
      }
      .clipShape(RoundedRectangle(cornerRadius: 15))
      .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.12)))
      .onValueChange(of: gap) { _ in model?.fitStrip() }
  }
}

struct ShortcutNotice: View {
  @ObservedObject var hub: ShortcutHub
  var body: some View {
    if !hub.conflict.isEmpty { Text(hub.conflict).foregroundStyle(.orange) }
  }
}
struct UpdateView: View {
  @ObservedObject var service: UpdateService
  let version: String
  var body: some View {
    Card {
      HStack {
        Text("BarFold " + version).font(.headline)
        Spacer()
        Button(service.available.map { "查看 " + $0 } ?? "检查更新…") { service.check() }.buttonStyle(
          SettingsAction(width: 156)
        ).disabled(!service.ready)
      }
      Text(service.status).foregroundStyle(.secondary).textSelection(.enabled)
      if let date = service.last { Text("上次检查 " + date.formatted()).font(.caption) }
      Divider()
      Toggle("每天自动检查更新", isOn: Binding(get: { service.automatic }, set: service.setAutomatic))
      Text("发现新版时显示更新说明，可选择安装、稍后提醒或跳过。").font(.callout).foregroundStyle(.secondary)
    }
    Card {
      Picker("更新来源", selection: Binding(get: { service.source }, set: service.setSource)) {
        Text("GitHub Releases").tag(UpdateSource.github)
        Text("本地目录").tag(UpdateSource.local)
      }.pickerStyle(.segmented).disabled(service.inSession)
      if service.source == .github {
        Text("从 GitHub 获取 BarFold 正式版，无需登录。安装前会验证更新清单和安装包的签名。")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        Text(service.directory.path).font(.callout).foregroundStyle(.secondary).lineLimit(2)
          .truncationMode(.middle).textSelection(.enabled)
        HStack {
          Button("选择目录…") { service.choose() }.disabled(service.inSession)
          Button("在访达中打开") { NSWorkspace.shared.open(service.directory) }
        }
        Text("解压更新套件，选择同时包含 appcast.xml 和版本 ZIP 的文件夹，再点“检查更新”。")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

extension Coordinator {
  func renderSettings() {
    do {
      for i in 0...4 {
        page = i
        let view = NSHostingView(rootView: Preferences(model: self))
        view.frame = NSRect(x: 0, y: 0, width: 860, height: 660)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(3) }
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: "Build/Page-\(i).png"))
      }
      exit(0)
    } catch {
      print(error)
      exit(1)
    }
  }
}

private struct StripButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.90 : 1)
      .background(
        configuration.isPressed ? Color.accentColor.opacity(0.28) : .clear,
        in: RoundedRectangle(cornerRadius: 6)
      )
      .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
  }
}
private struct SecondaryClick: NSViewRepresentable {
  let action: () -> Void
  class HitView: NSView {
    var handler: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent else { return nil }
      switch event.type {
      case .leftMouseDown where event.modifierFlags.contains(.control): return super.hitTest(point)
      case .rightMouseDown, .rightMouseUp: return super.hitTest(point)
      default: return nil
      }
    }
    override func mouseDown(with event: NSEvent) { handler?() }
    override func rightMouseDown(with event: NSEvent) { handler?() }
  }
  func makeNSView(context: Context) -> HitView { HitView() }
  func updateNSView(_ view: HitView, context: Context) { view.handler = action }
}

struct LayoutTable: View {
  @ObservedObject var model: Coordinator
  @ObservedObject var hub: ShortcutHub
  let normal: Bool
  @AppStorage("showItemNames") private var showItemNames = true
  @Environment(\.colorScheme) private var scheme
  @State private var search = ""
  private var shortcutWidth: CGFloat { normal ? 236 : 158 }
  private let hiddenWidth: CGFloat = 64
  var body: some View {
    let current = Dictionary(uniqueKeysWithValues: model.items.map { ($0.id, $0) })
    let rules = Dictionary(uniqueKeysWithValues: model.layout.rules.map { ($0.id, $0) })
    let candidates =
      normal
      ? model.items.compactMap { rules[$0.id] }
      : model.layout.rules.filter { current[$0.id] != nil }
    let rows = candidates.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    let offline = model.layout.rules.filter {
      current[$0.id] == nil && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
    }
    VStack(spacing: 0) {
      VStack(spacing: 5) {
        HStack(spacing: 0) {
          if !normal { Text("始终隐藏").frame(width: 78) }
          Text("隐藏").frame(width: hiddenWidth)
          Text("图标").frame(width: 300)
          Text("快捷键").frame(width: shortcutWidth)
        }.font(.system(size: 12, weight: .semibold)).frame(height: 26)
        if model.busy && (model.items.isEmpty || !model.layoutReady) {
          Text("正在识别菜单栏图标…").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.items.isEmpty {
          if #available(macOS 14, *) {
            ContentUnavailableView(
              "暂未识别到图标", systemImage: "menubar.rectangle", description: Text("请先展开图标，点击刷新。"))
          } else {
            // ContentUnavailableView requires macOS 14.
            VStack(spacing: 8) {
              Image(systemName: "menubar.rectangle").font(.system(size: 40))
                .foregroundStyle(.secondary)
              Text("暂未识别到图标").font(.title2.bold())
              Text("请先展开图标，点击刷新。").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        } else {
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(rows) { rule in row(rule, current[rule.id]) }
              if !offline.isEmpty {
                DisclosureGroup("未运行的应用（\(offline.count)）") {
                  ForEach(offline) { rule in row(rule, nil) }
                }.padding(.top, 6)
              }
            }
          }.scrollIndicators(.automatic)
        }
      }.frame(width: 600, height: 519, alignment: .top)
        .background(SettingsStyle.surface(scheme), in: RoundedRectangle(cornerRadius: 15))
        .clipShape(RoundedRectangle(cornerRadius: 15))
      let tip = hub.recordingID != nil
        ? "请按下组合键。Esc 保留原快捷键，Delete 清除。录制结束后可调整图标。"
        : (normal ? "同组内拖动可调整菜单栏顺序。勾选隐藏会移动图标，灰色项需手动处理。" : "拖动图标调整工具条顺序。始终隐藏的图标仍可用快捷键打开。")
      HStack(spacing: 6) {
        Text(hub.conflict.isEmpty ? tip : hub.conflict).lineLimit(1)
        Spacer(minLength: 2)
        Text(model.metrics).lineLimit(1).monospacedDigit()
      }.font(.system(size: 11))
        .foregroundStyle(hub.conflict.isEmpty ? Color.primary.opacity(0.7) : .orange)
        .frame(width: 600, height: 24)
      HStack {
        TextField("搜索图标", text: $search).frame(width: 150)
        Button("导入布局…") { model.transferLayout(importing: true) }
        Button("导出布局…") { model.transferLayout(importing: false) }
        Button("刷新图标") { model.editLayout() }
          .buttonStyle(SettingsAction(width: 156))
      }
        .disabled(model.moving || model.busy || hub.recordingID != nil)
        .padding(.top, 14)
    }
  }
  func toggle(_ item: Item?, _ rule: Rule, always: Bool) -> some View {
    Toggle(
      always ? "始终隐藏" : "隐藏",
      isOn: Binding(
        get: { always ? rule.zone == .hidden : rule.zone != .pinned },
        set: { value in
          if let item {
            model.place(
              item, in: always ? (value ? .hidden : .folded) : (value ? .folded : .pinned))
          }
        })
    ).toggleStyle(.checkbox).labelsHidden().frame(width: always ? 78 : hiddenWidth)
      .tint(SettingsStyle.check)
      .overlay {
        if always ? rule.zone == .hidden : rule.zone != .pinned {
          RoundedRectangle(cornerRadius: 4.5).fill(SettingsStyle.check).frame(width: 16, height: 16)
            .overlay(
              Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy))
                .foregroundStyle(.white)
            )
            .opacity(
              item?.movable == true && model.state == .expanded && !model.moving && !model.busy
                && !model.entryObstructed && hub.recordingID == nil ? 1 : 0.46
            )
            .accessibilityHidden(true).allowsHitTesting(false)
        }
      }
      .accessibilityLabel(rule.name + (always ? " 始终隐藏" : " 隐藏"))
      .disabled(
        item?.movable != true || model.state != .expanded || model.moving || model.busy
          || model.entryObstructed || hub.recordingID != nil)
  }
  func row(_ rule: Rule, _ item: Item?) -> some View {
    HStack(spacing: 0) {
      if !normal { toggle(item, rule, always: true) }
      toggle(item, rule, always: false)
      HStack(spacing: 10) {
        Group {
          if let item {
            ItemIcon(item: item, image: model.images[item.id])
          } else {
            Image(systemName: "app.dashed").foregroundStyle(.secondary)
          }
        }.frame(width: 48, height: 24, alignment: .center).clipped()
        if showItemNames || item == nil {
          Text(rule.name).font(.system(size: 12, weight: .medium))
            .lineLimit(1).truncationMode(.tail).frame(width: 180, alignment: .leading)
        }
      }.padding(.leading, showItemNames || item == nil ? 60 : 0)
        .frame(width: 300, height: 24, alignment: showItemNames || item == nil ? .leading : .center)
        .accessibilityElement(children: .ignore).accessibilityLabel(rule.name)
        .help(rule.name)
        .background(
          SettingsStyle.row(
            scheme, pinned: rule.zone == .pinned, selected: model.selectedID == rule.id),
          in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selectedID = rule.id }
        .draggable(model.dragToken + rule.id)
        .dropDestination(for: String.self) { payload, _ in
          guard payload.count == 1, let value = payload.first, value.hasPrefix(model.dragToken),
            let item, !model.busy, !model.moving, model.state == .expanded,
            let source = model.items.first(where: {
              $0.id == String(value.dropFirst(model.dragToken.count))
            }),
            source.id != item.id, hub.recordingID == nil, !model.entryObstructed
          else { return false }
          if normal {
            model.reorderMenu(source, onto: item)
          } else {
            model.layout.move(source.id, onto: item.id)
            model.save()
          }
          return true
        }
        .contextMenu {
          if let item {
            if rule.displacedTo != nil {
              Button("恢复常驻位置") { model.place(item, in: .pinned) }
                .disabled(model.moving || model.busy || model.state != .expanded)
            }
            Button("更新此图标") { model.refreshImage(item) }
              .disabled(!model.capture || model.moving || model.busy || model.state != .expanded)
          }
        }
      Group {
        if item == nil {
          Button("移除离线规则") {
            hub.bind(rule.id, nil)
            model.layout.rules.removeAll { $0.id == rule.id }
            model.save()
          }.frame(width: 138)
        } else if item?.isSystemIndicator == true {
          Text("系统保留").font(.caption).foregroundStyle(.secondary).frame(width: 138)
        } else if normal && item?.id != model.items.first?.id {
          Color.clear.frame(height: 1)
        } else if normal || item?.unique != true {
          Text(normal ? "只适用于聚合模式" : "需手动操作").font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary).frame(
              width: 138)
        } else {
          HotKeyControl(hub: hub, id: rule.id)
        }
      }.frame(width: shortcutWidth, height: 24)
    }.frame(height: 24)
  }
}

extension View {
  // The two-parameter onChange requires macOS 14; macOS 13 has only the deprecated form.
  @ViewBuilder func onValueChange<V: Equatable>(
    of value: V, perform action: @escaping (V) -> Void
  ) -> some View {
    if #available(macOS 14, *) {
      onChange(of: value) { _, new in action(new) }
    } else {
      onChange(of: value, perform: action)
    }
  }
}

extension Coordinator {
  func transferLayout(importing: Bool) {
    guard let window else { return }
    let dialog: NSSavePanel = importing ? NSOpenPanel() : NSSavePanel()
    dialog.nameFieldStringValue = "layout.json"
    dialog.allowedContentTypes = [.json]
    dialog.beginSheetModal(for: window) { [weak self] result in
      guard let self, result == .OK, let url = dialog.url else { return }
      guard !moving, !busy else {
        message = "正在更新图标，请稍后再试。"
        return
      }
      do {
        if importing {
          var next = try Layout.decode(Data(contentsOf: url)).persisted
          guard state == .expanded, let markers = actualBounds(), markers.valid else {
            message = "请先展开菜单栏并刷新图标，确认分隔标记可见后再导入布局。"
            return
          }
          next.register(items, bounds: markers)
          layout = next
          save()
          syncShortcuts()
          message = "已导入布局，当前分组以系统菜单栏为准。"
        } else {
          try JSONEncoder().encode(layout.persisted).write(to: url, options: .atomic)
        }
      } catch { message = "布局文件处理失败：" + error.localizedDescription }
    }
  }
}
