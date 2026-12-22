import AppKit
import IOKit.ps

struct AutomationRule: Codable, Identifiable, Equatable {
  enum Action: Codable, Hashable {
    case keepOpen, quiet
    case profile(UUID)
  }
  var id = UUID()
  var condition: Condition
  var action: Action
  var enabled = true
}

extension Automation {
  // Holding the bar open follows the condition. Switching a profile happens only
  // when a condition becomes true, so a manual choice stays until then.
  func evaluate(_ context: ConditionContext, seen: [String: Bool])
    -> (hold: Condition?, quiet: Condition?, profile: UUID?, seen: [String: Bool])
  {
    var next = [String: Bool]()
    var hold: Condition?, quiet: Condition?
    var profile: UUID?
    for rule in rules where rule.enabled {
      let holds = rule.condition.holds(in: context)
      next[rule.id.uuidString] = holds
      switch rule.action {
      case .keepOpen: if holds { hold = hold ?? rule.condition }
      case .quiet: if holds { quiet = quiet ?? rule.condition }
      case .profile(let id):
        if holds, seen[rule.id.uuidString] == false, profile == nil, id != active,
          profiles.contains(where: { $0.id == id })
        {
          profile = id
        }
      }
    }
    return (hold, quiet, profile, next)
  }
}

