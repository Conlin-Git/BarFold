import AppKit
import SwiftUI

// All measurements are in AppKit points. The content area is 600 points wide
// with 30-point margins, including the icon table and both tutorial tiles.
enum SettingsStyle {
  static func color(_ rgb: Int) -> Color {
    Color(
      .sRGB, red: Double((rgb >> 16) & 255) / 255,
      green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
  }
  static func surface(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? .black.opacity(0.11) : .white.opacity(0.87)
  }
  static let blue = color(0x007aff)
  static let check = color(0x1683ff)
  static func row(_ scheme: ColorScheme, pinned: Bool, selected: Bool) -> Color {
    if selected { return blue.opacity(scheme == .dark ? 0.85 : 0.35) }
    if pinned { return .primary.opacity(0.08) }
    return scheme == .dark ? color(0x446fa0).opacity(0.90) : blue.opacity(0.20)
  }
}

// A fixed palette keeps the same contrast when a different window sits behind
// preferences. The background is independent of screen capture permissions.
private struct SettingsBackdrop: View {
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    if scheme == .dark {
      ZStack {
        LinearGradient(
          stops: [
            .init(color: SettingsStyle.color(0x35383b), location: 0),
            .init(color: SettingsStyle.color(0x35393b), location: 0.75),
            .init(color: SettingsStyle.color(0x2b2d2e), location: 0.86),
            .init(color: SettingsStyle.color(0x2e3031), location: 1),
          ], startPoint: .top, endPoint: .bottom)
        glow(0x2c4460, x: 450, y: 66, width: 405, height: 530)
        glow(0x2e3b56, x: 102, y: 0, width: 180, height: 145)
        glow(0x2d405d, x: 115, y: 223, width: 335, height: 180)
        glow(0x2e4056, x: 803, y: 491, width: 210, height: 137)
      }.clipped()
    } else {
      LinearGradient(
        colors: [SettingsStyle.color(0xe6effa), SettingsStyle.color(0xf1f2f4)],
        startPoint: .top, endPoint: .bottom)
    }
  }
  private func glow(_ value: Int, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)
    -> some View
  {
    let c = SettingsStyle.color(value)
    return RadialGradient(
      colors: [c, c.opacity(0.88), c.opacity(0)], center: .center, startRadius: 0,
      endRadius: width / 2
    )
    .frame(width: width, height: width).scaleEffect(x: 1, y: height / width)
    .position(x: x, y: y)
  }
}

struct SettingsTile: View {
  let symbol: String
  let top: Color
  let bottom: Color
  var size: CGFloat = 20
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.22).fill(
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
      if symbol == "rocket" {
        Canvas { context, size in
          var path = Path()
          path.move(to: CGPoint(x: 2, y: 9))
          path.addLine(to: CGPoint(x: 6, y: 8))
          path.addQuadCurve(to: CGPoint(x: 16, y: 1), control: CGPoint(x: 10, y: 1))
          path.addQuadCurve(to: CGPoint(x: 10, y: 11), control: CGPoint(x: 16, y: 7))
          path.addLine(to: CGPoint(x: 9, y: 15))
          path.addLine(to: CGPoint(x: 7, y: 12))
          path.addLine(to: CGPoint(x: 5, y: 10))
          path.closeSubpath()
          path.addEllipse(in: CGRect(x: 10, y: 4, width: 2.5, height: 2.5))
          path.move(to: CGPoint(x: 4, y: 11))
          path.addLine(to: CGPoint(x: 6, y: 13))
          path.addLine(to: CGPoint(x: 2, y: 15))
          path.closeSubpath()
          context.fill(path, with: .color(.white), style: FillStyle(eoFill: true))
        }.frame(width: 17, height: 17)
      } else {
        Image(systemName: symbol).font(.system(size: size * 0.58, weight: .semibold))
          .foregroundStyle(.white)
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}
struct Card<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 14) { content }
      .padding(26).frame(maxWidth: .infinity, alignment: .leading)
      .background(SettingsStyle.surface(scheme), in: RoundedRectangle(cornerRadius: 15))
  }
}

