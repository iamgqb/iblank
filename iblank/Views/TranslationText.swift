import AppKit

/// 只给原字符串加排版属性，选区位置、换行和复制内容都与响应一致。
enum TranslationText {
    private static let note = NSColor(name: nil) { _ in
        NSColor.secondaryLabelColor.blended(withFraction: 0.38, of: .labelColor) ?? .secondaryLabelColor
    }
    private static let accent = NSColor(name: nil) { _ in
        NSColor.systemIndigo.blended(withFraction: 0.32, of: .labelColor) ?? .systemIndigo
    }
    private static let title = font(25, weight: .semibold, design: .serif)
    private static let prose = font(17, design: .rounded)
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium)
    private static let tagFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    private static let readingFont = NSFont.systemFont(ofSize: 15)

    private static func font(_ size: CGFloat, weight: NSFont.Weight = .regular,
                             design: NSFontDescriptor.SystemDesign) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    static func render(_ text: String, for prompt: TranslationPrompt) -> NSAttributedString {
        let detailed: Bool
        switch prompt {
        case .direct: detailed = false
        case .dictionary, .alternatives: detailed = text.contains(where: \.isNewline)
        }
        let body = NSMutableParagraphStyle()
        body.lineSpacing = detailed ? 4 : 6
        body.paragraphSpacing = 5
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: detailed ? NSFont.systemFont(ofSize: 16) : prose,
            .foregroundColor: NSColor.labelColor, .paragraphStyle: body
        ])

        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        source.enumerateSubstrings(in: all, options: .byParagraphs) { line, _, paragraph, _ in
            guard let line else { return }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                let gap = NSMutableParagraphStyle()
                gap.maximumLineHeight = detailed ? 7 : 9
                result.addAttribute(.paragraphStyle, value: gap, range: paragraph)
            } else if detailed {
                styleEntry(line as NSString, in: result, paragraph: paragraph, alternatives: prompt == .alternatives)
            }
        }
        return result
    }

    // 模型可能省略小标题或空行。只处理能识别的行，其他内容按正文显示。
    private static func styleEntry(_ row: NSString, in result: NSMutableAttributedString,
                                   paragraph: NSRange, alternatives: Bool) {
        let whole = NSRange(location: 0, length: row.length)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 6
        defer { result.addAttribute(.paragraphStyle, value: style, range: paragraph) }

        func paint(_ part: NSRange, _ font: NSFont, _ color: NSColor = .labelColor) {
            let span = NSRange(location: paragraph.location + part.location, length: part.length)
            result.addAttributes([.font: font, .foregroundColor: color], range: span)
        }
        func match(_ pattern: String) -> NSRange? {
            let found = row.range(of: pattern, options: .regularExpression)
            return found.location == NSNotFound ? nil : found
        }
        // 只调整前缀末尾的字距，使折行后的正文与首行对齐。
        func prefix(_ range: NSRange, _ font: NSFont, _ color: NSColor, width: CGFloat) {
            paint(range, font, color)
            let measured = (row.substring(with: range) as NSString).size(withAttributes: [.font: font]).width
            style.headIndent = max(width, ceil(measured) + 2)
            let last = NSRange(location: paragraph.location + NSMaxRange(range) - 1, length: 1)
            result.addAttribute(.kern, value: style.headIndent - measured, range: last)
        }

        if let number = match(#"^\d{1,2}[.、)）]\s*"#) {
            prefix(number, numberFont, note, width: 20)
            if alternatives {
                let start = NSMaxRange(number)
                let tag = match(#"\[[^\]]{1,12}\]"#)
                let end = tag?.location ?? row.length
                paint(NSRange(location: start, length: end - start), .systemFont(ofSize: 16, weight: .semibold))
                if let tag { paint(tag, tagFont, accent) }
                style.paragraphSpacing = 3
                return
            }
        } else if let heading = match(#"(?i)^(例句|词源|examples?|etymology)\s*([:：]|$)"#) {
            paint(heading, tagFont)
            style.paragraphSpacingBefore = 4
            style.paragraphSpacing = 5
            return
        } else if paragraph.location == 0 && row.length < 64 && !row.hasPrefix("[") {
            paint(whole, title)
            if let reading = match(#"\s+/[^/]+/\s*$"#) { paint(reading, readingFont, note) }
            style.paragraphSpacing = alternatives ? 4 : 2
            return
        } else if match(#"^[^/]{0,24}/[^/]+/\s*$"#) != nil {
            paint(whole, readingFont, note)
            style.paragraphSpacing = 10
            return
        } else if let tag = match(#"^\[[^\]]{1,12}\]\s*"#) {
            prefix(tag, tagFont, accent, width: 32)
            return
        } else if alternatives {
            style.firstLineHeadIndent = 20
            style.headIndent = 20
        }
        if let translation = match(#"[（(][^()（）]+[）)]\s*$"#) {
            paint(translation, readingFont, note)
        }
    }
}
