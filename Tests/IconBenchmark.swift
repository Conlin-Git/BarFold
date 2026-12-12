import AppKit
import ApplicationServices
import Darwin

// Optional, read-only live test. Report counts and timings only, never save
// images, app identifiers, menu titles or the user's layout.
@main @MainActor struct IconBenchmark {
  static func main() async {
    guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
      let screen = NSScreen.screens.first else {
      print("跳过实测，需要已授予的辅助功能、屏幕录制权限和主屏。")
      exit(2)
    }
    let band = CGRect(x: 0, y: 0, width: screen.frame.width,
      height: max(NSStatusBar.system.thickness, screen.safeAreaInsets.top))
    let scale = screen.backingScaleFactor
    let discovery = Discovery()
    let count = CommandLine.arguments.contains("--stress") ? 42 : 7
    for n in 0..<count {
      let apps = ProcessInfoItem.running().filter { $0.bundle != "com.conlin.BarFold" }
      let started = ProcessInfo.processInfo.systemUptime
      let items = await discovery.scan(apps, y: band.midY)
      let scanned = ProcessInfo.processInfo.systemUptime
      let work = Task {
        await Snapshots.collect(items, scale: scale, visibleBand: band, discovery: discovery)
      }
      if n >= 32 {
        try? await Task.sleep(for: .milliseconds(10 * (n - 31)))
        work.cancel()
      }
      let images = await work.value
      let finished = ProcessInfo.processInfo.systemUptime
      var info = rusage_info_v4()
      let result = withUnsafeMutablePointer(to: &info) { raw in
        raw.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
          proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
      }
      let measurement = String(format: "AX %.1f ms, 取图 %.1f ms",
        (scanned - started) * 1000, (finished - scanned) * 1000)
      print(n + 1, n >= 32 ? "请求取消" : "采集", images.count, "/", items.count,
        measurement, result == 0 ? Int(info.ri_phys_footprint / 1024) : -1, "KiB")
      try? await Task.sleep(for: .milliseconds(n < 7 ? 180 : 50))
    }
  }
}
