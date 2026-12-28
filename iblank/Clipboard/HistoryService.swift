import AppKit
import ImageIO

/// 只有前台使用者确认启用后才轮询通用剪贴板。启动和唤醒均以当前计数为基线。
final class HistoryService {
    private let board: NSPasteboard
    private let prefs: Preferences
    private let worker = DispatchQueue(label: "app.iblank.history", qos: .utility)
    private let openStore: () throws -> HistoryStore
    private let access: (NSPasteboard) -> NSPasteboard.AccessBehavior
    // 只在 worker 中访问。
    private var store: HistoryStore?

    private var timer: Timer?
    private var cleanup: Timer?
    private var fastUntil: TimeInterval?
    private var lastCount: Int
    private var readBlocked = false
    private(set) var recording = false
    private(set) var problem: String?
    var onChange: (() -> Void)?
    var onStatus: (() -> Void)?

    init(prefs: Preferences, board: NSPasteboard = .general,
         access: @escaping (NSPasteboard) -> NSPasteboard.AccessBehavior = { $0.accessBehavior },
         openStore: @escaping () throws -> HistoryStore = HistoryStore.local) {
        self.board = board
        self.prefs = prefs
        self.openStore = openStore
        self.access = access
        lastCount = board.changeCount
    }

    func perform<T>(_ task: @escaping (HistoryStore) throws -> T,
                    then completion: @escaping (Result<T, Error>) -> Void) {
        worker.async { [self] in
            let result: Result<T, Error> = autoreleasepool {
                Result {
                    if store == nil { store = try openStore() }
                    guard let store else { throw ClipError.storage }
                    return try task(store)
                }
            }
            DispatchQueue.main.async { autoreleasepool { completion(result) } }
        }
    }

    func start() {
        stop()
        lastCount = board.changeCount
        readBlocked = false
        problem = nil
        let days = prefs.days
        perform({ try $0.clean(days: days) }) { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result { self.fail(error); return }
            self.recording = true
            self.monitor()
            if self.recording { self.onStatus?() }
            self.onChange?()
        }
    }

    private func monitor() {
        cleanup?.invalidate()
        if access(board) == .alwaysDeny {
            fail(ClipError.accessDenied)
        } else {
            poll(fast: false)
        }
        let clean = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.purge() }
        clean.tolerance = 5
        RunLoop.main.add(clean, forMode: .common)
        cleanup = clean
    }

    private func poll(fast: Bool) {
        timer?.invalidate()
        let next = Timer(timeInterval: fast ? 0.065 : 0.3, repeats: true) { [weak self] _ in
            self?.sample()
        }
        next.tolerance = fast ? 0.006 : 0.04
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    func sample() {
        guard recording, !readBlocked else { return }
        let count = board.changeCount
        guard count != lastCount else {
            if let end = fastUntil, ProcessInfo.processInfo.systemUptime >= end {
                fastUntil = nil
                poll(fast: false)
            }
            return
        }
        if access(board) == .alwaysDeny {
            fail(ClipError.accessDenied)
            return
        }
        // 连续复制时缩短采样间隔，最后一次变化 1.5 秒后恢复空闲频率。
        if fastUntil == nil { poll(fast: true) }
        fastUntil = ProcessInfo.processInfo.systemUptime + 1.5
        lastCount = count
        let date = Date()
        guard let item = ClipboardItem.read(from: board) else {
            if access(board) == .ask || access(board) == .alwaysDeny {
                fail(ClipError.accessDenied)
            }
            return
        }
        guard board.changeCount == count else { return }
        record(item, at: date)
    }

    private func record(_ item: ClipboardItem, at date: Date) {
        perform({ try $0.record(item, at: date) }) { [weak self] result in
            switch result {
            case .success: self?.onChange?()
            case .failure(let error): self?.fail(error)
            }
        }
    }

    func write(_ item: ClipboardItem) throws {
        if recording { sample() }
        lastCount = try item.write(to: board)
    }

    // 计算结果和译文都是新复制的纯文本。主动写入一次，避免轮询重复采集。
    func copyResult(_ result: String) throws {
        let item = ClipboardItem(kind: .text, parts: [[NSPasteboard.PasteboardType.string.rawValue: Data(result.utf8)]])
        try write(item)
        if recording { record(item, at: Date()) }
    }

    func wake() {
        lastCount = board.changeCount
        purge()
    }

    func purge() {
        let days = prefs.days
        perform({ try $0.clean(days: days) }) { [weak self] result in
            switch result {
            case .success(let count):
                if count > 0 { self?.onChange?() }
            case .failure(let error):
                self?.fail(error)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        cleanup?.invalidate()
        fastUntil = nil
        recording = false
    }

    private func fail(_ error: Error) {
        problem = (error as? ClipError)?.localizedDescription ?? ClipError.storage.localizedDescription
        readBlocked = true
        recording = false
        timer?.invalidate()
        onStatus?()
    }

    deinit { stop() }
}

struct PreviewContent {
    let kind: ClipKind
    let display: String
    let image: CGImage?
    let color: NSColor?

    init(item: ClipboardItem) {
        kind = item.kind
        if let data = item.imageData,
           let source = ClipboardItem.source(data) {
            image = ClipboardItem.scaled(source, maxPixels: 1100)
        } else { image = nil }
        color = kind == .color ? item.color : nil
        switch kind {
        case .color: display = item.colorName
        case .image: display = image == nil ? "暂时无法预览这张图片" : ""
        case .files:
            display = item.files.map { url in
                FileManager.default.fileExists(atPath: url.path) ? url.path : url.path + "（文件已失效）"
            }.joined(separator: "\n\n")
        default: display = item.text
        }
    }
}
