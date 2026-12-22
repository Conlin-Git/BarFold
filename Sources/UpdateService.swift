import AppKit
import Combine
import Network
import os
@preconcurrency import Sparkle

// Sparkle requires HTTP(S) enclosure URLs. Bind only to this Mac, on a random
// port and under an unguessable path. No directory listings or arbitrary paths.
final class FolderFeed: Sendable {
  let folder: URL
  let token = UUID().uuidString
  private let queue = DispatchQueue(label: "com.conlin.BarFold.update")
  private let server: NWListener
  init(_ folder: URL) throws {
    self.folder = folder.resolvingSymlinksInPath()
    let options = NWParameters.tcp
    options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    server = try NWListener(using: options)
  }
  func start(_ completed: @escaping @MainActor @Sendable (String?) -> Void) {
    server.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        guard let port = self.server.port else { return }
        let url = "http://127.0.0.1:\(port)/\(self.token)/appcast.xml"
        Task { @MainActor in completed(url) }
      case .failed: Task { @MainActor in completed(nil) }
      default: break
      }
    }
    server.newConnectionHandler = { [weak self] conn in
      guard let self else {
        conn.cancel()
        return
      }
      conn.start(queue: self.queue)
      self.receive(conn, Data())
      self.queue.asyncAfter(deadline: .now() + 60) { [weak conn] in conn?.cancel() }
    }
    server.start(queue: queue)
  }
  deinit { server.cancel() }
  private func receive(_ conn: NWConnection, _ prior: Data) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
      [weak self] data, _, done, error in
      guard let self, let data, error == nil else {
        conn.cancel()
        return
      }
      let buffer = prior + data
      guard buffer.count <= 16384 else {
        conn.cancel()
        return
      }
      if buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
        if done { conn.cancel() } else { self.receive(conn, buffer) }
        return
      }
      let parts = String(decoding: buffer.prefix { $0 != 13 && $0 != 10 }, as: UTF8.self).split(
        separator: " ")
      guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD",
        let path = parts[1].split(separator: "?").first, path.hasPrefix("/" + self.token + "/")
      else {
        conn.cancel()
        return
      }
      let filename = String(path.dropFirst(self.token.count + 2))
      let xml = filename == "appcast.xml"
      let file = self.openFile(filename)
      let status = file == nil ? "404 Not Found" : "200 OK"
      let type = xml ? "application/xml" : "application/octet-stream"
      let response = Data(
        "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(file?.size ?? 0)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
          .utf8)
      let body = parts[0] == "GET" ? file : nil
      conn.send(content: response, completion: .contentProcessed { error in
        guard error == nil, let body else { conn.cancel(); return }
        Self.sendNext(conn, file: body.handle, remaining: body.size)
      })
    }
  }
  // Size and stream the same open file, even if an update package is replaced
  // during a request. HEAD requests never read the archive into memory.
  private func openFile(_ name: String) -> (handle: FileHandle, size: Int)? {
    let xml = name == "appcast.xml"
    guard xml || name.range(
      of: #"^BarFold-[0-9]+(\.[0-9]+){1,3}(-from-[0-9]+(\.[0-9]+){1,3})?\.(zip|delta)$"#,
      options: .regularExpression) != nil else { return nil }
    let url = folder.appendingPathComponent(name)
    guard url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
      == folder.standardizedFileURL.path else { return nil }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size >= 0, info.st_size < (xml ? 1_048_576 : 67_108_864)
    else { return nil }
    return (handle, Int(info.st_size))
  }
  private static func sendNext(_ conn: NWConnection, file: FileHandle, remaining: Int) {
    guard remaining > 0,
      let chunk = try? file.read(upToCount: min(remaining, 128 * 1024)), !chunk.isEmpty
    else { conn.cancel(); return }
    let rest = remaining - chunk.count
    conn.send(content: chunk, completion: .contentProcessed { error in
      guard error == nil, rest > 0 else { conn.cancel(); return }
      sendNext(conn, file: file, remaining: rest)
    })
  }
}

enum UpdateSource: String {
  case github, local

  static func selected(_ saved: String?, directoryOverride: URL?) -> Self {
    if directoryOverride != nil { return .local }
    return saved.flatMap(Self.init(rawValue:)) ?? .github
  }

  static func githubFeed(_ value: String?) -> URL? {
    guard let value, let url = URL(string: value), url.scheme == "https", url.host == "github.com",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
      url.pathComponents.count == 7,
      url.pathComponents.suffix(4) == ["releases", "latest", "download", "appcast.xml"]
    else { return nil }
    return url
  }

