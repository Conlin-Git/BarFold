import AppKit
import Combine
import Network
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

@MainActor
final class UpdateService: NSObject, ObservableObject, SPUUpdaterDelegate,
  @preconcurrency SPUStandardUserDriverDelegate
{
  private var controller: SPUStandardUpdaterController?
  private var bridge: FolderFeed?
  private var feed: String?
  private var observers = Set<AnyCancellable>()
  @Published var ready = false
  @Published var status = "准备检查更新"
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

  func start(_ source: URL? = nil) {
    ready = false
    feed = nil
    bridge = nil
    if let source {
      directory = source
    } else if let path = UserDefaults.standard.string(forKey: "updatesFolder") {
      directory = URL(fileURLWithPath: path)
    }
    do {
      if source == nil && UserDefaults.standard.string(forKey: "updatesFolder") == nil {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
      let server = try FolderFeed(directory)
      bridge = server
      server.start { [weak self, weak server] url in
        guard let self, let server, self.bridge === server else { return }
        guard let url else {
          self.fail("无法启动本机更新服务")
          return
        }
        self.feed = url
        if self.controller == nil {
          let c = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
          self.controller = c
          do { try c.updater.start() } catch {
            self.controller = nil
            self.fail(error.localizedDescription)
            return
          }
          self.automatic = c.updater.automaticallyChecksForUpdates
          self.last = c.updater.lastUpdateCheckDate
          c.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] value in
            guard let self else { return }
            self.ready = value && self.feed != nil
          }.store(in: &self.observers)
        }
        self.ready = self.controller?.updater.canCheckForUpdates ?? false
        self.status = self.hasFeed ? "已连接本地更新目录" : "请将收到的更新清单和安装包放入更新目录"
        if self.probe { self.controller?.updater.checkForUpdateInformation() }
      }
    } catch { fail(error.localizedDescription) }
  }
  private var hasFeed: Bool {
    FileManager.default.fileExists(atPath: directory.appendingPathComponent("appcast.xml").path)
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
      status = "请先结束正在进行的检查"
      return
    }
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.canChooseFiles = false
    picker.prompt = "选择更新目录"
    if picker.runModal() == .OK, let url = picker.url {
      guard FileManager.default.fileExists(atPath: url.appendingPathComponent("appcast.xml").path)
      else {
        status = "所选目录缺少 appcast.xml"
        return
      }
      UserDefaults.standard.set(url.path, forKey: "updatesFolder")
      ready = false
      available = nil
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
      status = "没有找到 appcast.xml，请选择含有更新文件的文件夹"
      return
    }
    status = "正在检查更新…"
    NSApp.activate()
    c.checkForUpdates(nil)
  }
  func feedURLString(for updater: SPUUpdater) -> String? { feed }
  var supportsGentleScheduledUpdateReminders: Bool { true }
  func standardUserDriverShouldHandleShowingScheduledUpdate(
    _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
  ) -> Bool { false }
  func standardUserDriverWillHandleShowingUpdate(
    _ handle: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
  ) {
    if !handle { available = update.displayVersionString }
  }
  func standardUserDriverWillFinishUpdateSession() { available = nil }
  func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) { readFeed = true }
  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    found = item.displayVersionString
    status = "发现新版本 " + item.displayVersionString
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
        guard let url = archiveURL, url.host == "127.0.0.1", url.scheme == "http",
          url.deletingLastPathComponent() == URL(string: feed ?? "")?.deletingLastPathComponent()
        else {
          fail("清单中的下载地址不属于本机目录")
          return
        }
        Task {
          do {
            let (data, response) = try await URLSession.shared.data(from: url)
            let expected = try Data(
              contentsOf: directory.appendingPathComponent(url.lastPathComponent))
            guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty, data == expected
            else {
              fail("归档数据不一致")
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
      fail(e?.description ?? "未验证更新源")
      return
    }
    if let e, !current {
      status = hasFeed ? e.localizedDescription : "未找到本地更新清单"
    } else if found == nil {
      status = "当前已是最新版本"
    } else {
      status = "已完成检查"
    }
    found = nil
    readFeed = false
  }
}
