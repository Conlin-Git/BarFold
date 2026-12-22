import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AutomationPage: View {
  @ObservedObject var model: Coordinator
  @State private var name = ""
  private var idle: Bool { model.supported && !model.moving && !model.busy && model.state != .paused }
  var body: some View {
    VStack(spacing: 14) {
      panel(height: 256) {
        HStack {
          Text("配置").font(.headline)
          Spacer()
          TextField("新配置名称", text: $name).frame(width: 150).onSubmit(save)
          Button("保存当前布局和设置", action: save).disabled(!idle)
        }
        if model.automation.profiles.isEmpty {
          empty(L("把当前的图标分组、顺序和显示设置存成一套配置，之后可以整套切换。"))
        } else {
          ScrollView {
            VStack(spacing: 4) {
              ForEach(model.automation.profiles) { ProfileRow(model: model, profile: $0, idle: idle) }
            }
          }
        }
        note(L("切换时会逐个移动分组不同的图标，请暂时不要移动鼠标。可在菜单栏布局页撤销。"))
      }
      panel(height: 256) {
        HStack {
          Text("自动化").font(.headline)
          Spacer()
          Menu("添加条件") {
            ForEach(Condition.fixed, id: \.self) { condition in
              Button(condition.title) { add(condition) }
            }
            Divider()
            Button("应用正在运行…", action: chooseApp)
          }.fixedSize()
        }
        if model.automation.rules.isEmpty {
          empty(L("例如连接外接显示器时保持展开收纳区，断开后自动收起。"))
        } else {
          ScrollView {
            VStack(spacing: 4) {
              ForEach(model.automation.rules) { RuleRow(model: model, rule: $0) }
            }
          }
        }
        if let status = model.automationStatus {
          note(status, color: SettingsStyle.blue)
        } else {
          note(L("保持展开不会移动图标，手动收起后等条件变化再恢复。需要移动图标的配置会先询问。"))
        }
      }
      HStack(spacing: 8) {
        Text("备份包含布局、配置、自动化、快捷键和显示设置。").font(.system(size: 11)).foregroundStyle(.secondary)
        Spacer()
        Button("备份…") { model.saveBackup() }
        Button("恢复…") { model.openBackup() }.disabled(!idle)
      }.frame(width: 564)
    }.font(.system(size: 13))
  }
  private func panel<Content: View>(height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
    PageCard(height: height, content: content)
  }
  private func empty(_ text: String) -> some View {
    Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  private func note(_ text: String, color: Color = .secondary) -> some View {
    Text(text).font(.system(size: 11)).foregroundStyle(color)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
  private func save() {
    guard idle else { return }
    model.saveProfile(name)
    name = ""
  }
  private func add(_ condition: Condition) {
    model.updateAutomation {
      $0.rules.append(.init(condition: condition, action: condition.usualAction))
    }
  }
  private func chooseApp() {
    guard let window = model.window else { return }
    let dialog = NSOpenPanel()
    dialog.allowedContentTypes = [.applicationBundle]
    dialog.directoryURL = URL(fileURLWithPath: "/Applications")
    dialog.prompt = L("选择")
    dialog.beginSheetModal(for: window) { result in
      guard result == .OK, let url = dialog.url else { return }
      guard let bundle = Bundle(url: url)?.bundleIdentifier else {
        model.message = L("无法识别这个应用。")
        return
      }
      add(.app(bundle: bundle, name: FileManager.default.displayName(atPath: url.path)))
    }
  }
}

private struct PageCard<Content: View>: View {
  let height: CGFloat
  @ViewBuilder var content: Content
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    VStack(alignment: .leading, spacing: 10) { content }
      .padding(18).frame(width: 600, height: height, alignment: .top)
      .background(SettingsStyle.surface(scheme), in: RoundedRectangle(cornerRadius: 15))
  }
}

private struct ProfileRow: View {
  @ObservedObject var model: Coordinator
  let profile: Profile
  let idle: Bool
  @State private var draft = ""
  private var active: Bool { model.automation.active == profile.id }
  private var moves: [(name: String, zone: Zone)] { model.moveList(profile) }
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: active ? "checkmark.circle.fill" : "circle")
        .foregroundStyle(active ? SettingsStyle.blue : .secondary)
        .accessibilityLabel(active ? "当前配置" : "未使用")
      TextField("名称", text: $draft).textFieldStyle(.plain).frame(maxWidth: .infinity)
        .onSubmit(rename)
        .onAppear { draft = profile.name }
        .onValueChange(of: profile.name) { draft = $0 }
      if !moves.isEmpty {
        Text("\(moves.count) 个待移动").font(.system(size: 11)).foregroundStyle(.secondary)
          .help(Coordinator.summary(moves, limit: 12))
      }
      HotKeyControl(hub: model.shortcuts, id: profile.shortcutID)
      Button("切换") { model.applyProfile(profile.id) }.disabled(!idle)
        .help(moves.isEmpty ? L("切换时不需要移动图标") : Coordinator.summary(moves, limit: 12))
      Button("更新") { model.replaceProfile(profile.id) }.disabled(!idle)
        .help("用当前的布局和设置覆盖这个配置")
      Button { model.removeProfile(profile.id) } label: { Image(systemName: "trash") }
        .buttonStyle(.plain).help("删除配置").accessibilityLabel("删除“\(profile.name)”")
    }.padding(.horizontal, 10).frame(height: 32)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
  }
  private func rename() {
    guard draft != profile.name else { return }
    model.updateAutomation { value in
      guard let index = value.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
      value.profiles[index].name = ""
      value.profiles[index].name = value.freeName(draft)
    }
    if let saved = model.automation.profiles.first(where: { $0.id == profile.id }) { draft = saved.name }
  }
}

