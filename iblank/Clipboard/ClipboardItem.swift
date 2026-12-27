import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum ClipKind: String, Codable {
    case text = "文本", image = "图片", files = "文件", link = "链接", email = "邮箱", color = "颜色"

    var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .files: return "doc.on.doc"
        case .link: return "link"
        case .email: return "envelope"
        case .color: return "paintpalette"
        }
    }
}

struct ClipLabel: Codable {
    let title: String
    let search: String
    let thumbnail: Data?
}

struct ClipSummary: Identifiable {
    let id: Data
    let kind: ClipKind
    let title: String
    let copied: Date
    let thumbnail: Data?
}

enum ClipError: LocalizedError {
    case fileMissing, writeFailed, accessDenied, storage, keychain, expired, changed
    var errorDescription: String? {
        switch self {
        case .fileMissing: return "原文件已移动或删除，无法复制。"
        case .writeFailed: return "写入剪贴板失败，请重试。"
        case .accessDenied: return "系统未允许访问剪贴板，请检查系统设置。"
        case .storage: return "历史库不可用，请检查磁盘空间和目录权限。"
        case .keychain: return "无法解锁本机历史，请检查钥匙串后重试。"
        case .expired: return "记录已过期或已删除。"
        case .changed: return "剪贴板内容已变化，请重试。"
        }
    }
}

struct ClipboardItem: Codable {
    typealias TypeID = NSPasteboard.PasteboardType
    let kind: ClipKind
    // 一个文件组包含多个 pasteboard item，同一个 item 可同时有多种表示。
    let parts: [[String: Data]]

    static func classify(_ string: String) -> ClipKind {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count <= 32, hexColor(s) != nil { return .color }
        if s.count <= 320, s.contains("@"),
           s.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil { return .email }
        if s.count < 8192, !s.contains(where: \.isWhitespace),
           let url = URL(string: s), let scheme = url.scheme?.lowercased(),
           ["http", "https", "ftp"].contains(scheme), url.host != nil { return .link }
        return .text
    }

