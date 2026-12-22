import AppKit
import CoreAudio
import CoreMediaIO
import IOKit.ps

// Minutes after midnight. An end before the start means the next morning.
struct TimeRange: Codable, Hashable {
  var start = 9 * 60, end = 18 * 60
  var workdays = true

  func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let now = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    let overnight = end <= start
    let inside = overnight ? now >= start || now < end : now >= start && now < end
    guard inside, workdays else { return inside }
    // The hours after midnight belong to the evening before.
    let day = overnight && now < end ? calendar.date(byAdding: .day, value: -1, to: date) ?? date : date
    return !calendar.isDateInWeekend(day)
  }
  static func text(_ minutes: Int) -> String {
    String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60)
  }
}

// What is true about this Mac right now. Nothing here needs a permission.
struct ConditionContext: Equatable {
  enum Sensor { case camera, microphone, vpn }
  var external = false
  var mirrored = false
  var adapter = true
  var charge: Int?
  var apps = Set<String>()
  var camera = false, microphone = false, vpn = false
  var date = Date()

  @MainActor static func current(_ sensors: Set<Sensor>) -> Self {
    var result = Self()
    let displays = NSScreen.screens.map {
      $0.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }
    result.external = displays.contains { CGDisplayIsBuiltin($0) == 0 }
    result.mirrored = displays.contains { CGDisplayIsInMirrorSet($0) != 0 }
    if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
      if let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
        result.adapter = source as String == kIOPMACPowerKey
      }
      let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
      for source in sources {
        guard
          let fields = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
            as? [String: Any],
          fields[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
          let level = fields[kIOPSCurrentCapacityKey] as? Int,
          let full = fields[kIOPSMaxCapacityKey] as? Int, full > 0
        else { continue }
        result.charge = level * 100 / full
      }
    }
    result.apps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    if sensors.contains(.camera) { result.camera = MediaUse.camera() }
    if sensors.contains(.microphone) { result.microphone = MediaUse.microphone() }
    if sensors.contains(.vpn) { result.vpn = Tunnel.active() }
    return result
  }
}

// Asks whether a device is running, without opening it. macOS shows no prompt
// and no recording indicator for this.
enum MediaUse {
  private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope)
    -> AudioObjectPropertyAddress
  {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }
  private static func objects(
    _ owner: AudioObjectID, _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> [AudioObjectID]? {
    var address = address(selector, scope), size: UInt32 = 0
    guard AudioObjectHasProperty(owner, &address),
      AudioObjectGetPropertyDataSize(owner, &address, 0, nil, &size) == noErr else { return nil }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard !list.isEmpty else { return [] }
    guard AudioObjectGetPropertyData(owner, &address, 0, nil, &size, &list) == noErr else { return nil }
    return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
  }
  private static func flag(_ owner: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
    var address = address(selector, kAudioObjectPropertyScopeGlobal)
    var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(owner, &address, 0, nil, &size, &value) == noErr && value != 0
  }
  private static func bundle(_ process: AudioObjectID) -> String {
    var address = address(kAudioProcessPropertyBundleID, kAudioObjectPropertyScopeGlobal)
    var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return "" }
    return value?.takeRetainedValue() as String? ?? ""
  }
  // "Hey Siri" listens all the time and is not a meeting.
  static func countsAsMeeting(_ bundle: String) -> Bool {
    let name = bundle.lowercased()
    return !["com.apple.corespeech", "com.apple.siri", "com.apple.voicetrigger"].contains {
      name.hasPrefix($0)
    }
  }
  static func microphone() -> Bool {
    let system = AudioObjectID(kAudioObjectSystemObject)
    if let processes = objects(system, kAudioHardwarePropertyProcessObjectList) {
      return processes.contains {
        flag($0, kAudioProcessPropertyIsRunningInput) && countsAsMeeting(bundle($0))
      }
    }
    // macOS 13 only tells that a device is running. A headset also runs for
    // music, so count devices that can do nothing but record.
    return (objects(system, kAudioHardwarePropertyDevices) ?? []).contains { device in
      objects(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)?.isEmpty == false
        && objects(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)?.isEmpty != false
        && flag(device, kAudioDevicePropertyDeviceIsRunningSomewhere)
    }
  }
  static func sampleMicrophone() async -> Bool {
    await withCheckedContinuation { done in
      DispatchQueue.global(qos: .utility).async { done.resume(returning: microphone()) }
    }
  }
  static func camera() -> Bool {
    var address = CMIOObjectPropertyAddress(
      mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
      mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
      mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    let system = CMIOObjectID(kCMIOObjectSystemObject)
    var size: UInt32 = 0, used: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
      return false
    }
    var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
    guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else {
      return false
    }
    address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
    address.mScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard)
    address.mElement = CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
    return devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size).contains { device in
      var value: UInt32 = 0
      return CMIOObjectGetPropertyData(
        device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr
        && value != 0
    }
  }
}