private struct SettingsTitle: View {
  let label: String
  let tile: SettingsTile
  var body: some View {
    HStack(spacing: 10) {
      tile
      Text(label).font(.system(size: 14, weight: .semibold))
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct Preferences: View {
  @ObservedObject var model: Coordinator
  @Environment(\.colorScheme) private var scheme
  @AppStorage("normal") private var normal = false
  @State private var extras = false
  private let pages: [(id: Int, title: String, tile: SettingsTile)] = [
    (
      0, L("通用设置"),
      SettingsTile(
        symbol: "gearshape", top: SettingsStyle.color(0x26c7ff),
        bottom: SettingsStyle.color(0x007cff), size: 19)
    ),
    (
      1, L("菜单栏布局"),
      SettingsTile(
        symbol: "macwindow", top: SettingsStyle.color(0xffca13),
        bottom: SettingsStyle.color(0xff423d), size: 19)
    ),
    (5, L("配置与自动化"), SettingsTile(symbol: "wand.and.stars", top: .orange, bottom: .red)),
    (
      4, L("学习教程"),
      SettingsTile(
        symbol: "film.fill", top: Color(red: 1, green: 0.72, blue: 0.83),
        bottom: Color(red: 0.92, green: 0.36, blue: 0.81))
    ),
    (2, L("权限"), SettingsTile(symbol: "checkmark.shield.fill", top: .mint, bottom: .green)),
    (3, L("软件更新"), SettingsTile(symbol: "arrow.triangle.2.circlepath", top: .indigo, bottom: .purple)),
  ]
  var body: some View {
    ZStack {
      SettingsBackdrop().ignoresSafeArea()
      HStack(spacing: 0) {
        sidebar
        ZStack(alignment: .top) {
          pageContent.frame(width: 600, height: 660, alignment: .top)
          if model.supported {
            HStack(spacing: 0) {
              if model.busy || model.moving { ProgressView().controlSize(.small) }
              if !model.menuFeedback.isEmpty {
                Text(model.menuFeedback).font(.caption)
              }
              Spacer()
              if model.state != .paused && model.page < 2 && !model.aggregationPending {
                let open =
                  model.state == .floating || model.state == .normal || model.state == .interacting
                let expanded = model.state == .expanded
                toolbarButton(open ? L("隐藏") : L("显示"), symbol: open ? "eye.slash" : "eye") {
                  model.performToolbarAction(.preview)
                }
                .onGeometryChange(for: CGRect.self) {
                  $0.frame(in: .global)
                } action: {
                  model.previewButtonFrame = $0
                }
                .onDisappear { model.previewButtonFrame = .zero }
                .disabled(model.busy || model.moving)
                toolbarButton(
                  expanded ? L("收起图标") : L("展开全部"),
                  symbol: expanded ? "arrow.right.to.line" : "arrow.left.to.line"
                ) {
                  model.performToolbarAction(.toggleAll)
                }
                .disabled(model.busy || model.moving)
              }
              toolbarButton(L("更多设置"), symbol: "ellipsis.circle") { extras.toggle() }
                .popover(isPresented: $extras, arrowEdge: .bottom) { ExtraOptions(model: model) }
            }.frame(width: 612, height: 25).padding(.top, 10)
          }
          if !model.message.isEmpty && model.page != 3 {
            HStack {
              Text(model.message).font(.callout).lineLimit(2).fixedSize(
                horizontal: false, vertical: true)
              Button {
                model.message = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
              }.buttonStyle(.plain).accessibilityLabel("关闭提示")
            }.padding(8).frame(maxWidth: 408)
              .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9)).padding(.top, 3)
          }
        }.frame(width: 660, height: 660)
      }
    }.frame(width: 860, height: 660)
      .tint(SettingsStyle.blue).ignoresSafeArea()
  }
  private func toolbarButton(_ title: String, symbol: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: symbol).frame(width: 30, height: 25).contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(title).help(title)
  }
  private var sidebar: some View {
    VStack(spacing: 0) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 73, height: 73)
        .padding(.top, 89)
      Text("BarFold  \(model.version)").font(.system(size: 13, weight: .medium)).frame(height: 30)
      Text(model.managementStatus)
        .font(.system(size: 13, weight: .semibold)).frame(height: 38)
      Button(model.state == .paused ? "恢复管理" : "暂停管理") { model.pause() }
        .buttonStyle(SettingsAction()).disabled(!model.supported || model.moving)
      VStack(spacing: 5) {
        ForEach(pages, id: \.id) { page in
          let selected = page.id == model.page
          Button {
            if page.id == 1 {
              model.editLayout()
            } else {
              model.navigate(page.id)
            }
          } label: {
            HStack(spacing: 8) {
              page.tile.frame(width: 20, height: 20)
              Text(page.title).font(.system(size: 13, weight: .semibold))
              Spacer()
              if page.id == 2 && !model.ax { Image(systemName: "exclamationmark.circle") }
            }.padding(.leading, 16.5).padding(.trailing, 10).frame(width: 185, height: 29)
              .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.94))
              .background(
                selected ? SettingsStyle.blue : .clear, in: RoundedRectangle(cornerRadius: 8)
              )
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .disabled(model.moving)
        }
      }.padding(.top, 38.5)
      Spacer()
      Button("退出 BarFold") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(
        SettingsStyle.blue
      )
      .frame(height: 26).padding(.bottom, 20)
    }.frame(width: 200, height: 660)
      .background(
        scheme == .dark ? .black.opacity(0.115) : Color(white: 0.90).opacity(0.82),
        in: RoundedRectangle(cornerRadius: 15))
  }
  @ViewBuilder private var pageContent: some View {
    switch model.page {
    case 0: GeneralSettings(model: model)
    case 1:
      if model.ax {
        LayoutTable(model: model, hub: model.shortcuts, normal: normal)
          .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
          }
          .padding(.top, 55)
      } else {
        Card {
          Label("手动分组可用", systemImage: "hand.point.up.left")
          Text("按住 ⌘ 把图标拖到两个分隔标记之间。允许辅助功能后，可以在这里识别和分组。")
          Button("查看权限") { model.navigate(2) }
        }.padding(.top, 55)
      }
    case 4: LearningPage(model: model).padding(.top, 55)
    case 5: AutomationPage(model: model).padding(.top, 55)
    default:
      VStack(alignment: .leading, spacing: 15) {
        if let page = pages.first(where: { $0.id == model.page }) {
          SettingsTitle(label: page.title, tile: page.tile)
        }
        switch model.page {
        case 2: PermissionCards(model: model)
        default:
          UpdateView(service: model.updates, version: model.version + " (" + model.build + ")")
        }
      }.padding(.top, 54)
    }
  }
}