    static func hexColor(_ string: String) -> NSColor? {
        var digits = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.hasPrefix("#") else { return nil }
        digits.removeFirst()
        if [3,4].contains(digits.count) { digits = digits.map { String(repeating: $0, count: 2) }.joined() }
        guard [6,8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        if digits.count == 6 { digits += "ff" }
        guard let value = UInt32(digits, radix: 16) else { return nil }
        func channel(_ n: UInt32) -> CGFloat { CGFloat((value >> n) & 0xff) / 255 }
        return NSColor(srgbRed: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }

    static func read(from board: NSPasteboard) -> ClipboardItem? {
        guard let items = board.pasteboardItems, let first = items.first else { return nil }
        if first.types.contains(.fileURL) {
            let files = items.compactMap { item -> [String: Data]? in
                guard let s = item.string(forType: .fileURL), let url = URL(string: s), url.isFileURL else { return nil }
                return [TypeID.fileURL.rawValue: Data(s.utf8)]
            }
            return files.count == items.count ? ClipboardItem(kind: .files, parts: files) : nil
        }
        var result = [[String: Data]]()
        var primary: ClipKind?
        for item in items {
            var representations = [String: Data]()
            var type: ClipKind?
            if item.types.contains(.color), let color = item.data(forType: .color) {
                representations[TypeID.color.rawValue] = color
                type = .color
            }
            let imageTypes = item.types.filter { UTType($0.rawValue)?.conforms(to: .image) == true }
            if let image = ([TypeID.png, .tiff] + imageTypes).first(where: { item.types.contains($0) }),
               let data = item.data(forType: image), !data.isEmpty {
                representations[image.rawValue] = data
                type = type ?? .image
            }
            for key in [TypeID.string, .URL] where item.types.contains(key) {
                if let s = item.string(forType: key), !s.isEmpty {
                    representations[key.rawValue] = Data(s.utf8)
                    type = type ?? (key == .URL ? .link : classify(s))
                }
            }
            for key in [TypeID.rtf, .html] where item.types.contains(key) {
                if let data = item.data(forType: key), !data.isEmpty {
                    representations[key.rawValue] = data
                    type = type ?? .text
                }
            }
            if let type {
                primary = primary ?? type
                result.append(representations)
            }
        }
        guard let primary else { return nil }
        return ClipboardItem(kind: primary, parts: result)
    }

    var files: [URL] {
        parts.compactMap { part in
            guard let data = part[TypeID.fileURL.rawValue],
                  let value = String(data: data, encoding: .utf8) else { return nil }
            return URL(string: value)
        }
    }

    var imageData: Data? {
        guard kind == .image, let item = parts.first else { return nil }
        return item.first(where: { UTType($0.key)?.conforms(to: .image) == true })?.value
    }

    var text: String {
        parts.compactMap { part -> String? in
            for type in [TypeID.string, .URL] {
                if let data = part[type.rawValue] { return String(data: data, encoding: .utf8) }
            }
            if let data = part[TypeID.rtf.rawValue] {
                return NSAttributedString(rtf: data, documentAttributes: nil)?.string
            }
            if let data = part[TypeID.html.rawValue] {
                // HTML 来源可能不可信，预览只展示文本，不加载脚本和远程资源。
                return String(decoding: data, as: UTF8.self)
                    .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            }
            return nil
        }.joined(separator: "\n")
    }

    var color: NSColor? {
        if let data = parts.first?[TypeID.color.rawValue],
           let c = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) { return c }
        return Self.hexColor(text)
    }

    var colorName: String {
        guard let c = color?.usingColorSpace(.sRGB) else { return text }
        let rgb = [c.redComponent, c.greenComponent, c.blueComponent].map {
            min(255, max(0, Int(($0 * 255).rounded())))
        }
        return String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
    }

    func label() -> ClipLabel {
        var value: String
        var thumbnail: Data?
        switch kind {
        case .files:
            value = files.map(\.lastPathComponent).joined(separator: "、")
        case .image:
            value = "图片"
            if let data = imageData, let source = Self.source(data) {
                if let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                   let w = meta[kCGImagePropertyPixelWidth] as? Int,
                   let h = meta[kCGImagePropertyPixelHeight] as? Int {
                    value = "图片 · \(w) × \(h)"
                }
                if let image = Self.scaled(source, maxPixels: 60) {
                    thumbnail = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                }
            }
        case .color:
            value = colorName
        default:
            value = text
        }
        let title = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
            .components(separatedBy: .newlines).joined(separator: " ")
        return ClipLabel(title: title.isEmpty ? kind.rawValue : title, search: value, thumbnail: thumbnail)
    }

    static func source(_ data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func scaled(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        // 在 macOS 26 上反复使用 ImageIO 生成 PNG 缩略图会保留解码缓冲区。
        // 对普通截图直接绘制到目标尺寸，含旋转信息的图片仍交给 ImageIO 校正方向。
        guard maxPixels > 0, CGImageSourceGetCount(source) > 0 else { return nil }
        if let type = CGImageSourceGetType(source) as String?,
           type == UTType.png.identifier || type == UTType.tiff.identifier,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
           let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
           image.width > 0, image.height > 0 {
            let scale = min(1.0, Double(maxPixels) / Double(max(image.width, image.height)))
            let w = max(1, Int((Double(image.width) * scale).rounded()))
            let h = max(1, Int((Double(image.height) * scale).rounded()))
            if let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return context.makeImage()
            }
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceShouldCache: false,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 分段编码长度，确保不同的多文件、富文本组合不会被当作同一份内容。
    func id(using key: SymmetricKey) -> Data {
        var mac = HMAC<SHA256>(key: key)
        func feed(_ data: Data) {
            withUnsafeBytes(of: UInt64(data.count).bigEndian) { mac.update(data: Data($0)) }
            mac.update(data: data)
        }
        for part in parts {
            for name in part.keys.sorted() {
                feed(Data(name.utf8))
                feed(part[name]!)
            }
            feed(Data())
        }
        return Data(mac.finalize())
    }

    @discardableResult func write(to board: NSPasteboard) throws -> Int {
        if kind == .files && !files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) {
            throw ClipError.fileMissing
        }
        let objects = try parts.map { part -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (key, data) in part {
                guard item.setData(data, forType: TypeID(key)) else { throw ClipError.writeFailed }
            }
            return item
        }
        guard !objects.isEmpty else { throw ClipError.writeFailed }
        board.clearContents()
        guard board.writeObjects(objects) else { throw ClipError.writeFailed }
        return board.changeCount
    }
}
