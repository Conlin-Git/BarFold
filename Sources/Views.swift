import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ItemIcon: View {
  let item: Item
  let image: NSImage?
  var body: some View {
    if let value = image ?? NSRunningApplication(processIdentifier: item.pid)?.icon {
      Image(nsImage: value).resizable().scaledToFit().frame(
        width: image == nil ? 19 : max(18, item.frame.width), height: 21)
    } else {
      Image(systemName: "app.dashed").frame(width: 20)
    }
  }
}

struct StripView: View {
  @ObservedObject var model: Coordinator
  @AppStorage("gap") var gap = 4.0
  var body: some View {
    HStack(spacing: 4) {
      ScrollViewReader { reader in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: gap) {
            ForEach(Array(model.stripItems.enumerated()), id: \.element.id) { i, item in
              Button {
                model.activate(item)
              } label: {
                ItemIcon(item: item, image: model.images[item.id])
                  .frame(width: max(28, item.frame.width), height: 29)
                  .background(
                    model.focused == i ? Color.accentColor.opacity(0.19) : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(StripButtonStyle()).help(item.name).accessibilityLabel(item.name).id(i)
                .overlay(SecondaryClick { model.activate(item, secondary: true) })
                .onHover { if $0 { model.focused = i } }
            }
          }
        }.onChange(of: model.focused) { _, value in reader.scrollTo(value) }
      }
      Divider().frame(height: 18)
      Button {
        model.collapse()
        model.show(0)
      } label: {
        Image(systemName: "gearshape").frame(width: 26, height: 28)
      }.help("设置").buttonStyle(.plain)
    }.padding(.horizontal, 7).frame(height: 38)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
      .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.12)))
  }
}

struct Tile: View {
  let symbol: String
  let color: Color
  var body: some View {
    Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
      .frame(width: 24, height: 24).background(
        color.gradient, in: RoundedRectangle(cornerRadius: 6))
  }
}
private struct Card<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 13) { content }.frame(
      maxWidth: .infinity, alignment: .leading
    ).padding(16)
      .background(.background.opacity(0.74), in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.10)))
  }
}
struct Preferences: View {
  @ObservedObject var model: Coordinator
  @AppStorage("normal") var normal = false
  @AppStorage("trigger") var trigger = BarTrigger.hover.rawValue
  @AppStorage("keepStrip") var keep = false
  @AppStorage("delay") var delay = 15.0
  @AppStorage("gap") var gap = 4.0