private struct RuleRow: View {
  @ObservedObject var model: Coordinator
  let rule: AutomationRule
  var body: some View {
    HStack(spacing: 8) {
      Toggle("启用", isOn: Binding(get: { rule.enabled }, set: { value in change { $0.enabled = value } }))
        .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(L("启用：") + rule.condition.title)
      Circle().fill(active ? Color.green : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
        .help(active ? L("当前满足") : L("当前不满足"))
        .accessibilityLabel(active ? L("当前满足") : L("当前不满足"))
      condition.frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "arrow.right").foregroundStyle(.secondary)
      Picker("动作", selection: Binding(get: { rule.action }, set: { value in change { $0.action = value } })) {
        Text("保持展开收纳区").tag(AutomationRule.Action.keepOpen)
        Text("进入静默模式").tag(AutomationRule.Action.quiet)
        ForEach(model.automation.profiles) { profile in
          Text("切换到“\(profile.name)”").tag(AutomationRule.Action.profile(profile.id))
        }
      }.labelsHidden().frame(width: 210)
      Button {
        model.updateAutomation { $0.rules.removeAll { $0.id == rule.id } }
      } label: { Image(systemName: "trash") }
        .buttonStyle(.plain).help("删除条件").accessibilityLabel(L("删除：") + rule.condition.title)
    }.padding(.horizontal, 10).frame(height: 32)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
  }
  private var active: Bool { model.activeRules.contains(rule.id) }
  @ViewBuilder private var condition: some View {
    switch rule.condition {
    case .charge(let level):
      Picker(
        L("电量"),
        selection: Binding(
          get: { level }, set: { value in change { $0.condition = .charge(below: value) } })
      ) {
        ForEach(Condition.levels, id: \.self) { Text(Condition.charge(below: $0).title).tag($0) }
      }.labelsHidden().fixedSize()
    case .time(let range):
      HStack(spacing: 4) {
        Picker(L("日期"), selection: time(range, \.workdays)) {
          Text("工作日").tag(true)
          Text("每天").tag(false)
        }.labelsHidden().fixedSize()
        clock(L("开始时间"), time(range, \.start))
        Text("–")
        clock(L("结束时间"), time(range, \.end))
      }
    default: Text(rule.condition.title).lineLimit(1)
    }
  }
  private func time<Value>(_ range: TimeRange, _ path: WritableKeyPath<TimeRange, Value>)
    -> Binding<Value>
  {
    Binding(
      get: { range[keyPath: path] },
      set: { value in
        var next = range
        next[keyPath: path] = value
        change { $0.condition = .time(next) }
      })
  }
  private func clock(_ label: String, _ minutes: Binding<Int>) -> some View {
    let calendar = Calendar.current, day = calendar.startOfDay(for: Date())
    let date = Binding<Date>(
      get: { calendar.date(byAdding: .minute, value: minutes.wrappedValue, to: day) ?? day },
      set: {
        let parts = calendar.dateComponents([.hour, .minute], from: $0)
        minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
      })
    return DatePicker(label, selection: date, displayedComponents: .hourAndMinute)
      .labelsHidden().datePickerStyle(.field).fixedSize()
  }
  private func change(_ edit: (inout AutomationRule) -> Void) {
    model.updateAutomation { value in
      guard let index = value.rules.firstIndex(where: { $0.id == rule.id }) else { return }
      edit(&value.rules[index])
    }
  }
}
