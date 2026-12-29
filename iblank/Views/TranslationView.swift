import AppKit

/// 主输入框下方的译文和操作栏，原文始终由启动器的输入框编辑。
final class TranslationView: NSView {
    typealias Translate = @MainActor (String, TranslationPrompt, TranslationProvider) async throws -> String

    private let field: NSTextField
    private let translate: Translate
    private let scroll = NSScrollView()
    let output = NSTextView()
    private let hint = NSTextField.label(size: 14, color: .secondaryLabelColor)
    private let divider = NSBox()
    private let footer = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let directionButton = NSButton()
    private let action = NSButton()
    private let footerHeight: CGFloat = 39
    private let textInsets = NSSize(width: 24, height: 18)
    private var task: Task<Void, Never>?
    private var direction: TranslationDirection?
    private var needsKey = false
    var provider: TranslationProvider = .deepSeek
    var onResize: (() -> Void)?
    var showSettings: (() -> Void)?
    var copyResult: ((String, Bool) throws -> Void)?

    override var isFlipped: Bool { true }

    init(field: NSTextField, translate: @escaping Translate) {
        self.field = field
        self.translate = translate
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        output.isEditable = false
        output.isSelectable = true
        output.isRichText = false
        output.drawsBackground = false
        output.isVerticallyResizable = true
        output.textContainer?.widthTracksTextView = true
        output.textContainer?.lineFragmentPadding = 0
        output.setAccessibilityLabel("译文")
        scroll.documentView = output
        hint.alignment = .center
        divider.boxType = .separator
        directionButton.target = self
        directionButton.action = #selector(reverseDirection)
        directionButton.isBordered = false
        directionButton.font = .systemFont(ofSize: 13, weight: .medium)
        directionButton.toolTip = "切换翻译方向。编辑原文后重新自动检测。"
        action.target = self
        action.bezelStyle = .rounded
        action.action = #selector(performAction)
        [scroll, hint, divider, footer, directionButton, action].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    private func resize() {
        needsLayout = true
        onResize?()
    }

    func height(width: CGFloat, available: CGFloat) -> CGFloat {
        if output.string.isEmpty { return footerHeight + (hint.stringValue.isEmpty ? 0 : 62) }
        let size = NSSize(width: width - textInsets.width * 2, height: .greatestFiniteMagnitude)
        let textHeight = output.attributedString().boundingRect(
            with: size, options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        let body = ceil(textHeight) + textInsets.height * 2 + 4
        return min(available, footerHeight + min(420, max(64, body)))
    }

    override func layout() {
        super.layout()
        let w = bounds.width, body = bounds.height - footerHeight
        scroll.isHidden = output.string.isEmpty
        if !scroll.isHidden {
            scroll.frame = NSRect(x: 0, y: 0, width: w, height: body)
                .insetBy(dx: textInsets.width, dy: textInsets.height)
            if output.frame.width != scroll.contentSize.width {
                output.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(1, output.frame.height)))
            }
        }
        hint.isHidden = hint.stringValue.isEmpty
        hint.frame = NSRect(x: 16, y: body / 2 - 10, width: w - 32, height: 21)
        divider.isHidden = body == 0
        divider.frame = NSRect(x: 0, y: body, width: w, height: 1)
        footer.frame = NSRect(x: 19, y: body + 11, width: w - 302, height: 18)
        directionButton.frame = NSRect(x: w - 277, y: body + 5, width: 144, height: 29)
        action.frame = NSRect(x: w - 123, y: body + 4, width: 111, height: 31)
    }

    func reset() {
        task?.cancel()
        task = nil
        needsKey = false
        direction = nil
        if !output.string.isEmpty { output.string = "" }
        hint.stringValue = ""
    }

    func sourceChanged(overriding manual: TranslationDirection? = nil) {
        reset()
        direction = manual ?? TranslationDirection.detect(field.stringValue)
        directionButton.title = direction.map { "\($0.source)   ⇄   \($0.target)" } ?? "自动检测语言"
        directionButton.isEnabled = direction != nil
        directionButton.setAccessibilityLabel(direction.map { "\($0.source)翻译成\($0.target)，点击切换方向" } ?? "自动检测语言")
        footer.stringValue = "⇧ ↵  换行        esc  返回        原文发往 \(provider.name)"
        action.title = "翻译  ↵"
        action.isEnabled = direction != nil
        resize()
    }

    @objc private func reverseDirection() {
        guard let direction else { return }
        sourceChanged(overriding: direction.reversed)
        window?.makeFirstResponder(field)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 36, 76:
            guard !event.modifierFlags.contains(.command) else { return false }
            if event.modifierFlags.contains(.shift) {
                guard let editor = field.currentEditor() as? NSTextView else { return false }
                editor.insertNewlineIgnoringFieldEditor(nil)
            } else if task == nil, !event.isARepeat { performAction() }
        case 8 where event.modifierFlags.contains(.command):
            guard !event.modifierFlags.contains(.shift), !output.string.isEmpty,
                  (window?.firstResponder as? NSTextView)?.selectedRange().length == 0 else { return false }
            if !event.isARepeat { copy(close: false) }
        default: return false
        }
        return true
    }

    @objc private func performAction() {
        guard let direction, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if needsKey { showSettings?(); return }
        if task != nil { sourceChanged(overriding: direction); return }
        if !output.string.isEmpty { copy(close: true); return }
        let text = field.stringValue
        hint.textColor = .secondaryLabelColor
        hint.stringValue = "正在翻译…"
        action.title = "取消"
        resize()
        task = Task { @MainActor [weak self, translate, provider] in
            do {
                let prompt = TranslationPrompt(text: text, direction: direction)
                let answer = try await translate(text, prompt, provider)
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                self.hint.stringValue = ""
                self.output.textStorage?.setAttributedString(TranslationText.render(answer, for: prompt))
                self.footer.stringValue = "⌘ C  复制译文并保留面板        esc  返回"
                self.action.title = "复制译文  ↵"
                self.resize()
                self.layoutSubtreeIfNeeded()
                self.output.scrollToBeginningOfDocument(nil)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                let problem = error as? TranslationError ?? .invalidResponse
                self.needsKey = [.missingKey, .invalidKey, .http(401)].contains(problem)
                self.hint.stringValue = "\(provider.name) · \(problem.localizedDescription)"
                self.hint.textColor = .systemRed
                self.footer.stringValue = "⌘ ,  翻译设置        esc  返回"
                self.action.title = self.needsKey ? "设置密钥  ↵" : "重试  ↵"
                self.resize()
            }
        }
    }

    private func copy(close: Bool) {
        do {
            try copyResult?(output.string, close)
            if !close { footer.stringValue = "已复制译文        esc  返回" }
        } catch {
            footer.stringValue = error.localizedDescription
        }
    }
}
