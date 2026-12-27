import AppKit

extension NSImage {
    static func symbol(_ name: String, size: CGFloat = 16) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }
}

extension NSTextField {
    static func label(_ string: String = "", size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: string)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var handleKey: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        animationBehavior = .none
        title = "iblank"
        setAccessibilityLabel("iblank 搜索")
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           handleKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (firstResponder as? NSTextView)?.hasMarkedText() != true, handleKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

final class PanelSurface: NSVisualEffectView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        blendingMode = .behindWindow
        material = .popover
        state = .active

        // 跨窗口的模糊和阴影由系统合成，需要单独指定与内容图层一致的圆角。
        // 只拉伸中间 1 点，搜索结果展开、收起时四个角保持原尺寸。
        let radius: CGFloat = 19
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        maskImage = mask

        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .circular
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

final class ResultCell: NSTableCellView {
    private var applicationURL: URL?
    let glyph = NSImageView()
    // 直接绘制两段单行文本，避免首次展开时为每行创建并布局两个文本控件。
    private var name = ""
    private var hint = ""
    private static let nameStyle = attributes(size: 15, weight: .medium, color: .labelColor)
    private static let hintStyle = attributes(size: 12, weight: .regular, color: .secondaryLabelColor)
    private static func attributes(size: CGFloat, weight: NSFont.Weight, color: NSColor) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style]
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        glyph.imageScaling = .scaleProportionallyUpOrDown
        addSubview(glyph)
        imageView = glyph
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ title: String, detail: String, icon: NSImage?) {
        applicationURL = nil
        name = title
        hint = detail
        glyph.image = icon
        glyph.contentTintColor = icon?.isTemplate == true ? .secondaryLabelColor : nil
        toolTip = title.count > 35 ? title : nil
        setAccessibilityLabel(title + " " + detail)
        needsDisplay = true
    }

    func setApplication(_ entry: ApplicationEntry, detail: String, icons: ApplicationIconCache) {
        let url = entry.url
        set(entry.title, detail: detail, icon: nil)
        applicationURL = url
        icons.load(url) { [weak self] image in
            // 快速输入或滚动后，这一行可能已被另一款应用或剪贴板条目复用。
            guard let self, self.applicationURL == url else { return }
            self.glyph.image = image
        }
    }

    override func layout() {
        super.layout()
        glyph.frame = NSRect(x: 12, y: bounds.midY - 13, width: 26, height: 26)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let w = bounds.width, mid = bounds.midY
        var right: CGFloat = 0
        if !hint.isEmpty {
            right = min(ceil((hint as NSString).size(withAttributes: Self.hintStyle).width) + 2, w * 0.36)
            (hint as NSString).draw(in: NSRect(x: w - right - 14, y: mid - 8, width: right, height: 16),
                                    withAttributes: Self.hintStyle)
        }
        (name as NSString).draw(in: NSRect(x: 51, y: mid - 10, width: max(1, w - 76 - right), height: 20),
                                withAttributes: Self.nameStyle)
    }
}

final class CalculationCell: NSTableCellView {
    private let equals = NSImageView()
    private let value = NSTextField.label(size: 21, weight: .semibold)
    private let copyButton = NSButton()
    private var onCopy: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        equals.image = .symbol("equal", size: 18)
        equals.contentTintColor = .secondaryLabelColor
        value.font = .monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        copyButton.bezelStyle = .rounded
        copyButton.target = self
        copyButton.action = #selector(copyNumber)
        copyButton.toolTip = "回车复制并收起，⌘ C 复制并保留面板"
        [equals, value, copyButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ number: String, onCopy: @escaping () -> Void) {
        self.onCopy = onCopy
        value.stringValue = number
        value.setAccessibilityLabel("计算结果 " + number)
        value.toolTip = number
        copyButton.title = "复制结果  ↩"
        copyButton.setAccessibilityLabel("复制结果")
    }

    func showCopyStatus(success: Bool) {
        copyButton.title = success ? "已复制  ✓" : "重试复制"
        copyButton.setAccessibilityLabel(copyButton.title)
    }

    @objc private func copyNumber() { onCopy?() }

    override func layout() {
        super.layout()
        equals.frame = NSRect(x: 12, y: bounds.midY - 13, width: 26, height: 26)
        value.frame = NSRect(x: 51, y: bounds.midY - 14, width: max(1, bounds.width - 180), height: 28)
        copyButton.frame = NSRect(x: bounds.width - 115, y: bounds.midY - 16, width: 107, height: 32)
    }
}

final class SelectionRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class HistoryPreview: NSView {
    private let scroll = NSScrollView()
    private let text = NSTextView()
    private let image = NSImageView()
    private let swatch = NSView()
    private let meta = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let divider = NSBox()

    override init(frame: NSRect) {
        super.init(frame: frame)
        divider.boxType = .separator
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = text
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = .zero
        text.font = .systemFont(ofSize: 15)
        text.textColor = .labelColor
        image.imageScaling = .scaleProportionallyDown
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 13
        meta.alignment = .center
        [divider, scroll, image, swatch, meta].forEach(addSubview)
        show(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        divider.frame = NSRect(x: 0, y: 0, width: 1, height: bounds.height)
        let region = NSRect(x: 18, y: 47, width: max(1, bounds.width - 36), height: max(1, bounds.height - 68))
        scroll.frame = region
        let width = max(1, scroll.contentSize.width)
        if text.frame.width != width {
            text.setFrameSize(NSSize(width: width, height: max(1, text.frame.height)))
        }
        image.frame = region
        swatch.frame = region.insetBy(dx: region.width * 0.12, dy: region.height * 0.16)
        meta.frame = NSRect(x: 10, y: 15, width: max(1, bounds.width - 20), height: 18)
    }

    func show(_ value: PreviewContent?, metadata: String = "") {
        scroll.isHidden = value == nil || value?.image != nil || value?.color != nil
        text.string = scroll.isHidden ? "" : value?.display ?? ""
        text.scrollToBeginningOfDocument(nil)
        image.image = value?.image.map { NSImage(cgImage: $0, size: .zero) }
        image.isHidden = image.image == nil
        swatch.layer?.backgroundColor = value?.color?.cgColor
        swatch.isHidden = value?.color == nil
        meta.stringValue = value?.color == nil ? metadata : (value?.display ?? "") + "    " + metadata
        needsLayout = true
    }
}
