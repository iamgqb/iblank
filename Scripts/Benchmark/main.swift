import AppKit
import CryptoKit

// 在独立进程内构造输入，避免把位图生成与 PNG 编码缓存计入预览内存。
let fixtures = URL(fileURLWithPath: CommandLine.arguments[2])
if CommandLine.arguments[1] == "--prepare-images" {
    for i in 0...1 {
        try autoreleasepool {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4096, pixelsHigh: 2304,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            memset(bitmap.bitmapData!, i == 0 ? 100 : 240, bitmap.bytesPerRow * bitmap.pixelsHigh)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: fixtures.appendingPathComponent("\(i).png"))
        }
    }
    exit(0)
}

// 独立编译，运行时不注册热键，不读取通用剪贴板、真实历史和用户偏好。
let started = ProcessInfo.processInfo.systemUptime
func time() -> Double { ProcessInfo.processInfo.systemUptime }
func usage() -> rusage_info_v4 {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    precondition(result == 0)
    return info
}
func footprint() -> Double { Double(usage().ri_phys_footprint) / 1e6 }
func percentile(_ series: [Double]) -> Double { series.sorted()[Int(ceil(0.95 * Double(series.count))) - 1] }
func log(_ format: String, _ args: CVarArg...) {
    print(String(format: format, arguments: args))
    fflush(stdout)
}
func delay(_ seconds: Double, _ action: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: action)
}

final class Bench: NSObject, NSApplicationDelegate {
    let board = NSPasteboard.withUniqueName()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "app.iblank.benchmark.\(UUID())"
    lazy var defaults = UserDefaults(suiteName: suite)!
    lazy var prefs = Preferences(defaults: defaults)
    let index = ApplicationIndex()
    lazy var history = HistoryService(prefs: prefs, board: board, openStore: { [folder] in
        try HistoryStore(path: folder.appendingPathComponent("sample.sqlite").path, key: SymmetricKey(size: .bits256))
    })
    lazy var launcher = Launcher(index: index, prefs: prefs, history: history)
    var times = [Double]()
    let duration = Double(CommandLine.arguments.dropFirst().first ?? "300") ?? 300

    func applicationDidFinishLaunching(_ notification: Notification) {
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        prefs.historyEnabled = true
        _ = launcher
        if CommandLine.arguments[1] == "--images" {
            images()
            return
        }
        let update = index.onUpdate
        index.onUpdate = { [weak self] in
            update?()
            log("索引更新时间 %.1f ms，%d 款应用", (time() - started) * 1000, self?.index.entries.count ?? 0)
        }
        index.start()
        history.start()
        log("初始化到启动服务 %.1f ms", (time() - started) * 1000)
        delay(3) {
            precondition(self.history.recording && !self.index.entries.isEmpty)
            let start = time()
            let base = usage()
            log("静置开始 %.2f MB", footprint())
            delay(self.duration) {
                let dt = time() - start
                let end = usage()
                let cpu = (end.ri_user_time + end.ri_system_time) - (base.ri_user_time + base.ri_system_time)
                log("静置 %.1f s，结束 %.2f MB，CPU %.4f%%，空闲唤醒 %llu", dt, footprint(),
                    Double(cpu) * 1e-7 / dt, end.ri_pkg_idle_wkups - base.ri_pkg_idle_wkups)
                self.openPanel(warmUp: true)
            }
        }
    }

    func openPanel(warmUp: Bool) {
        let start = time()
        launcher.toggle()
        func observe() {
            if !launcher.isReadyForInput && time() - start < 0.5 { delay(0.001, observe); return }
            guard launcher.isReadyForInput else {
                log("无法确认第一响应者")
                launcher.hide()
                search()
                return
            }
            let elapsed = (time() - start) * 1000
            if warmUp { log("首次可输入 %.2f ms", elapsed) } else { times.append(elapsed) }
            launcher.hide()
            if times.count < 30 {
                delay(0.03) { self.openPanel(warmUp: false) }
            } else {
                log("预热后 30 次可输入 P95 %.2f ms", percentile(times))
                search()
            }
        }
        observe()
    }

    func search() {
        var samples = [Double]()
        var hits = 0
        for _ in 0..<30 {
            for query in ["终端", "zd", "zhongd", "zhongduan", "terminal", "a", "code", "cb"] {
                let start = time()
                hits += LaunchResult.search(index.entries, query: query, aliases: prefs.aliases).count
                samples.append((time() - start) * 1000)
            }
        }
        log("240 次搜索 P95 %.3f ms，共 %d 个匹配", percentile(samples), hits)
        sample(interval: 0.10)
    }

    func sample(interval: Double) {
        var step = 0
        let tag = UUID().uuidString
        let start = usage()
        func next() {
            if step == 20 {
                delay(0.7) {
                    self.history.perform({ try $0.list(query: tag, days: 7).count }) { result in
                        log("间隔 %.2f 秒，记录 %d/20，空闲唤醒 %llu", interval, (try? result.get()) ?? -1,
                            usage().ri_pkg_idle_wkups - start.ri_pkg_idle_wkups)
                        if interval < 0.4 { self.sample(interval: 0.5) } else { self.images() }
                    }
                }
                return
            }
            board.clearContents()
            board.setString(tag + String(step), forType: .string)
            step += 1
            delay(interval, next)
        }
        next()
    }

    func images() {
        let before = footprint()
        var peak = before
        let preview = HistoryPreview(frame: NSRect(x: 0, y: 0, width: 425, height: 410))
        history.perform({ store in
            try (0...1).map { i in
                let data = try Data(contentsOf: fixtures.appendingPathComponent("\(i).png"))
                let item = ClipboardItem(kind: .image, parts: [[NSPasteboard.PasteboardType.png.rawValue: data]])
                return try store.record(item, at: Date())
            }
        }) { result in
            let ids = try! result.get()
            func update(_ n: Int) {
                self.history.perform({ store in
                    PreviewContent(item: try store.load(id: ids[n % 2], days: 7))
                }) { result in
                    let content = try! result.get()
                    precondition(content.image?.width == 1100)
                    preview.show(content)
                    preview.layoutSubtreeIfNeeded()
                    peak = max(peak, footprint())
                    if n == 19 {
                        preview.show(nil)
                        self.finish(before: before, peak: peak)
                    } else { delay(0.04) { update(n + 1) } }
                }
            }
            update(0)
        }
    }

    func finish(before: Double, peak: Double) {
        delay(3) {
            log("20 次 4096×2304 合成图预览，开始 %.2f MB，采样峰值 %.2f MB，结束 %.2f MB",
                before, peak, footprint())
            self.history.stop()
            self.board.releaseGlobally()
            self.defaults.removePersistentDomain(forName: self.suite)
            try? FileManager.default.removeItem(at: self.folder)
            NSApp.terminate(nil)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let bench = Bench()
app.delegate = bench
app.run()