extension Coordinator {
  // Says why the bar looks the way it does, when a condition is the cause.
  var automationStatus: String? {
    if quiet { return quietReason.map { L("静默模式：\($0.title)") } }
    guard let holdReason, state != .paused else { return nil }
    if heldOpen { return L("保持展开：\(holdReason.title)") }
    return holdDismissed ? L("已手动收起，条件变化后恢复展开：\(holdReason.title)") : nil
  }
  func watchPower() {
    guard powerSource == nil else { return }
    let source = IOPSNotificationCreateRunLoopSource(
      { context in
        guard let context else { return }
        let owner = Unmanaged<Coordinator>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { owner.evaluateAutomation() }
      }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
    guard let source else { return }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    powerSource = source
  }
  func stopPower() {
    guard let source = powerSource else { return }
    CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
    powerSource = nil
  }
  // Cameras, tunnels and the clock send no notification that is worth relying on.
  // Look only while a rule needs it, and judge the rules when an answer changes.
  func scheduleConditionPoll() {
    let interval = automation.rules.filter(\.enabled).compactMap(\.condition.pollInterval).min()
    guard let interval, !screenLocked, state != .paused else {
      conditionTimer?.invalidate()
      conditionTimer = nil
      pollJob?.cancel()
      pollJob = nil
      return
    }
    guard conditionTimer?.timeInterval != interval else { return }
    conditionTimer?.invalidate()
    conditionTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.samplePoll() }
    }
    conditionTimer?.tolerance = interval / 5
  }
  // Core Audio asks another process about every recording app, which can take a while.
  // Keep that off the main thread. A change is read once more when it is judged.
  func samplePoll() {
    guard pollJob == nil else { return }
    guard sensors.contains(.microphone) else {
      pollConditions()
      return
    }
    pollJob = Task { [weak self] in
      guard let read = self?.readMicrophone else { return }
      let microphone = await read()
      guard let self, !Task.isCancelled else { return }
      pollJob = nil
      pollConditions(microphone: microphone)
    }
  }
  private var sensors: Set<ConditionContext.Sensor> {
    Set(automation.rules.filter(\.enabled).compactMap(\.condition.sensor))
  }
  func pollConditions(microphone: Bool? = nil) {
    let now = readContext(microphone: microphone)
    let active = Set(automation.rules.filter { $0.enabled && $0.condition.holds(in: now) }.map(\.id))
    if active != activeRules { evaluateAutomation() }
  }
  // Muting in a call can stop the recording for a moment. A device counts as in
  // use until it has been idle for a while.
  func readContext(microphone: Bool? = nil) -> ConditionContext {
    let sensors = sensors
    var now = context(microphone == nil ? sensors : sensors.subtracting([.microphone]))
    if let microphone { now.microphone = microphone }
    let time = ProcessInfo.processInfo.systemUptime
    if now.camera { cameraSeen = time }
    if now.microphone { microphoneSeen = time }
    if sensors.contains(.camera), let seen = cameraSeen { now.camera = time - seen < mediaGrace }
    if sensors.contains(.microphone), let seen = microphoneSeen {
      now.microphone = time - seen < mediaGrace
    }
    return now
  }
  // Displays, power and launches arrive in bursts. Judge them once they settle.
  func evaluateAutomation() {
    automationJob?.cancel()
    scheduleConditionPoll()
    judging = !automation.rules.isEmpty || holdWanted || quietWanted
    guard judging else { return }
    automationJob = Task { [weak self] in
      guard let delay = self?.automationDelay else { return }
      try? await Task.sleep(for: delay)
      guard let self, !Task.isCancelled, !screenLocked else { return }
      let seen = defaults.dictionary(forKey: "automationSeen") as? [String: Bool] ?? [:]
      let now = readContext()
      let result = automation.evaluate(now, seen: seen)
      let active = Set(automation.rules.filter { $0.enabled && $0.condition.holds(in: now) }.map(\.id))
      if active != activeRules { activeRules = active }
      if holdReason != result.hold { holdReason = result.hold }
      if quietReason != result.quiet { quietReason = result.quiet }
      if (result.quiet != nil) != quietWanted {
        quietWanted = result.quiet != nil
        setQuiet(quietWanted)
      }
      if (result.hold != nil) != holdWanted {
        holdWanted = result.hold != nil
        holdDismissed = false
      }
      judging = false
      if holdWanted { openHeld() } else if heldOpen { collapse() }
      let resumed = resumedFromPause
      resumedFromPause = false
      // A switch that is due while presenting is offered afterwards.
      guard !quiet else { return }
      if result.seen != seen { defaults.set(result.seen, forKey: "automationSeen") }
      // One that came due while paused is not.
      if let profile = result.profile, !resumed { proposeProfile(profile) }
    }
  }
  // Keep the folded section in the menu bar itself. No icon is dragged for this.
  func openHeld() {
    // Unplugging a display folds the bar first. Opening it on the old answer
    // would only make it flash, and the judgement opens it when it still holds.
    guard holdWanted, !judging, !quiet, !holdDismissed, !heldOpen, holdResumeAt == nil, supported, expandedBounds != nil,
      state == .closed || (state == .floating && persistent), !moving, !busy, !menuOpen,
      !layoutSession, !screenLocked, !entryObstructed, !aggregationPending else { return }
    cancelJobs()
    heldOpen = true
    state = .normal
    updateSymbol()
    widen(a)
    narrow(b)
    verifyEntry()
  }
  // While presenting, only a click on the entry or a shortcut opens the bar.
  // Hovering, scrolling, the locked strip, conditions and notices wait.
  func setQuiet(_ on: Bool) {
    guard on != quiet, supported else { return }
    if on {
      closeSearch()
      promptPanel?.orderOut(nil)
      if state != .closed && state != .paused && !layoutSession { collapse(force: true) }
      quiet = true
    } else {
      quiet = false
      if persistent && state == .closed { reveal(hover: true) }
      if holdWanted { openHeld() }
      evaluateAutomation()
    }
    schedulePointerCheck()
    if quiet { stopBadges() } else { startBadges() }
    updateSymbol()
  }
  // Folding by hand wins until the condition changes.
  func dismissHold() {
    if heldOpen {
      holdDismissed = true
      objectWillChange.send()
    }
  }
  func toggleHold() {
    guard holdWanted else { return }
    if heldOpen {
      dismissHold()
      collapse()
    } else {
      holdDismissed = false
      openHeld()
    }
  }
  func abandonHold() {
    holdDismissed = true
    presentHint(self)(L("菜单栏空间不足，无法保持展开，已收起图标。"))
    closeMarkers()
  }
  // A pinned app that starts again can land in the always-hidden section, and it
  // is only looked for behind the fold. Fold until it is back in place.
  func suspendHold() {
    guard heldOpen else { return }
    let deadline = ProcessInfo.processInfo.systemUptime + 45
    holdResumeAt = deadline
    closeMarkers()
    holdJob?.cancel()
    holdJob = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self, !Task.isCancelled else { return }
        let waiting = restoringPin || !pendingPins.isEmpty
          || pendingApps.values.contains { !$0.pins.isEmpty }
        if waiting && ProcessInfo.processInfo.systemUptime < deadline { continue }
        holdJob = nil
        holdResumeAt = nil
        openHeld()
        return
      }
    }
  }
}