  func accepts(_ archive: URL?, from feed: URL?) -> Bool {
    guard let archive, let feed, archive.user == nil, archive.password == nil else { return false }
    switch self {
    case .local:
      return archive.host == "127.0.0.1" && archive.scheme == "http"
        && archive.deletingLastPathComponent() == feed.deletingLastPathComponent()
    case .github:
      return archive.scheme == "https" && archive.host == "github.com" && archive.port == nil
        && archive.pathComponents.prefix(4) == feed.pathComponents.prefix(4)
        && archive.pathComponents.count == 7
        && (archive.pathComponents[4] == "download"
          || archive.pathComponents[4...5] == ["latest", "download"])
        && ["zip", "delta"].contains(archive.pathExtension)
    }
  }
}

@MainActor
final class UpdateService: NSObject, ObservableObject, SPUUpdaterDelegate,
  @preconcurrency SPUStandardUserDriverDelegate
{
  private var controller: SPUStandardUpdaterController?
  private var bridge: FolderFeed?
  private var feed: URL?
  private var pathCheck: Task<Void, Never>?
  private var observers = Set<AnyCancellable>()
  @Published private(set) var source = UpdateSource.github
  @Published private(set) var inSession = false
  @Published var ready = false
  @Published var status = L("准备检查更新")
  @Published var available: String?
  @Published var last: Date?
  @Published var automatic = false
  @Published var directory = URL.applicationSupportDirectory.appendingPathComponent(
    "BarFold/Updates")
  var prepare: (() -> Void)?
  var probe = false
  private var archiveURL: URL?
  private var found: String?
  private var readFeed = false

  func start(_ directoryOverride: URL? = nil) {
    guard controller?.updater.sessionInProgress != true else { return }
    pathCheck?.cancel()
    pathCheck = nil
    ready = false
    feed = nil
    bridge = nil
    found = nil
    readFeed = false
    available = nil
    source = UpdateSource.selected(
      UserDefaults.standard.string(forKey: "updateSource"), directoryOverride: directoryOverride)
    if source == .github {
      let configured = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
      guard let url = UpdateSource.githubFeed(configured) else {
        fail(L("此版本未配置 GitHub 更新地址，可切换到本地目录。"))
        return
      }
      connect(url)
      return
    }
    status = L("正在准备本地更新目录…")
    if let directoryOverride {
      directory = directoryOverride
    } else if let path = UserDefaults.standard.string(forKey: "updatesFolder") {
      directory = URL(fileURLWithPath: path)
    }
    do {
      if directoryOverride == nil && UserDefaults.standard.string(forKey: "updatesFolder") == nil {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
      let server = try FolderFeed(directory)
      bridge = server
      server.start { [weak self, weak server] url in
        guard let self, let server, self.bridge === server else { return }
        guard let url, let endpoint = URL(string: url) else {
          self.fail(L("无法启动本机更新服务"))
          return
        }
        self.connect(endpoint)
      }
    } catch { fail(error.localizedDescription) }
  }
  private func connect(_ url: URL) {
    feed = url
    if let controller {
      controller.updater.resetUpdateCycleAfterShortDelay()
    } else {
      let c = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
      do { try c.updater.start() } catch {
        fail(error.localizedDescription)
        return
      }
      controller = c
      automatic = c.updater.automaticallyChecksForUpdates
      last = c.updater.lastUpdateCheckDate
      c.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] value in
        guard let self else { return }
        self.ready = value && self.feed != nil && self.pathCheck == nil
      }.store(in: &observers)
      c.updater.publisher(for: \.sessionInProgress).sink { [weak self] value in
        self?.inSession = value
      }.store(in: &observers)
    }
    ready = controller?.updater.canCheckForUpdates ?? false
    if source == .github {
      status = L("可从 GitHub Releases 检查更新")
    } else {
      status = hasFeed ? L("已连接本地更新目录") : L("请将收到的更新清单和安装包放入更新目录")
    }
    if probe { controller?.updater.checkForUpdateInformation() }
  }
  private var hasFeed: Bool {
    feed != nil && (source == .github
      || FileManager.default.fileExists(atPath: directory.appendingPathComponent("appcast.xml").path))
  }
  func setSource(_ next: UpdateSource) {
    guard source != next, controller?.updater.sessionInProgress != true else { return }
    UserDefaults.standard.set(next.rawValue, forKey: "updateSource")
    start()
  }
  private func fail(_ message: String) {
    status = message
    ready = false
    feed = nil
    if probe {
      print("ERROR", message)
      exit(2)
    }
  }
  func choose() {
    guard controller?.updater.sessionInProgress != true else {
      status = L("请先结束正在进行的检查")
      return
    }
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.canChooseFiles = false
    picker.prompt = L("选择更新目录")
    if picker.runModal() == .OK, let url = picker.url {
      guard FileManager.default.fileExists(atPath: url.appendingPathComponent("appcast.xml").path)
      else {
        status = L("所选目录缺少 appcast.xml")
        return
      }
      guard controller?.updater.sessionInProgress != true else { return }
      UserDefaults.standard.set(url.path, forKey: "updatesFolder")
      start(url)
    }
  }
  func setAutomatic(_ value: Bool) {
    controller?.updater.automaticallyChecksForUpdates = value
    automatic = controller?.updater.automaticallyChecksForUpdates ?? false
  }
  func check() {
    guard let c = controller, ready else { return }
    guard hasFeed else {
      status = L("没有找到 appcast.xml，请选择含有更新文件的文件夹")
      return
    }
    status = L("正在检查更新…")
    if source == .local || c.updater.sessionInProgress {
      c.checkForUpdates(nil)
      return
    }
    // A manual check while offline should stay in the settings page. Scheduled
    // checks and reminders are handled by Sparkle without activating the app.
    ready = false
    pathCheck = Task { [weak self] in
      guard let path = await Self.firstPath(), let self, !Task.isCancelled,
        self.source == .github
      else { return }
      self.pathCheck = nil
      self.ready = c.updater.canCheckForUpdates
      guard path.status != .unsatisfied else {
        self.status = L("未连接网络，请联网后重试，或选择本地更新目录。")
        return
      }
      if self.ready { c.checkForUpdates(nil) }
    }
  }
  // NWPathMonitor is an AsyncSequence only on macOS 14 and later.
  private static func firstPath() async -> NWPath? {
    let monitor = NWPathMonitor()
    defer { monitor.cancel() }
    if #available(macOS 14, *) {
      for await path in monitor { return path }
      return nil
    }
    let resumed = OSAllocatedUnfairLock(initialState: false)
    return await withCheckedContinuation { continuation in
      monitor.pathUpdateHandler = { path in
        guard resumed.withLock({ done in
          defer { done = true }
          return !done
        }) else { return }
        continuation.resume(returning: path)
      }
      monitor.start(queue: .main)
    }
  }
  func feedURLString(for updater: SPUUpdater) -> String? { feed?.absoluteString }
  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
    // Returning nil from the feed delegate would otherwise allow a fallback
    // to the bundled GitHub URL while the local listener is starting.
    guard hasFeed else { throw CocoaError(.fileReadNoSuchFile) }
  }
  func updater(
    _ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck
  ) throws {
    guard source.accepts(item.fileURL?.absoluteURL, from: feed) else {
      throw NSError(domain: "BarFold.Updates", code: 1,
        userInfo: [NSLocalizedDescriptionKey: L("安装包地址与当前更新来源不符。")])
    }
  }
  var supportsGentleScheduledUpdateReminders: Bool { true }
  func standardUserDriverShouldHandleShowingScheduledUpdate(
    _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
  ) -> Bool { true }
  func standardUserDriverWillHandleShowingUpdate(
    _ handle: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
  ) {
    available = update.displayVersionString
  }
  func standardUserDriverWillFinishUpdateSession() { available = nil }
  func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) { readFeed = true }
  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    found = item.displayVersionString
    status = L("发现新版本 ") + item.displayVersionString
    if probe { archiveURL = item.fileURL?.absoluteURL }
  }
  func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { prepare?() }
  func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?
  ) {
    last = updater.lastUpdateCheckDate
    let e = error as NSError?
    let current =
      readFeed
      && (e == nil
        || (e?.domain == SUSparkleErrorDomain && e?.code == Int(SUError.noUpdateError.rawValue)))
    if probe {
      if let found, readFeed {
        guard let url = archiveURL, UpdateSource.local.accepts(url, from: feed)
        else {
          fail(L("清单中的下载地址不属于本机目录"))
          return
        }
        Task {
          do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let expected = try Data(
              contentsOf: directory.appendingPathComponent(url.lastPathComponent))
            guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty, data == expected
            else {
              fail(L("归档数据不一致"))
              return
            }
            print("ENCLOSURE", url.lastPathComponent, data.count)
            print("UPDATE", found)
            exit(0)
          } catch { fail(error.localizedDescription) }
        }
        return
      }
      if current {
        print("CURRENT")
        exit(0)
      }
      fail(e?.description ?? L("未验证更新源"))
      return
    }
    if let e, !current {
      status = hasFeed ? e.localizedDescription : L("未找到本地更新清单")
    } else if found == nil {
      status = L("当前已是最新版本")
    } else {
      status = L("已完成检查")
    }
    found = nil
    readFeed = false
  }
}