  private let pages: [(String, String, Color)] = [
    ("通用设置", "slider.horizontal.3", .red), ("菜单栏布局", "rectangle.split.3x1", .orange),
    ("权限", "checkmark.shield.fill", .green), ("软件更新", "arrow.triangle.2.circlepath", .blue),
    ("使用教程", "play.rectangle.fill", .pink),
  ]
  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 5) {
        Spacer().frame(height: 49)
        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(
          width: 80, height: 80)
        Text("BarFold").font(.system(size: 20, weight: .semibold))
        Text("版本 " + model.version).font(.callout).foregroundStyle(.secondary)
        Spacer().frame(height: 20)
        ForEach(pages.indices, id: \.self) { i in
          let p = pages[i]
          Button {
            if i == 1 {
              model.editLayout()
            } else {
              model.page = i
              model.updatePermissions()
            }
          } label: {
            HStack(spacing: 11) {
              Tile(symbol: p.1, color: p.2)
              Text(p.0)
              Spacer()
            }
            .padding(.horizontal, 10).frame(height: 34)
            .foregroundStyle(i == model.page ? Color.white : Color.primary)
            .background(
              i == model.page ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
        Spacer()
        if model.supported {
          Button(model.state == .paused ? "恢复管理" : "暂停管理") { model.pause() }.buttonStyle(.link)
        }
        Button("退出 BarFold") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(
          .secondary
        ).padding(.vertical, 10)
      }.padding(.horizontal, 13).frame(width: 200).frame(maxHeight: .infinity).background(
        .thinMaterial)
      Divider()
      VStack(alignment: .leading, spacing: 16) {
        let page = pages[model.page]
        HStack(spacing: 10) {
          Tile(symbol: page.1, color: page.2)
          Text(page.0).font(.title2.bold())
          Spacer()
          if model.state == .interacting && !model.menuFeedback.isEmpty {
            Text(model.menuFeedback).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          if model.busy || model.moving { ProgressView().controlSize(.small) }
          if model.supported && model.state != .paused && model.page < 2 {
            Button(
              model.state == .floating || model.state == .normal || model.state == .interacting
                ? "隐藏" : "显示"
            ) {
              model.testEntry()
            }.disabled(model.busy || model.moving)
              .help("在当前屏幕试用菜单栏入口。")
              .contextMenu {
                Button("刷新图标") { model.refreshIcons() }
                Button("展开全部") { model.expand() }
                Button("检查更新…") {
                  model.show(3)
                  model.updates.check()
                }
              }
            Button(model.state == .expanded ? "收起图标" : "展开全部") {
              if model.state == .expanded { model.collapse() } else { model.expand() }
            }.disabled(model.busy || model.moving)
          }
        }
        if !model.message.isEmpty && model.page != 3 {
          HStack {
            Text(model.message).font(.callout).lineLimit(2)
            Spacer()
            Button {
              model.message = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }.buttonStyle(.plain)
          }
          .padding(10).background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
        }
        switch model.page {
        case 0: general
        case 1: layout
        case 2: permissions
        case 4: guide
        default:
          UpdateView(service: model.updates, version: model.version + " (" + model.build + ")")
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 28).padding(.top, 34).padding(.bottom, 18).frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
      )
      .background(Color(nsColor: .windowBackgroundColor))
    }.frame(width: 860, height: 660)
  }
  @ViewBuilder var general: some View {
    VStack(alignment: .leading, spacing: 16) {
      Card {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
          GridRow {
            Color.clear.frame(width: 148, height: 1)
            Toggle("开机自启动", isOn: Binding(get: { model.login }, set: model.setLogin))
          }
          GridRow(alignment: .top) {
            Text("模式选择").frame(width: 148, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
              Picker("模式选择", selection: $normal) {
                Text("聚合模式").tag(false)
                Text("普通模式").tag(true)
              }.pickerStyle(.radioGroup).labelsHidden().onChange(of: normal) { model.switchMode() }
              Text(normal ? "在系统菜单栏空白处停留 0.2 秒即可展开。" : "右键点击 BarFold 图标打开菜单。").font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          GridRow {
            Text("菜单栏图标间隙").frame(width: 148, alignment: .trailing)
            Picker(
              "菜单栏图标间隙",
              selection: Binding(
                get: { model.spacing },
                set: { value in
                  if value != model.spacing && value.confirm() {
                    model.spacing = value
                    model.message = "请注销后重新登录，使间隙更改完全生效。"
                  }
                })
            ) {
              ForEach(IconSpacing.allCases) { option in Text(option.rawValue).tag(option) }
            }.labelsHidden().frame(width: 205).disabled(!model.supported)
          }
        }.padding(.vertical, 4)
      }
      HStack(spacing: 9) {
        Tile(symbol: "square.grid.2x2.fill", color: .cyan)
        Text("聚合模式专用功能").font(.headline)
      }
      Card {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 13) {
          GridRow(alignment: .top) {
            Text("显示浮条的方式").frame(width: 148, alignment: .trailing)
            Picker("显示浮条的方式", selection: $trigger) {
              ForEach(BarTrigger.allCases) { option in Text(option.rawValue).tag(option.rawValue) }
            }.pickerStyle(.radioGroup).labelsHidden()
          }
          GridRow {
            Text("自动隐藏延迟时间").frame(width: 148, alignment: .trailing)
            HStack {
              Slider(value: $delay, in: 5...60, step: 5).frame(width: 205).accessibilityLabel(
                "自动隐藏延迟时间")
              Text("\(Int(delay)) 秒").monospacedDigit().frame(width: 50, alignment: .leading)
            }
          }
          GridRow {
            Color.clear.frame(width: 148, height: 1)
            Text("关闭应用菜单后，经过设定时间再收起原图标。").font(.caption).foregroundStyle(.secondary)
          }
          GridRow {
            Text("BarFold 菜单栏图标").frame(width: 148, alignment: .trailing)
            Menu {
              ForEach(StatusIcon.symbols, id: \.self) { name in
                Button {
                  model.selectSymbol(name)
                } label: {
                  if let image = StatusIcon.image(name) { Image(nsImage: image) }
                }
              }
              Divider()
              Button("透明图标") { model.selectSymbol("transparent") }
              Button("选择自定义图片…") { model.selectSymbol("custom") }
            } label: {
              HStack {
                if model.symbolName == "transparent" {
                  Text("透明图标")
                } else if let image = StatusIcon.image(model.symbolName) {
                  Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 15)
                }
                Spacer()
              }
            }.frame(width: 205).accessibilityLabel("BarFold 菜单栏图标")
          }
          GridRow {
            Text("浮条图标间距").frame(width: 148, alignment: .trailing)
            Picker("浮条图标间距", selection: $gap) {
              Text("紧凑").tag(0.0)
              Text("标准").tag(4.0)
              Text("宽松").tag(10.0)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 205)
          }
          GridRow {
            Color.clear.frame(width: 148, height: 1)
            Toggle("工具条始终显示", isOn: $keep).onChange(of: keep) { model.togglePinned() }
          }
        }
      }.disabled(normal || !model.supported).opacity(normal ? 0.53 : 1)
      if !normal && !model.ax {
        Button("前往权限设置，启用图标识别 ›") { model.page = 2 }.buttonStyle(.link)
      }
    }.font(.system(size: 13))
  }

  @ViewBuilder var layout: some View {
    if !model.ax {
      Card {
        Label("手动分组可用", systemImage: "hand.point.up.left")
        Text("按住 ⌘ 把要隐藏的图标拖到两个分隔标记之间。辅助功能权限可启用列表识别和分组。").foregroundStyle(.secondary)
        Button("查看权限") { model.page = 2 }
      }
    } else {
      LayoutTable(model: model, hub: model.shortcuts, normal: normal)
    }
  }
  @ViewBuilder var guide: some View {
    Card {
      Label("展开和收起", systemImage: "menubar.rectangle").font(.headline)
      Text("按住 ⌘ 拖动原菜单栏图标，最左侧的分隔标记以左为始终隐藏，两个标记之间为隐藏，右侧为常驻。点击“收起图标”生效。")
      Text("普通模式在原栏展开。聚合模式使用独立浮条，右键入口可刷新图标或暂停管理。")
    }
    Card {
      Label("操作浮条", systemImage: "cursorarrow.click").font(.headline)
      Text("左键打开对应应用的菜单，右键请求它的辅助菜单。也可以用方向键选择，按回车确认，按 Esc 收起。")
      Text("部分系统图标、没有提供辅助功能操作的图标需要直接点选。如果系统没有报告菜单关闭，点 BarFold 即可收起。")
    }
    Card {
      Label("管理布局与快捷键", systemImage: "keyboard").font(.headline)
      Text("拖动图标行调整浮条顺序。勾选隐藏或始终隐藏会请求移动原图标。请在主屏操作，避免使用两个管理工具同时折叠。")
      Text("点击录制框后按带 ⌘、⌥ 或 ⌃ 的组合键。按 Esc 取消，按删除键清除。")
      HStack {
        Text("显示或隐藏图标")
        Spacer()
        HotKeyControl(hub: model.shortcuts, id: "global")
      }
    }
  }
  @ViewBuilder var permissions: some View {
    ForEach([false, true], id: \.self) { screen in
      let granted = screen ? model.capture : model.ax
      Card {
        HStack {
          Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(
            granted ? .green : .secondary)
          Text(screen ? "屏幕与系统音频录制" : "辅助功能").font(.headline)
          Spacer()
          Button(granted ? "已允许 · 查看" : "前往授权") { model.request(screen) }
        }
        Text(
          screen ? "可选。仅为浮条获取菜单栏图标快照，不录音，不保存到磁盘。未开启时显示应用图标。" : "识别图标并打开对应菜单。只有在你主动更改分组时才会尝试拖动图标。"
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    Button("重新检查权限") { model.updatePermissions() }
    Text("如果系统提示重新打开，请退出后再次启动 BarFold。").font(.callout).foregroundStyle(.secondary)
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
          .borderedProminent
        ).disabled(!service.ready)
      }
      Text(service.status).foregroundStyle(.secondary).textSelection(.enabled)
      if let date = service.last { Text("上次检查 " + date.formatted()).font(.caption) }
      Divider()
      Toggle("每天自动检查更新", isOn: Binding(get: { service.automatic }, set: service.setAutomatic))
      Text("发现新版时只在菜单中提醒。安装前会向你确认。").font(.callout).foregroundStyle(.secondary)
    }
    Card {
      Label("本地更新目录", systemImage: "folder").font(.headline)
      Text(service.directory.path).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        .truncationMode(.middle).textSelection(.enabled)
      HStack {
        Button("选择目录…") { service.choose() }
        Button("在访达中打开") { NSWorkspace.shared.open(service.directory) }
      }
    }
    Text("将收到的更新套件解压，选择包含 appcast.xml 和版本 ZIP 的文件夹，再点“检查更新”。无需登录 GitHub。").foregroundStyle(
      .secondary
    ).fixedSize(horizontal: false, vertical: true)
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
      case .rightMouseDown, .rightMouseUp: return super.hitTest(point)
      default: return nil
      }
    }
    override func rightMouseDown(with event: NSEvent) { handler?() }
  }
  func makeNSView(context: Context) -> HitView { HitView() }
  func updateNSView(_ view: HitView, context: Context) { view.handler = action }
}

