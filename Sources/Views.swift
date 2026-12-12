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
                    model.focused == i ? Color.primary.opacity(0.09) : .clear,
                    in: RoundedRectangle(cornerRadius: 6)
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).help(item.name).accessibilityLabel(item.name).id(i)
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
  @AppStorage("hover") var hover = true
  @AppStorage("delay") var delay = 1.5
  @AppStorage("gap") var gap = 4.0
  @AppStorage("symbol") var symbol = "rectangle.compress.vertical"

  private let pages: [(String, String, Color)] = [
    ("通用设置", "slider.horizontal.3", .red), ("菜单栏布局", "rectangle.split.3x1", .orange),
    ("权限", "checkmark.shield.fill", .green), ("软件更新", "arrow.triangle.2.circlepath", .blue),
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
            .padding(.horizontal, 10).frame(height: 39)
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
      }.padding(.horizontal, 13).frame(width: 192).frame(maxHeight: .infinity).background(
        .thinMaterial)
      Divider()
      VStack(alignment: .leading, spacing: 16) {
        let page = pages[model.page]
        HStack(spacing: 10) {
          Tile(symbol: page.1, color: page.2)
          Text(page.0).font(.title2.bold())
          Spacer()
          if model.busy || model.moving { ProgressView().controlSize(.small) }
          if model.supported && model.state != .paused && model.page < 2 {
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
        default:
          UpdateView(service: model.updates, version: model.version + " (" + model.build + ")")
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 28).padding(.top, 34).padding(.bottom, 18).frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
      )
      .background(Color(nsColor: .windowBackgroundColor))
    }.frame(width: 820, height: 555)
  }
  @ViewBuilder var general: some View {
    Card {
      Toggle("登录时启动 BarFold", isOn: Binding(get: { model.login }, set: model.setLogin))
      Divider()
      HStack(spacing: 16) {
        ForEach([false, true], id: \.self) { regular in
          Button {
            normal = regular
            model.expand()
          } label: {
            HStack(alignment: .top, spacing: 9) {
              Image(systemName: normal == regular ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(normal == regular ? Color.accentColor : Color.secondary)
              VStack(alignment: .leading, spacing: 4) {
                Text(regular ? "普通模式" : "聚合模式").fontWeight(.medium)
                Text(regular ? "在原菜单栏内展开" : "在菜单栏下方显示浮条").font(.callout).foregroundStyle(.secondary)
              }
              Spacer()
            }.padding(12).background(
              Color.accentColor.opacity(normal == regular ? 0.10 : 0.025),
              in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 10).strokeBorder(
                normal == regular ? Color.accentColor : Color.secondary.opacity(0.2)))
          }.buttonStyle(.plain)
        }
      }
      if !normal && !model.ax {
        Button("启用辅助功能以使用聚合模式，当前可手动折叠 ›") { model.page = 2 }.buttonStyle(.link)
      }
      Divider()
      Toggle("鼠标在 BarFold 图标上停留 0.5 秒后展开", isOn: $hover)
      HStack {
        Text("移开后收起")
        Spacer()
        Slider(value: $delay, in: 0...5, step: 0.5).frame(width: 174)
        Text(String(format: "%.1f 秒", delay)).monospacedDigit().frame(width: 45)
      }
    }
    Card {
      HStack {
        Text("菜单栏图标")
        Spacer()
        Picker("", selection: $symbol) {
          ForEach(
            [
              "rectangle.compress.vertical", "chevron.down", "ellipsis", "square.stack.3d.up",
              "circle.grid.2x1",
            ], id: \.self
          ) { s in Image(systemName: s).tag(s) }
        }.labelsHidden().frame(width: 128).onChange(of: symbol) { model.updateSymbol() }
      }
      Divider()
      HStack {
        Text("浮条图标间距")
        Spacer()
        Picker("", selection: $gap) {
          Text("紧凑").tag(0.0)
          Text("标准").tag(4.0)
          Text("宽松").tag(10.0)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 190).disabled(normal)
      }
    }
    Text("按住 ⌘ 将图标拖到两个分隔标记之间，然后点“收起图标”。右键入口打开菜单。").font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
  @ViewBuilder var layout: some View {
    HStack(spacing: 7) {
      ForEach(
        [
          ("始终隐藏", "line.3.horizontal.decrease"), ("收纳", "line.vertical"),
          ("常驻", "rectangle.compress.vertical"),
        ], id: \.0
      ) { value in
        Text(value.0).frame(maxWidth: .infinity).padding(.vertical, 7).background(
          Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
        Image(systemName: value.1).foregroundStyle(.secondary)
      }
    }
    Text("按住 ⌘ 拖动系统图标到对应区域。收起时会按实际位置分组。").font(.callout).foregroundStyle(.secondary)
    if !model.ax {
      Card {
        Label("手动分组可用", systemImage: "hand.point.up.left")
        Text("允许辅助功能后可查看图标列表、调整分组和使用聚合浮条。").foregroundStyle(.secondary)
        Button("查看权限") { model.page = 2 }
      }
    } else {
      if model.layout.rules.isEmpty {
        ContentUnavailableView(
          "没有可识别的菜单栏图标", systemImage: "menubar.rectangle",
          description: Text("请展开全部并读取排列，或检查辅助功能权限。"))
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(model.layout.rules, id: \.id) { (rule: Rule) in
              let item = model.items.first { $0.id == rule.id }
              HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                if let item {
                  ItemIcon(item: item, image: model.images[item.id]).frame(width: 30).clipped()
                }
                Text(rule.name).lineLimit(1)
                if item == nil { Text("未运行").foregroundStyle(.secondary) }
                if item?.unique == false { Text("需手动操作").foregroundStyle(.secondary) }
                Spacer()
                if let item {
                  Picker(
                    "",
                    selection: Binding(
                      get: { rule.zone }, set: { zone in model.place(item, in: zone) })
                  ) {
                    ForEach(Zone.allCases) { zone in Text(zone.rawValue).tag(zone) }
                  }.labelsHidden().frame(width: 120).disabled(
                    !item.movable || model.state != .expanded || model.moving)
                } else {
                  Button("移除规则") {
                    model.layout.rules.removeAll { $0.id == rule.id }
                    model.save()
                  }
                }
              }.padding(.horizontal, 12).frame(height: 43).contentShape(Rectangle())
                .onDrag {
                  model.dragging = rule.id
                  return NSItemProvider(object: rule.id as NSString)
                }
                .onDrop(of: [UTType.plainText], isTargeted: nil) { _ in
                  guard let id = model.dragging else { return false }
                  model.dragging = nil
                  model.layout.reorder(id, before: rule.id)
                  model.save()
                  return true
                }
              Divider()
            }
          }
        }.background(.background, in: RoundedRectangle(cornerRadius: 10))
      }
      HStack {
        Button("读取排列") { model.editLayout() }.disabled(model.moving)
        Button("重置顺序") {
          model.layout = Layout()
          model.save()
          model.editLayout()
        }.disabled(model.moving)
        Spacer()
        Text("拖动行可排序浮条，切换分组会移动系统图标").font(.caption).foregroundStyle(.secondary)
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
      for i in 0...3 {
        page = i
        let view = NSHostingView(rootView: Preferences(model: self))
        view.frame = NSRect(x: 0, y: 0, width: 820, height: 555)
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