// macOS keeps idle utun interfaces without an IPv4 address. A VPN or a proxy in
// tunnel mode assigns one.
enum Tunnel {
  static func isTunnel(_ name: String) -> Bool {
    ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains { prefix in
      name.hasPrefix(prefix) && name.dropFirst(prefix.count).allSatisfy(\.isNumber)
    }
  }
  static func active() -> Bool {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return false }
    defer { freeifaddrs(first) }
    var next = first
    while let entry = next?.pointee {
      next = entry.ifa_next
      let flags = Int32(bitPattern: entry.ifa_flags)
      if entry.ifa_addr?.pointee.sa_family == UInt8(AF_INET), flags & (IFF_UP | IFF_RUNNING) == IFF_UP | IFF_RUNNING,
        isTunnel(String(cString: entry.ifa_name)) { return true }
    }
    return false
  }
}

enum Condition: Codable, Hashable {
  case external, builtIn, mirrored, camera, microphone, adapter, battery, vpn
  case charge(below: Int)
  case time(TimeRange)
  case app(bundle: String, name: String)
  static let fixed: [Self] = [
    .external, .builtIn, .mirrored, .camera, .microphone, .adapter, .battery, .charge(below: 20), .vpn,
    .time(TimeRange()),
  ]
  static let levels = [10, 20, 30, 50]

  var sensor: ConditionContext.Sensor? {
    switch self {
    case .camera: return .camera
    case .microphone: return .microphone
    case .vpn: return .vpn
    default: return nil
    }
  }
  // Everything else announces its changes. Nil means there is no need to look.
  var pollInterval: TimeInterval? {
    switch self {
    case .camera, .microphone: return 3
    case .vpn: return 10
    case .time: return 20
    default: return nil
    }
  }
  // Presenting and meetings are what quiet mode is for.
  var usualAction: AutomationRule.Action {
    switch self {
    case .mirrored, .camera, .microphone: return .quiet
    default: return .keepOpen
    }
  }
  func holds(in context: ConditionContext) -> Bool {
    switch self {
    case .external: return context.external
    case .builtIn: return !context.external
    case .mirrored: return context.mirrored
    case .camera: return context.camera
    case .microphone: return context.microphone
    case .adapter: return context.adapter
    case .battery: return !context.adapter
    case .vpn: return context.vpn
    case .charge(let level): return !context.adapter && context.charge.map { $0 <= level } == true
    case .time(let range): return range.contains(context.date)
    case .app(let bundle, _): return context.apps.contains(bundle)
    }
  }
  var title: String {
    switch self {
    case .external: return L("已连接外接显示器")
    case .builtIn: return L("仅使用内建显示器")
    case .mirrored: return L("正在镜像显示器")
    case .camera: return L("摄像头正在使用")
    case .microphone: return L("麦克风正在使用")
    case .adapter: return L("使用电源适配器")
    case .battery: return L("使用电池")
    case .vpn: return L("已连接 VPN")
    case .charge(let level): return L("电池电量不高于 \(level)%")
    case .time(let range):
      let span = TimeRange.text(range.start) + "–" + TimeRange.text(range.end)
      return range.workdays ? L("工作日 \(span)") : L("每天 \(span)")
    case .app(_, let name): return L("“\(name)”正在运行")
    }
  }
}