struct SettingsAction: ButtonStyle {
  @Environment(\.isEnabled) var enabled
  var width: CGFloat = 77
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 12, weight: .medium))
      .padding(.horizontal, 12).frame(minWidth: width, minHeight: 24)
      .foregroundStyle(.white).background(SettingsStyle.blue, in: RoundedRectangle(cornerRadius: 5))
      .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.48)
  }
}

private struct ExtraOptions: View {
  @ObservedObject var model: Coordinator
  @AppStorage("normalLeftMenu") private var leftMenu = false
  @AppStorage("showItemNames") private var showItemNames = true
  @AppStorage("keepStrip") private var keep = false
  @AppStorage("autoRehide") private var autoRehide = true
  @AppStorage("scrollReveal") private var scrollReveal = false
  @AppStorage("foldOnSwitch") private var foldOnSwitch = false
  @AppStorage("unreadBadges") private var unreadBadges = true
  @AppStorage("gap") private var gap = 4.0
  @AppStorage("stripColumns") private var columns = 0
  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      Text("更多设置").font(.headline)
      Toggle("布局中显示应用名称", isOn: $showItemNames)
      Toggle("普通模式左键点击图标显示菜单", isOn: $leftMenu)
        .onValueChange(of: leftMenu) { _ in model.updateSymbol() }
      Toggle("聚合模式工具条始终显示", isOn: Binding(get: { keep }, set: model.setPinned)).disabled(
        model.ordinary || !model.ax || model.moving || model.state == .paused)
      Toggle("操作图标后自动收起", isOn: $autoRehide)
        .disabled(model.ordinary)
        .help("关闭后，操作完图标请点击菜单栏中的 BarFold 入口手动收起。")
      Toggle("在菜单栏空白处滚动展开", isOn: $scrollReveal)
        .onValueChange(of: scrollReveal) { _ in model.schedulePointerCheck() }
        .help("在菜单栏空白处向下滚动展开图标，向上滚动收起。")
      Toggle("切换到其他应用时收起", isOn: $foldOnSwitch)
      Toggle("收起的应用有未读时提醒", isOn: $unreadBadges)
        .onValueChange(of: unreadBadges) { on in if on { model.startBadges() } else { model.stopBadges() } }
        .help("读取程序坞图标上的角标，在入口显示红点，在工具条上显示数字。只对出现在程序坞中的应用有效。")
      Picker("浮条图标间距", selection: $gap) {
        Text("紧凑").tag(0.0)
        Text("标准").tag(4.0)
        Text("宽松").tag(10.0)
      }.pickerStyle(.segmented).disabled(model.ordinary)
      Picker("工具条每行图标", selection: $columns) {
        Text("不换行").tag(0)
        ForEach([4, 6, 8, 10, 12], id: \.self) { Text(String($0)).tag($0) }
      }.disabled(model.ordinary)
      Divider()
      HStack {
        Text("显示或隐藏图标")
        Spacer()
        HotKeyControl(hub: model.shortcuts, id: "global")
      }
      HStack {
        Text("搜索图标")
        Spacer()
        HotKeyControl(hub: model.shortcuts, id: "search")
      }.disabled(model.ordinary).help("输入名称、拼音或首字母，直接打开图标的菜单。仅适用于聚合模式。")
      HStack {
        Text("静默模式")
        Spacer()
        HotKeyControl(hub: model.shortcuts, id: "quiet")
      }.help("演示或共享屏幕时收起全部图标，悬停、滚动和自动化都不会展开。")
      ShortcutNotice(hub: model.shortcuts)
      if model.page == 1 {
        HStack {
          Button("全部隐藏") { model.hideAll() }.disabled(model.hideCandidates.isEmpty)
          Button("重置顺序") {
            let before = model.layout
            model.layout.resetOrder(model.items)
            model.recordRows(L("重置顺序"), before: before)
            model.save()
          }
          .disabled(
            model.ordinary || model.state != .expanded || model.entryObstructed
              || model.items.isEmpty)
        }.disabled(model.moving || model.busy)
      } else {
        Button("刷新图标") { model.refreshIcons() }
          .disabled(
            model.moving || model.busy || model.state == .paused || model.entryObstructed
              || !model.ax)
      }
    }.frame(width: 300).padding(20)
  }
}