private struct LayoutTable: View {
  @ObservedObject var model: Coordinator
  @ObservedObject var hub: ShortcutHub
  let normal: Bool
  var body: some View {
    VStack(spacing: 6) {
      HStack(spacing: 6) {
        if !normal { Text("始终隐藏").frame(width: 67) }
        Text("隐藏").frame(width: 50)
        Text("图标").frame(maxWidth: .infinity)
        Text("快捷键").frame(width: 138)
      }.font(.headline).padding(.vertical, 5)
      if model.layout.rules.isEmpty {
        ContentUnavailableView(
          "暂未识别到图标", systemImage: "menubar.rectangle", description: Text("请先展开图标，点击刷新。"))
      } else {
        ScrollView {
          LazyVStack(spacing: 3) {
            ForEach(model.layout.rules, id: \.id) { (rule: Rule) in
              row(rule, model.items.first { $0.id == rule.id })
            }
          }
        }
      }
    }.padding(12).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    HStack {
      Button("刷新图标") { model.editLayout() }
      Button("全部隐藏") { model.hideAll() }.disabled(model.hideCandidates.isEmpty)
      Button("重置顺序") {
        model.layout = Layout()
        model.save()
        model.editLayout()
      }
      Spacer()
      Text(model.metrics).font(.caption).foregroundStyle(.secondary)
    }.disabled(model.moving || model.busy)
    if !hub.conflict.isEmpty { Text(hub.conflict).foregroundStyle(.orange) }
    Text("拖动图标行可调整浮条顺序。勾选隐藏会移动菜单栏图标，灰色项目请按住 ⌘ 手动拖动。").font(.caption).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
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
    ).toggleStyle(.checkbox).labelsHidden().frame(width: always ? 67 : 50)
      .accessibilityLabel(rule.name + (always ? " 始终隐藏" : " 隐藏"))
      .disabled(item?.movable != true || model.state != .expanded || model.moving || model.busy)
  }
  func row(_ rule: Rule, _ item: Item?) -> some View {
    HStack(spacing: 6) {
      if !normal { toggle(item, rule, always: true) }
      toggle(item, rule, always: false)
      HStack(spacing: 8) {
        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
        Spacer(minLength: 0)
        if let item {
          ItemIcon(item: item, image: model.images[item.id]).frame(maxWidth: 70).clipped()
        }
        Text(rule.name).font(.callout).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
      }.padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 28)
        .background(
          Color.accentColor.opacity(
            model.selectedID == rule.id ? 0.5 : (rule.zone == .pinned ? 0.08 : 0.23)),
          in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selectedID = rule.id }
        .onDrag {
          model.dragging = rule.id
          return NSItemProvider(object: rule.id as NSString)
        }
        .onDrop(of: [UTType.plainText], isTargeted: nil) { _ in
          guard let id = model.dragging, !model.busy, !model.moving else { return false }
          model.dragging = nil
          model.layout.reorder(id, before: rule.id)
          model.save()
          return true
        }
      if item == nil {
        Button("移除离线规则") {
          hub.bind(rule.id, nil)
          model.layout.rules.removeAll { $0.id == rule.id }
          model.save()
        }.frame(width: 138)
      } else if normal || item?.unique != true {
        Text(normal ? "仅聚合模式" : "需手动操作").font(.caption).foregroundStyle(.secondary).frame(
          width: 138)
      } else {
        HotKeyControl(hub: hub, id: rule.id)
      }
    }
  }
}
