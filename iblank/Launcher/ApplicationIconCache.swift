import AppKit

/// 由主线程请求和分发结果。只在串行队列里读取应用包图标并生成显示所需的小图。
final class ApplicationIconCache {
    static let shared = ApplicationIconCache()
    private let queue = DispatchQueue(label: "app.iblank.icons", qos: .userInitiated)
    private let cache: NSCache<NSURL, NSImage>
    private var waiting: [URL: [(NSImage) -> Void]] = [:]
    private var delivering: [URL: NSImage] = [:]
    private let render: (URL) -> CGImage?
    private static let side = 26

    init(cache: NSCache<NSURL, NSImage> = NSCache(),
         render: @escaping (URL) -> CGImage? = ApplicationIconCache.thumbnail) {
        self.cache = cache
        self.render = render
        cache.countLimit = 128
    }

    func load(_ url: URL, completion: @escaping (NSImage) -> Void) {
        if let image = delivering[url] ?? cache.object(forKey: url as NSURL) {
            completion(image)
            return
        }
        waiting[url, default: []].append(completion)
        guard waiting[url]?.count == 1 else { return }

        queue.async { [weak self, render] in
            let pixels = autoreleasepool { render(url) }
            DispatchQueue.main.async {
                guard let self, let callbacks = self.waiting.removeValue(forKey: url), let pixels else { return }
                let icon = NSImage(cgImage: pixels, size: NSSize(width: Self.side, height: Self.side))
                // 在回调期间保留图标。即使系统已清理缓存，同步重用行也能直接取到同一张图。
                self.delivering[url] = icon
                defer { self.delivering[url] = nil }
                self.cache.setObject(icon, forKey: url as NSURL)
                callbacks.forEach { $0(icon) }
            }
        }
    }

    private static func thumbnail(_ url: URL) -> CGImage? {
        let pixels = side * 2
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: 2, y: 2)
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }
}