private struct PermissionCards: View {
  @ObservedObject var model: Coordinator
  @State private var topic: LearningTopic?
  var body: some View {
    ForEach([false, true], id: \.self) { screen in
      let granted = screen ? model.capture : model.ax
      Card {
        HStack {
          SettingsTile(
            symbol: screen ? "rectangle.inset.filled" : "accessibility", top: .cyan, bottom: .blue)
          Text(screen ? "屏幕与系统音频录制" : "辅助功能").font(.headline)
          Spacer()
          Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(granted ? .green : .secondary)
          Button(granted ? "已允许 · 查看" : "前往授权") { model.request(screen) }
        }
        Text(
          screen ? "用于获取菜单栏图标快照。快照只留在内存中，不录音。关闭权限后使用应用图标。" : "用于识别图标、打开菜单和调整排列。应用重启后，空闲时会尝试将错位的常驻图标拖回原区。"
        )
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !screen && !granted {
          Text("如果开关已打开但仍未生效，请在系统设置中移除旧条目，再添加“应用程序”中的 BarFold。")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    HStack {
      Text("如果系统提示重新打开，请退出后再次启动 BarFold。").font(.callout).foregroundStyle(.secondary)
      Button("权限设置教程") { topic = .permissions }.buttonStyle(.link)
      Spacer()
      Button("重新检查权限") { model.updatePermissions() }.buttonStyle(SettingsAction(width: 156))
    }
    .sheet(item: $topic) { LearningSheet(topic: $0, hub: model.shortcuts) }
  }
}

private struct SettingsRadios: NSViewRepresentable {
  let titles: [String]
  let spacing: CGFloat
  let selection: Int
  let select: (Int) -> Void
  @Environment(\.isEnabled) var enabled
  final class Group: NSView {
    var select: ((Int) -> Void)?
    @objc func pick(_ sender: NSButton) { select?(sender.tag) }
    override var isFlipped: Bool { true }
  }
  func makeNSView(context: Context) -> Group {
    let view = Group()
    view.select = select
    for (i, title) in titles.enumerated() {
      let button = NSButton(
        radioButtonWithTitle: localized(title), target: view, action: #selector(Group.pick))
      button.font = .systemFont(ofSize: 13, weight: .medium)
      button.tag = i
      button.isEnabled = enabled
      button.state = i == selection ? .on : .off
      button.refusesFirstResponder = true
      button.sizeToFit()
      button.frame.origin = CGPoint(x: 0, y: 10 + spacing * CGFloat(i) - button.frame.height / 2)
      view.addSubview(button)
    }
    return view
  }
  func updateNSView(_ view: Group, context: Context) {
    view.select = select
    for case let button as NSButton in view.subviews {
      button.isEnabled = enabled
      button.state = button.tag == selection ? .on : .off
    }
  }
  static func dismantleNSView(_ view: Group, coordinator: ()) {
    view.select = nil
  }
}

private struct GeneralSettings: View {
  @ObservedObject var model: Coordinator
  @AppStorage("normal") private var normal = false
  @AppStorage("trigger") private var trigger = BarTrigger.icon.rawValue
  @AppStorage("glassStrip") private var glass = false
  @AppStorage("delay") private var delay = 15.0
  @AppStorage("autoRehide") private var autoRehide = true
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(spacing: 0) {
      SettingsTitle(
        label: L("通用设置"), tile: SettingsTile(symbol: "rocket", top: .pink, bottom: .red, size: 22)
      )
      .padding(.leading, 2).padding(.bottom, 15)
      ZStack(alignment: .topLeading) {
        panel(210)
        Toggle("开机自启动", isOn: Binding(get: { model.login }, set: model.setLogin))
          .disabled(OtohaBridge.hosted)
          .toggleStyle(.checkbox).offset(x: 186, y: 30)
        caption("模式选择", y: 78)
        SettingsRadios(titles: ["聚合模式", "普通模式"], spacing: 31, selection: normal ? 1 : 0) { index in
          model.selectMode(normal: index == 1)
        }.frame(width: 340, height: 51).disabled(model.moving || !model.supported).offset(
          x: 186, y: 68
        )
        if model.aggregationPending && model.supported {
          Button("授权辅助功能") { model.request(false) }
            .buttonStyle(.borderedProminent).controlSize(.small).offset(x: 300, y: 66)
          hint("授权后自动启用聚合，当前保留原图标。", y: 91)
        } else {
          hint("*右键点击 BarFold 图标会显示菜单", y: 91)
        }
        hint("*光标进入系统菜单栏空白处停留 0.2 秒显示隐藏图标", y: 123)
        caption("菜单栏图标间隙", y: 165)
        spacingMenu.offset(x: 185, y: 154)
      }
      SettingsTitle(
        label: L("聚合模式专用功能"),
        tile: SettingsTile(symbol: "square.grid.2x2.fill", top: .mint, bottom: .blue, size: 21)
      )
      .padding(.top, 37.5).padding(.bottom, 13.5)
      ZStack(alignment: .topLeading) {
        panel(233)
        Group {
          caption("显示 BarFold 菜单栏方式", y: 36)
          SettingsRadios(
            titles: BarTrigger.allCases.map(\.rawValue), spacing: 24,
            selection: BarTrigger.allCases.firstIndex(where: { $0.rawValue == trigger }) ?? 0
          ) { index in
            trigger = BarTrigger.allCases[index].rawValue
            model.schedulePointerCheck()
          }.frame(width: 390, height: 68).offset(x: 184, y: 26)
          caption("自动隐藏延迟时间", y: 131)
          HStack(spacing: 10) {
            Slider(value: safeDelay, in: 2...60, step: 1).frame(width: 202).accessibilityLabel(
              "自动隐藏延迟时间")
            Text("\(Int(safeDelay.wrappedValue)) s").monospacedDigit()
          }.frame(height: 24).offset(x: 185, y: 119).disabled(!autoRehide)
          hint(
            autoRehide ? "*延迟设定时间后会自动隐藏菜单栏上的图标" : "*已关闭自动收起。操作完成后点击 BarFold 入口手动收起。",
            x: 185, y: 149)
          caption("BarFold 菜单栏图标", y: 193)
          Toggle("毛玻璃工具条", isOn: $glass).offset(x: 416, y: 184)
          iconMenu.offset(x: 185, y: 182)
          hint("透明背景的黑白图标随菜单栏变色，彩色图片保留原色。", x: 185, y: 218)
        }.disabled(normal || !model.supported).opacity(normal ? 0.71 : 1)
      }
      if model.aggregationPending && model.supported {
        Button("已授权仍未生效？查看权限设置 ›") { model.navigate(2) }
          .buttonStyle(.link).padding(.top, 12)
      }
    }.font(.system(size: 13, weight: .medium)).padding(.top, 53)
  }
  private var safeDelay: Binding<Double> {
    Binding(get: { Interaction.delay(delay) }, set: { delay = Interaction.delay($0) })
  }
  private func panel(_ height: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: 15).fill(SettingsStyle.surface(scheme)).frame(
      width: 600, height: height)
  }
  private func caption(_ label: String, y: CGFloat) -> some View {
    Text(L("\(localized(label))：")).frame(width: 183, height: 20, alignment: .trailing).offset(y: y - 10)
  }
  private func hint(_ text: String, x: CGFloat = 207, y: CGFloat) -> some View {
    Text(localized(text)).font(.system(size: 10)).foregroundStyle(.primary.opacity(0.8))
      .offset(x: x, y: y - 6).allowsHitTesting(false)
  }
  private var spacingMenu: some View {
    Menu {
      ForEach(IconSpacing.allCases) { option in
        Button {
          guard option != model.spacing, let window = model.window else { return }
          option.confirm(in: window) {
            model.spacing = option
            model.message = L("请注销后重新登录，使间隙更改完全生效。")
          }
        } label: {
          Label(localized(option.rawValue), systemImage: option == model.spacing ? "checkmark" : "macwindow")
        }
      }
    } label: {
      HStack(spacing: 8) {
        HStack(spacing: CGFloat(model.spacing.values?.first ?? 13)) {
          Image(systemName: "macwindow")
          Image(systemName: "photo.fill")
        }
        Text(localized(model.spacing.rawValue))
      }.settingsMenuLabel()
    }.menuStyle(.borderlessButton).menuIndicator(.hidden)
      .accessibilityLabel("菜单栏图标间隙").accessibilityValue(localized(model.spacing.rawValue))
      .disabled(!model.supported)
  }
  private static let iconNames = [
    "macwindow": L("窗口"), "ellipsis": L("省略号"), "circle.fill": L("圆点"),
    "capsule.lefthalf.filled": L("胶囊"), "cube": L("方块"), "leaf.fill": L("叶子"),
    "flame.fill": L("火焰"), "heart.fill": L("爱心"), "chevron.down": L("向下箭头"),
    "rectangle.compress.vertical": L("折叠"), "square.stack.3d.up": L("叠放"),
    "transparent": L("透明图标"), "custom": L("自定义图标"),
  ]
  private var iconMenu: some View {
    Menu {
      Picker("菜单栏图标", selection: Binding(get: { model.symbolName }, set: model.selectSymbol)) {
        ForEach(StatusIcon.symbols, id: \.self) { name in
          Label(Self.iconNames[name] ?? name, systemImage: name).tag(name)
        }
        Text("透明图标").tag("transparent")
        if model.symbolName == "custom" { Text("自定义图标").tag("custom") }
      }.pickerStyle(.inline).labelsHidden()
      Divider()
      Button("选择自定义图片…") { model.selectSymbol("custom") }
    } label: {
      Group {
        if model.symbolName == "transparent" {
          Text("透明图标")
        } else if let image = StatusIcon.image(model.symbolName) {
          Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 15)
            .foregroundStyle(SettingsStyle.blue)
        }
      }.settingsMenuLabel()
    }.menuStyle(.borderlessButton).menuIndicator(.hidden)
      .accessibilityLabel("BarFold 菜单栏图标")
      .accessibilityValue(Self.iconNames[model.symbolName] ?? model.symbolName)
  }
}

extension View {
  // The entire field must be inside the label. A borderless AppKit menu sizes
  // its hit area to the intrinsic title, even with a larger frame around it.
  fileprivate func settingsMenuLabel() -> some View {
    HStack(spacing: 0) {
      self
      Spacer()
      Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
        .accessibilityHidden(true)
    }
    .padding(.leading, 16).padding(.trailing, 9).frame(width: 202, height: 24)
    .background(.primary.opacity(0.135), in: RoundedRectangle(cornerRadius: 6))
    .contentShape(Rectangle())
  }
}
