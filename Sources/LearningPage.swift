import SwiftUI

enum LearningTopic: String, Identifiable {
  case basics = "操作教程"
  case faq = "常见问题"
  case permissions = "权限设置教程"
  var id: Self { self }
}

// A local preview, independent of the user's mode, layout and real status items.
private struct LayoutDemo: View {
  enum Stage: String, CaseIterable {
    case layout = "分组"
    case normal = "普通展开"
    case strip = "聚合浮条"
  }
  @State private var stage = Stage.layout
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 5) {
      HStack {
        Text("菜单栏演示").font(.headline)
        Spacer()
        Picker("预览方式", selection: $stage) {
          ForEach(Stage.allCases, id: \.self) { Text(localized($0.rawValue)).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 270)
      }
      VStack(spacing: 3) {
        HStack(spacing: 12) {
          if stage == .layout {
            Label("始终隐藏", systemImage: "music.note")
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
          }
          if stage != .strip { folded }
          if stage == .layout { Image(systemName: "minus").foregroundStyle(.secondary) }
          Image(systemName: stage == .normal ? "chevron.right" : "macwindow")
            .accessibilityLabel("BarFold 入口")
          Label("常驻", systemImage: "wifi")
        }
        .frame(maxWidth: .infinity, minHeight: 25)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        Group {
          if stage == .strip {
            HStack(spacing: 12) {
              folded
              Image(systemName: "lock.fill")
              Image(systemName: "gearshape")
            }.padding(.horizontal, 12).frame(height: 24)
              .background(SettingsStyle.blue.opacity(0.22), in: Capsule())
          } else {
            Text(stage == .layout ? "切换上方选项预览，实际布局保持不变。" : "只展开收纳区，左侧的音乐图标仍然隐藏。")
              .foregroundStyle(.secondary)
          }
        }.frame(height: 24)
      }.font(.callout).animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: stage)
    }
  }
  private var folded: some View {
    HStack(spacing: 8) {
      Label("收纳", systemImage: "envelope.fill")
      Image(systemName: "cloud.fill")
    }.foregroundStyle(.tint)
  }
}

struct LearningSheet: View {
  let topic: LearningTopic
  let hub: ShortcutHub
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(localized(topic.rawValue)).font(.title2.bold())
      switch topic {
      case .basics:
        LayoutDemo()
        instruction(L("如何分组？"), L("打开菜单栏布局，按住 ⌘ 把原图标拖到两个标记之间。左标记以左为始终隐藏区，右标记以右为常驻区。离开布局页后自动收起。"))
        instruction(
          L("如何展开？"),
          L("普通模式下，在菜单栏空白处停留 0.2 秒显示图标。移出后保留 0.2 秒，再开始收起。聚合模式下，点击入口或用选定的空白处触发方式显示工具条。点击外部收起，锁定后保持显示。"))
        instruction(
          L("如何排序和操作？"), L("普通模式可拖动同组图标调整系统顺序，聚合模式可单独调整工具条顺序。左键或右键打开原应用菜单，也能用方向键选择，回车确认，Esc 收起未锁定的工具条。"))
        instruction(L("如何使用快捷键？"), L("按下含 ⌘、⌥ 或 ⌃ 的组合键。Esc 取消，Delete 清除。每个收纳项可在聚合布局中单独设置。"))
        HStack {
          Text("显示或隐藏图标")
          Spacer()
          HotKeyControl(hub: hub, id: "global")
        }
        ShortcutNotice(hub: hub)
      case .faq:
        instruction(L("为什么图标没有收起？"), L("先确认入口可见、管理未暂停。进入菜单栏布局，确认图标在收纳区，离开布局页后再试。"))
        instruction(L("为什么无法移动图标？"), L("系统保留项目和不能唯一识别的图标需要手动处理。请在主屏操作，确认已允许辅助功能。"))
        instruction(L("为什么图标还显示旧状态？"), L("系统可能无法更新已折叠的窗口。允许屏幕录制后，在菜单栏布局中右键图标，选择“更新此图标”。"))
        instruction(
          L("操作完图标后如何收起？"),
          L("聚合模式会在菜单关闭后按设定的延迟收起图标。若在“更多设置”关闭了“操作图标后自动收起”，或应用没有报告菜单状态，点 BarFold 入口可手动收起。"))
        instruction(
          L("怎样快速打开某个图标？"),
          L("聚合模式下右键入口选择“搜索图标…”，或在“更多设置”录制快捷键。输入名称、拼音或首字母，回车打开菜单。用快捷键打开工具条后，也可以直接按图标上的数字。"))
        instruction(
          L("演示时怎样避免图标弹出？"),
          L("右键入口打开“静默模式”。悬停、滚动和自动化都不会展开图标，点击入口和快捷键仍然可用。"))
        instruction(L("透明图标如何恢复？"), L("重新打开 BarFold，进入通用设置。在聚合模式的菜单栏图标下拉框中选择可见图标。"))
      case .permissions:
        instruction(
          L("1. 允许显示菜单栏入口"),
          Coordinator.entryAdvice(L("在系统设置中打开“菜单栏”，确保 BarFold 的显示开关已打开。")))
        instruction(
          L("2. 启用辅助功能"), L("在 BarFold 的权限页点击辅助功能旁的“前往授权”。在系统设置中打开 BarFold 的开关。聚合模式会保留原图标，授权生效后自动识别分组。普通模式可手动分组。"))
        instruction(L("3. 选择是否启用屏幕录制"), L("需要菜单栏图标的实时外观时，在权限页打开“屏幕与系统音频录制”，允许 BarFold 访问。未授权时将尽量使用应用图标。"))
        instruction(L("4. 重新检查"), L("按系统提示重新打开 BarFold，返回权限页点击“重新检查权限”。进入菜单栏布局并点击“刷新图标”。"))
      }
      HStack {
        Spacer()
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(26).frame(width: 500)
  }
  private func instruction(_ heading: String, _ description: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(heading).font(.headline)
      Text(description).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct LearningPage: View {
  let model: Coordinator
  @State private var topic: LearningTopic?
  var body: some View {
    VStack(spacing: 30) {
      tile(.basics)
      tile(.faq)
    }.sheet(item: $topic) { LearningSheet(topic: $0, hub: model.shortcuts) }
  }
  private func tile(_ choice: LearningTopic) -> some View {
    let label = localized(choice.rawValue)
    return Button {
      topic = choice
    } label: {
      ZStack {
        Canvas { ctx, size in
          let bounds = CGRect(origin: .zero, size: size)
          let palette: [Color] =
            choice == .basics
            ? [
              Color(red: 0.52, green: 0.72, blue: 0.94), Color(red: 1, green: 0.92, blue: 0.71),
              .cyan, .blue, .indigo,
            ]
            : [
              Color(red: 0.40, green: 0.77, blue: 0.93), Color(red: 0.19, green: 0.57, blue: 0.84),
            ]
          ctx.fill(
            Path(bounds),
            with: .linearGradient(
              Gradient(colors: palette), startPoint: .zero,
              endPoint: CGPoint(x: choice == .basics ? 170 : 75, y: 270)))
          if choice == .basics {
            for i in 0..<3 {
              let offset = CGFloat(i) * 60
              var arc = Path()
              arc.move(to: CGPoint(x: -50, y: 120 + offset))
              arc.addCurve(
                to: CGPoint(x: 690, y: -40 + offset), control1: CGPoint(x: 240, y: 350 + offset),
                control2: CGPoint(x: 330, y: -100 + offset))
              arc.addLine(to: CGPoint(x: 690, y: 300))
              arc.addLine(to: CGPoint(x: -50, y: 300))
              arc.closeSubpath()
              ctx.fill(
                arc,
                with: .linearGradient(
                  Gradient(colors: [
                    .white.opacity(0.9), .cyan, .blue, Color(red: 0.02, green: 0.20, blue: 0.64),
                    .cyan,
                  ]), startPoint: CGPoint(x: 260, y: offset),
                  endPoint: CGPoint(x: 370, y: 260 + offset)))
              ctx.stroke(arc, with: .color(.white.opacity(0.45)), lineWidth: 1)
            }
          } else {
            ctx.translateBy(x: 100, y: 245)
            for _ in 0..<48 {
              ctx.stroke(
                Path(ellipseIn: CGRect(x: -135, y: -185, width: 270, height: 140)),
                with: .color(.white.opacity(0.13)), lineWidth: 0.85)
              ctx.rotate(by: .degrees(7.5))
            }
          }
        }.accessibilityHidden(true)
        Text(label).font(.system(size: 27, weight: .light))
        Image(systemName: "rectangle.portrait.and.arrow.right").font(.system(size: 21))
          .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 30)
      }.foregroundStyle(.white).frame(width: 600, height: 260).clipShape(
        RoundedRectangle(cornerRadius: 20)
      )
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(label)
  }
}
