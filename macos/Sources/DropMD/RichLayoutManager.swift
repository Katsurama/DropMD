import AppKit

/// 在列表段落的缩进区画出项目符号和编号（它们不属于正文，不会写入文件）；隐藏收起的折叠块内容；
/// 提供仅用于显示的样式（代码块轻量语法高亮、已完成待办淡化与删除线、引用降噪）
final class RichLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    private static let codeTypeRegex = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_$])[A-Z][A-Za-z0-9_]*\b"#)
    private static let codeNumberRegex = try! NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
    private static let codeKeywordRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_$])(?:func|var|let|const|if|else|for|while|return|class|struct|enum|protocol|extension|import|from|def|async|await|try|catch|throw|throws|switch|case|default|guard|defer|break|continue|in|is|as|true|false|nil|null|None|self|Self|super|public|private|internal|static|final|mutating|override|type|interface|package|export|function|new|typeof|void|yield|with|lambda|pass|raise|except|finally|elif|do|match|pub|fn|impl|trait|mod|use|where|mut|ref)(?![A-Za-z0-9_$])"#)
    private static let codeStringOrCommentRegex = try! NSRegularExpression(
        pattern: #"(//[^\n]*|/\*[\s\S]*?\*/|(?:^[ \t]*|(?<=[ \t]))#(?=[ \t]|$)[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#,
        options: [.anchorsMatchLines])

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        delegate = self
    }

    // MARK: 收起的折叠块：内容不生成字形、行高为 0（文字仍在，保存不受影响）

    /// 收起的折叠块与隐藏容器标记段落（缓存；文字或属性改变后重新计算）
    var hiddenRanges: [NSRange] {
        if let c = hiddenCache { return c }
        let c = (collapsedRanges() + htmlHiddenRanges()).sorted { $0.location < $1.location }
        hiddenCache = c
        return c
    }
    private static let codeLangAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.tertiaryLabelColor,
    ]
    private var hiddenCache: [NSRange]?
    private var numFontCache: [CGFloat: NSFont] = [:]
    private var symbolCache: [String: NSImage] = [:]

    private var pendingStyleRange: NSRange?
    private var styleScheduled = false

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        let before = hiddenCache ?? []
        hiddenCache = nil
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta,
                             invalidatedRange: invalidatedCharRange)
        // 改到了表格里的字：整张表格重新排。否则只重排正在改的那一格，同一行别的格子高度不跟着变，线会断开
        if editMask.contains(.editedCharacters), let table = tableRange(around: newCharRange, in: textStorage) {
            invalidateLayout(forCharacterRange: table, actualCharacterRange: nil)
            invalidateDisplay(forCharacterRange: table)
        }
        // 段后间距看下一段是什么（codeEdgeSpacing）：在一段后面加了段落，上一段也要重排，否则卡片下面不留空
        // 只在加减了段落（改动里有换行，或改在段首）或改了段落样式（如退出列表）时才需要，段落中间打字不重排
        if newCharRange.location > 0 {
            let ns = textStorage.string as NSString
            let atStart = ns.character(at: newCharRange.location - 1) == 0x0A
            if !editMask.contains(.editedCharacters) || atStart || ns.substring(with: newCharRange).contains("\n") {
                let prev = ns.paragraphRange(for: NSRange(location: newCharRange.location - 1, length: 0))
                invalidateLayout(forCharacterRange: prev, actualCharacterRange: nil)
            }
        }
        // 临时属性会触发显示失效和字形生成，必须等本轮 endEditing 完全结束后再应用
        scheduleDisplayStyles(for: newCharRange, delta: delta)
        let now = hiddenRanges
        // 改动之后的隐藏段只是整体挪了位置（在它上面打字），不算收起、展开：否则每打一个字都重排、重新上色到那里
        let oldEnd = NSMaxRange(newCharRange) - delta
        let shifted = before.map { $0.location >= oldEnd ? NSRange(location: $0.location + delta, length: $0.length) : $0 }
        guard now != shifted else { return }
        // 收起、展开，或折叠块被编辑：前后两次隐藏的内容都重新排版
        let all = NSRange(location: 0, length: textStorage.length)
        for r in shifted + now {
            let c = NSIntersectionRange(r, all)
            if c.length > 0 {
                invalidateGlyphs(forCharacterRange: c, changeInLength: 0, actualCharacterRange: nil)
                invalidateLayout(forCharacterRange: c, actualCharacterRange: nil)
                scheduleDisplayStyles(for: c, delta: 0)   // 收起时代码块没上色，展开后补上
            }
        }
    }

    private func scheduleDisplayStyles(for range: NSRange, delta: Int) {
        if let p = pendingStyleRange {
            let start = min(p.location, range.location)
            let end = max(NSMaxRange(p) + delta, NSMaxRange(range), start)
            pendingStyleRange = NSRange(location: start, length: end - start)
        } else {
            pendingStyleRange = range
        }
        guard !styleScheduled else { return }
        styleScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.styleScheduled = false
            guard let range = self.pendingStyleRange else { return }
            self.pendingStyleRange = nil
            self.applyDisplayStyles(in: range)
        }
    }

    /// 刷新全篇纯显示态临时属性（用于打印视图等刚绑定 storage 的场景）
    func refreshAllDisplayStyles() {
        pendingStyleRange = nil
        guard let storage = textStorage, storage.length > 0 else { return }
        applyDisplayStyles(in: NSRange(location: 0, length: storage.length))
    }

    private func applyDisplayStyles(in rawRange: NSRange) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let safeLoc = min(max(0, rawRange.location), ns.length - 1)
        let safeLen = min(max(0, rawRange.length), ns.length - safeLoc)
        var target = ns.paragraphRange(for: NSRange(location: safeLoc, length: safeLen))
        if case .code = RichBridge.kind(of: storage.attributes(at: target.location, effectiveRange: nil)),
           let b = codeBlock(at: target.location) {
            target = NSUnionRange(target, b)
        }
        let endLoc = max(target.location, NSMaxRange(target) - 1)
        if endLoc != target.location,
           case .code = RichBridge.kind(of: storage.attributes(at: endLoc, effectiveRange: nil)),
           let b = codeBlock(at: endLoc) {
            target = NSUnionRange(target, b)
        }
        // 引用：整段连着的引用一起重上色（提示框变回普通引用时，下面几段也要变灰）
        func isQuote(_ at: Int) -> Bool { RichBridge.kind(of: storage.attributes(at: at, effectiveRange: nil)) == .quote }
        while target.location > 0, isQuote(target.location), isQuote(target.location - 1) {
            target = NSUnionRange(target, ns.paragraphRange(for: NSRange(location: target.location - 1, length: 0)))
        }
        while NSMaxRange(target) < ns.length, isQuote(NSMaxRange(target) - 1), isQuote(NSMaxRange(target)) {
            target = NSUnionRange(target, ns.paragraphRange(for: NSRange(location: NSMaxRange(target), length: 0)))
        }
        removeTemporaryAttribute(.foregroundColor, forCharacterRange: target)
        removeTemporaryAttribute(.strikethroughStyle, forCharacterRange: target)
        removeTemporaryAttribute(.strikethroughColor, forCharacterRange: target)

        var loc = target.location
        while loc < NSMaxRange(target) && loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(para)
            guard para.length > 0 else { break }
            let attrs = storage.attributes(at: para.location, effectiveRange: nil)
            switch RichBridge.kind(of: attrs) {
            case .task(_, true):
                var body = para
                if body.length > 0, ns.character(at: NSMaxRange(body) - 1) == 0x0A { body.length -= 1 }
                let prefix = isTaskBox(para.location, in: storage) ? 2 : 0
                if body.length > prefix {
                    let textRange = NSRange(location: body.location + prefix, length: body.length - prefix)
                    addTemporaryAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: textRange)
                    addTemporaryAttribute(.strikethroughColor, value: NSColor.tertiaryLabelColor, forCharacterRange: textRange)
                    storage.enumerateAttributes(in: textRange, options: []) { a, sub, _ in
                        if a[DMKey.link] == nil && a[DMKey.literal] == nil && a[DMKey.image] == nil {
                            addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: sub)
                        }
                    }
                }
            case .quote where callout(at: para.location, in: storage) == nil:
                storage.enumerateAttributes(in: para, options: []) { a, sub, _ in
                    if a[DMKey.link] == nil && a[DMKey.inlineCode] == nil && a[DMKey.literal] == nil
                        && a[DMKey.math] == nil && a[DMKey.image] == nil {
                        addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: sub)
                    }
                }
            case .code(let lang) where !lang.isEmpty:
                let block = codeBlock(at: para.location) ?? para
                loc = max(loc, NSMaxRange(block))
                highlightCodeBlock(block, in: ns)
            default:
                break
            }
        }
    }

    private func highlightCodeBlock(_ block: NSRange, in ns: NSString) {
        // 超长代码块不做语法着色，避免编辑大文件卡顿
        guard block.length > 0, block.length <= 20_000 else { return }
        let text = ns.substring(with: block)
        let local = NSRange(location: 0, length: (text as NSString).length)
        func paint(_ re: NSRegularExpression, group: Int = 0, color: NSColor) {
            re.enumerateMatches(in: text, options: [], range: local) { m, _, _ in
                guard let m, group < m.numberOfRanges else { return }
                let r = m.range(at: group)
                guard r.location != NSNotFound, r.length > 0 else { return }
                addTemporaryAttribute(.foregroundColor, value: color,
                                      forCharacterRange: NSRange(location: block.location + r.location, length: r.length))
            }
        }
        paint(Self.codeTypeRegex, color: RichStyle.codeTypeColor)
        paint(Self.codeNumberRegex, color: RichStyle.codeNumberColor)
        paint(Self.codeKeywordRegex, color: RichStyle.codeKeywordColor)
        Self.codeStringOrCommentRegex.enumerateMatches(in: text, options: [], range: local) { m, _, _ in
            guard let m else { return }
            let comment = m.range(at: 1)
            if comment.location != NSNotFound, comment.length > 0 {
                addTemporaryAttribute(.foregroundColor, value: RichStyle.codeCommentColor,
                                      forCharacterRange: NSRange(location: block.location + comment.location, length: comment.length))
                return
            }
            let str = m.range(at: 2)
            if str.location != NSNotFound, str.length > 0 {
                addTemporaryAttribute(.foregroundColor, value: RichStyle.codeStringColor,
                                      forCharacterRange: NSRange(location: block.location + str.location, length: str.length))
            }
        }
        invalidateDisplay(forCharacterRange: block)
    }

    /// 包含这段文字的整张表格（同一个 NSTextTable 的所有格子）；不在表格里时为 nil
    func tableRange(around range: NSRange, in storage: NSTextStorage) -> NSRange? {
        guard storage.length > 0 else { return nil }
        let at = min(range.location, storage.length - 1)
        func table(_ i: Int) -> NSTextTable? {
            ((storage.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock)?.table
        }
        guard let t = table(at) else { return nil }
        // 一段一段跳着找（同一段的格式相同），不用一个字一个字查
        let ns = storage.string as NSString
        var range = ns.paragraphRange(for: NSRange(location: at, length: 0))
        while range.location > 0, table(range.location - 1) === t {
            range = NSUnionRange(range, ns.paragraphRange(for: NSRange(location: range.location - 1, length: 0)))
        }
        while NSMaxRange(range) < storage.length, table(NSMaxRange(range)) === t {
            range = NSUnionRange(range, ns.paragraphRange(for: NSRange(location: NSMaxRange(range), length: 0)))
        }
        return range
    }

    /// 标题之后、连续的折叠块内容段落
    func collapsedRanges() -> [NSRange] {
        guard let s = textStorage, s.length > 0 else { return [] }
        let ns = s.string as NSString
        var out: [NSRange] = []
        s.enumerateAttribute(DMKey.collapsed, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            // 以标题段落第一个字的属性为准（与段落样式相同）
            let para = ns.paragraphRange(for: NSRange(location: range.location, length: 0))
            guard value != nil, para.location == range.location,
                  s.attribute(DMKey.summary, at: range.location, effectiveRange: nil) != nil else { return }
            let start = NSMaxRange(para)
            guard start < s.length else { return }
            var body = NSRange()
            let rest = NSRange(location: start, length: s.length - start)
            if s.attribute(DMKey.inDetails, at: start, longestEffectiveRange: &body, in: rest) != nil { out.append(body) }
        }
        return out
    }

    /// 展示型 HTML 容器的起止标记段落（例如成对 `<div align="center">` 与 `</div>`）
    private func htmlHiddenRanges() -> [NSRange] {
        guard let s = textStorage, s.length > 0 else { return [] }
        let ns = s.string as NSString
        var out: [NSRange] = []
        s.enumerateAttribute(DMKey.htmlHidden, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            guard value != nil else { return }
            let para = ns.paragraphRange(for: NSRange(location: range.location, length: 0))
            if out.last != para { out.append(para) }
        }
        return out
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>, font aFont: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        let hidden = hiddenRanges
        guard let storage = textStorage else { return 0 }
        let ns = storage.string as NSString
        var newProps = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
        var changed = false
        for i in 0..<glyphRange.length {
            let c = charIndexes[i]
            // 换行符保留：隐藏的段落仍各占一行（行高为 0），不会并到标题那一行，点击标题行末尾也不会进入隐藏的内容
            if ns.character(at: c) != 0x0A && hidden.contains(where: { NSLocationInRange(c, $0) }) {
                newProps[i] = .null
                changed = true
            } else if isTaskBox(c, in: storage) {
                // 待办方框不画字（☐ 比文字小），由 drawGlyphs 画成方框；宽度见 boundingBoxForControlGlyphAt
                newProps[i] = .controlCharacter
                changed = true
            }
        }
        guard changed else { return 0 }
        layoutManager.setGlyphs(glyphs, properties: newProps, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    /// 待办段落开头的 ☐ / ☑
    private func isTaskBox(_ i: Int, in storage: NSTextStorage) -> Bool {
        let ns = storage.string as NSString
        let ch = ns.character(at: i)
        guard ch == 0x2610 || ch == 0x2611, i == 0 || ns.character(at: i - 1) == 0x0A else { return false }
        return storage.attribute(DMKey.task, at: i, effectiveRange: nil) != nil
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        guard let storage = textStorage, isTaskBox(charIndex, in: storage) else { return action }
        return .whitespace
    }

    /// 方框连同后面的空格正好占一格缩进：待办的文字和圆点列表的文字对齐
    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for textContainer: NSTextContainer,
                       proposedLineFragment proposedRect: NSRect, glyphPosition: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let font = (textStorage?.attribute(.font, at: charIndex, effectiveRange: nil) as? NSFont) ?? RichStyle.baseFont(for: .body)
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        return NSRect(x: glyphPosition.x, y: 0, width: max(RichStyle.indent - space, 0), height: font.ascender - font.descender)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        let chars = characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard chars.length > 0 else { return false }
        guard hiddenRanges.contains(where: { NSIntersectionRange($0, chars) == chars }) else {
            // 行高统一：不管什么语言、什么字体，一行文字都按这一行里最大字号的 1.375 倍高（正文 16 号 = 22，加行距 6 共 28，
            // 和 MiSans 一样）。冬青黑体、韩文字体自身矮一截，不补的话换个语言行距就不一样。不够才补，上下各一半；
            // 代码块、原文卡片（YAML、HTML）不补；行里有图片、公式等本来就更高的内容不缩
            guard let storage = textStorage,
                  storage.attribute(DMKey.code, at: chars.location, effectiveRange: nil) == nil,
                  !isCodeParagraph(at: chars.location, in: storage) else { return false }
            var size: CGFloat = 0
            storage.enumerateAttribute(.font, in: chars) { value, _, _ in
                if let font = value as? NSFont { size = max(size, font.pointSize) }
            }
            let spacing = (storage.attribute(.paragraphStyle, at: chars.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            let natural = lineFragmentUsedRect.pointee.height - spacing
            let extra = (size * 1.375).rounded() - natural
            guard size > 0, extra >= 1 else { return false }
            lineFragmentRect.pointee.size.height += extra
            lineFragmentUsedRect.pointee.size.height += extra
            baselineOffset.pointee += (extra / 2).rounded()
            return true
        }
        lineFragmentRect.pointee.size.height = 0
        lineFragmentUsedRect.pointee.size.height = 0
        baselineOffset.pointee = 0
        return true
    }

    /// 文末空行（光标在最后一个换行后面）也按字号的 1.375 倍高，和上面的行高一致：冬青黑体、韩文字体自身高矮不同
    override func setExtraLineFragmentRect(_ fragmentRect: NSRect, usedRect: NSRect, textContainer container: NSTextContainer) {
        var rect = fragmentRect, used = usedRect
        // 光标在文末空行上时它的样式就是输入样式，否则看最后一个字（光标在标题里时，文末空行不该按标题的高度）
        let atEnd = container.textView.map { $0.selectedRange() == NSRange(location: textStorage?.length ?? 0, length: 0) } ?? true
        let attrs = !atEnd && (textStorage?.length ?? 0) > 0
            ? textStorage?.attributes(at: textStorage!.length - 1, effectiveRange: nil)
            : container.textView?.typingAttributes
        if fragmentRect.height > 0, let attrs, let font = attrs[.font] as? NSFont, attrs[DMKey.code] == nil {
            switch RichBridge.kind(of: attrs) {
            case .code, .raw: break
            default:
                let height = (font.pointSize * 1.375).rounded()
                rect.size.height = height
                used.size.height = height
            }
        }
        super.setExtraLineFragmentRect(rect, usedRect: used, textContainer: container)
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let hidden = hiddenRanges
        let pad = textContainers.first?.lineFragmentPadding ?? 5
        var loc = ns.paragraphRange(for: NSRange(location: min(chars.location, ns.length - 1), length: 0)).location
        // 一屏里连着的有序列表项：接着上一项往下数，不用每项都往前数到第一项
        var lastNumber: [Int: (next: Int, n: Int, inDetails: Bool)] = [:]
        while loc < NSMaxRange(chars) && loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(para)
            guard para.length > 0 else { break }
            if hidden.contains(where: { NSLocationInRange(para.location, $0) }) { continue }
            let attrs = storage.attributes(at: para.location, effectiveRange: nil)
            let inDetails = attrs[DMKey.inDetails] != nil
            let shift = inDetails ? RichStyle.detailsIndent : 0
            let nextHidden = hidden.contains(where: { NSLocationInRange(loc, $0) })
            let next = loc < ns.length && !nextHidden ? storage.attributes(at: loc, effectiveRange: nil) : [:]
            if inDetails {
                drawBar(para, origin: origin, x: 7, color: .separatorColor, joinsNext: next[DMKey.inDetails] != nil, width: 2)
            }
            let kind = RichBridge.kind(of: attrs)
            if kind == .quote {
                if callout(at: para.location, in: storage) == nil {
                    let nextStartsCallout = next[DMKey.callout] != nil
                    drawBar(para, origin: origin, x: shift + pad + 4, color: .separatorColor,
                            joinsNext: RichBridge.kind(of: next) == .quote && !nextStartsCallout && Self.sameQuote(attrs, next), width: 2.5)
                } else if let header = attrs[DMKey.callout] as? String, let type = MDCallout(header: header) {
                    drawSymbol(RichStyle.calloutSymbol(type), pointSize: 13, weight: .semibold,
                               color: RichStyle.calloutColor(type), para: para, centerX: shift + pad + 15, origin: origin)
                }
            }
            if kind == .rule { drawRule(para, origin: origin, shift: shift) }
            switch kind {
            case .summary:
                let icon = attrs[DMKey.collapsed] != nil ? "chevron.right" : "chevron.down"
                drawSymbol(icon, pointSize: 11, weight: .semibold, color: .secondaryLabelColor,
                           para: para, centerX: pad + 10, origin: origin)
            case .bullet(let d):
                let glyph = glyphIndexForCharacter(at: para.location)
                guard glyph < numberOfGlyphs else { continue }
                let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let font = (attrs[.font] as? NSFont) ?? RichStyle.baseFont(for: .body)
                let right = origin.x + line.minX + shift + CGFloat(d + 1) * RichStyle.indent - 6
                let midY = origin.y + line.minY + location(forGlyphAt: glyph).y - font.capHeight / 2
                let cx = right - 4.5
                NSColor.secondaryLabelColor.setFill()
                NSColor.secondaryLabelColor.setStroke()
                switch d % 3 {
                case 0:
                    NSBezierPath(ovalIn: NSRect(x: cx - 2.5, y: midY - 2.5, width: 5, height: 5)).fill()
                case 1:
                    let ring = NSBezierPath(ovalIn: NSRect(x: cx - 2.5, y: midY - 2.5, width: 5, height: 5))
                    ring.lineWidth = 1.2
                    ring.stroke()
                default:
                    NSBezierPath(roundedRect: NSRect(x: cx - 2.25, y: midY - 2.25, width: 4.5, height: 4.5), xRadius: 1, yRadius: 1).fill()
                }
            case .ordered(let d):
                let glyph = glyphIndexForCharacter(at: para.location)
                guard glyph < numberOfGlyphs else { continue }
                let n: Int
                if attrs[DMKey.start] == nil, let last = lastNumber[d], last.next == para.location, last.inDetails == inDetails {
                    n = last.n + 1
                } else {
                    n = number(at: para.location, depth: d, in: storage)
                }
                lastNumber[d] = (loc, n, inDetails)
                if let rect = orderedNumberRect(at: para.location, depth: d, number: n, origin: origin) {
                    let font = (attrs[.font] as? NSFont) ?? RichStyle.baseFont(for: .body)
                    let markerAttrs: [NSAttributedString.Key: Any] = [
                        .font: orderedNumberFont(for: font.pointSize),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]
                    ("\(n)." as NSString).draw(at: rect.origin, withAttributes: markerAttrs)
                }
            case .task(let d, _):
                if isTaskBox(para.location, in: storage) { drawTaskBox(at: para.location, depth: d, shift: shift, origin: origin) }
            default:
                continue
            }
        }
    }

    private func orderedNumberFont(for pointSize: CGFloat) -> NSFont {
        numFontCache[pointSize] ?? {
            let f = NSFont.monospacedDigitSystemFont(ofSize: pointSize * 0.94, weight: .regular)
            numFontCache[pointSize] = f
            return f
        }()
    }

    /// 有序列表编号在视图坐标系中的绘制矩形
    func orderedNumberRect(at paraLocation: Int, depth: Int, number n: Int, origin: NSPoint) -> NSRect? {
        guard let storage = textStorage, paraLocation < storage.length else { return nil }
        let glyph = glyphIndexForCharacter(at: paraLocation)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = location(forGlyphAt: glyph).y
        let attrs = storage.attributes(at: paraLocation, effectiveRange: nil)
        let font = (attrs[.font] as? NSFont) ?? RichStyle.baseFont(for: .body)
        let numFont = orderedNumberFont(for: font.pointSize)
        let pad = textContainers.first?.lineFragmentPadding ?? 5
        let shift = attrs[DMKey.inDetails] != nil ? RichStyle.detailsIndent : 0
        let marker = "\(n)."
        let size = (marker as NSString).size(withAttributes: [.font: numFont])
        let right = origin.x + line.minX + pad + shift + CGFloat(depth + 1) * RichStyle.orderedIndent - 6
        return NSRect(x: right - size.width, y: origin.y + line.minY + baseline - numFont.ascender, width: size.width, height: size.height)
    }

    private func drawSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor,
                            para: NSRange, centerX: CGFloat, origin: NSPoint) {
        let glyph = glyphIndexForCharacter(at: para.location)
        guard glyph < numberOfGlyphs else { return }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let font = (textStorage?.attribute(.font, at: para.location, effectiveRange: nil) as? NSFont) ?? RichStyle.baseFont(for: .body)
        let cacheKey = "\(name)|\(pointSize)|\(weight.rawValue)|\(color.description)|\(NSAppearance.currentDrawing().name.rawValue)"
        let img: NSImage
        if let cached = symbolCache[cacheKey] {
            img = cached
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            guard let built = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
            if symbolCache.count > 64 { symbolCache.removeAll(keepingCapacity: true) }
            symbolCache[cacheKey] = built
            img = built
        }
        let midY = origin.y + line.minY + location(forGlyphAt: glyph).y - font.capHeight / 2
        let size = img.size
        let rect = NSRect(x: origin.x + line.minX + centerX - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height)
        img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// 待办方框：和文字差不多高的圆角方框，完成时蓝底白勾（参考 Notion），位置和圆点列表的圆点对齐
    private func drawTaskBox(at index: Int, depth: Int, shift: CGFloat, origin: NSPoint) {
        guard let storage = textStorage else { return }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let font = (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont) ?? RichStyle.baseFont(for: .body)
        let side = (font.pointSize * 0.875).rounded()
        let right = origin.x + line.minX + shift + CGFloat(depth + 1) * RichStyle.indent - 6
        let midY = origin.y + line.minY + location(forGlyphAt: glyph).y - font.capHeight / 2
        let box = NSRect(x: right - side, y: midY - side / 2, width: side, height: side)
        if (storage.string as NSString).character(at: index) == 0x2611 {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5).fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + side * 0.24, y: box.midY + side * 0.02))
            tick.line(to: NSPoint(x: box.minX + side * 0.42, y: box.minY + side * 0.72))
            tick.line(to: NSPoint(x: box.minX + side * 0.77, y: box.minY + side * 0.30))
            tick.lineWidth = 1.8
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            NSColor.white.setStroke()
            tick.stroke()
        } else {
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: 3, yRadius: 3)
            path.lineWidth = 1.5
            NSColor.secondaryLabelColor.setStroke()
            path.stroke()
        }
    }

    /// 代码块：连续的代码段落画成一整块圆角底色（不按行画，避免一条条的横条）
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        drawCodeBlocks(glyphsToShow, origin: origin)
        drawCallouts(glyphsToShow, origin: origin)
        // 收起的内容不画背景：隐藏的表格边框会缩成一个小方块画在左上角
        let hiddenList = hiddenRanges
        if hiddenList.isEmpty {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        var start = glyphsToShow.location
        for hidden in hiddenList.map({ glyphRange(forCharacterRange: $0, actualCharacterRange: nil) }).sorted(by: { $0.location < $1.location })
        where NSMaxRange(hidden) > start && hidden.location < NSMaxRange(glyphsToShow) {
            if hidden.location > start { super.drawBackground(forGlyphRange: NSRange(location: start, length: hidden.location - start), at: origin) }
            start = NSMaxRange(hidden)
        }
        if start < NSMaxRange(glyphsToShow) {
            super.drawBackground(forGlyphRange: NSRange(location: start, length: NSMaxRange(glyphsToShow) - start), at: origin)
        }
    }

    /// 行内代码、键盘按键、高亮：按各自类型画圆角胶囊或立体键帽，选中文字等其他背景照旧。
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        guard let storage = textStorage, charRange.location < storage.length,
              let container = textContainers.first,
              let own = storage.attribute(.backgroundColor, at: charRange.location, effectiveRange: nil) as? NSColor,
              own == color else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let attrs = storage.attributes(at: charRange.location, effectiveRange: nil)
        let font = (attrs[.font] as? NSFont) ?? RichStyle.baseFont(for: .body)
        let origin = container.textView?.textContainerOrigin ?? .zero
        let isKbd = attrs[DMKey.kbd] != nil
        let isInlineCode = attrs[DMKey.inlineCode] != nil
        let padX: CGFloat = isKbd ? 3 : isInlineCode ? 2.5 : 1.5
        let padY: CGFloat = (isKbd || isInlineCode) ? 2 : 1.5
        let radius: CGFloat = (isKbd || isInlineCode) ? 5 : 4
        for i in 0..<rectCount {
            let r = rectArray[i]
            let glyph = glyphIndex(for: NSPoint(x: r.midX - origin.x, y: r.midY - origin.y), in: container)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = origin.y + line.minY + location(forGlyphAt: glyph).y
            let box = NSRect(x: r.minX - padX, y: baseline - font.ascender - padY,
                             width: r.width + padX * 2, height: font.ascender - font.descender + padY * 2)
            let path = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
            color.setFill()
            path.fill()
            if isKbd {
                RichStyle.kbdBorderColor.setStroke()
                path.lineWidth = 0.75
                path.stroke()
                let lip = NSBezierPath()
                lip.move(to: NSPoint(x: box.minX + 3.5, y: box.maxY - 0.5))
                lip.line(to: NSPoint(x: box.maxX - 3.5, y: box.maxY - 0.5))
                lip.lineWidth = 1.2
                lip.stroke()
            } else if isInlineCode {
                RichStyle.codeBlockBorderColor.setStroke()
                path.lineWidth = 0.5
                path.stroke()
            }
        }
    }

    private func isCodeParagraph(at location: Int, in storage: NSTextStorage) -> Bool {
        let attrs = storage.attributes(at: location, effectiveRange: nil)
        if attrs[DMKey.math] != nil { return false }   // 公式块显示为公式，不画代码底色
        switch RichBridge.kind(of: attrs) {
        case .code, .raw: return true
        default: return false
        }
    }

    /// 两个代码段落是不是同一块：代码连代码，原文（YAML 信息、HTML）连原文，折叠块里外不连；
    /// 代码块编号不同的不连（与保存时 RichBridge 分块的规则相同，刚设成代码、还没有编号的算进旁边那块）
    private func sameCodeBlock(_ a: Int, _ b: Int, in storage: NSTextStorage) -> Bool {
        guard isCodeParagraph(at: a, in: storage), isCodeParagraph(at: b, in: storage) else { return false }
        let x = storage.attributes(at: a, effectiveRange: nil), y = storage.attributes(at: b, effectiveRange: nil)
        guard (x[DMKey.raw] != nil) == (y[DMKey.raw] != nil), (x[DMKey.inDetails] != nil) == (y[DMKey.inDetails] != nil) else { return false }
        let i = x[DMKey.codeBlock] as? String, j = y[DMKey.codeBlock] as? String
        return i != nil && j != nil ? i == j : x[DMKey.code] as? String == y[DMKey.code] as? String
    }

    /// 包含这个位置的整个代码块（连续的代码段落）；不是代码时为 nil
    func codeBlock(at location: Int) -> NSRange? {
        guard let storage = textStorage, location < storage.length, isCodeParagraph(at: location, in: storage) else { return nil }
        let ns = storage.string as NSString
        var block = ns.paragraphRange(for: NSRange(location: location, length: 0))
        guard !hiddenRanges.contains(where: { NSLocationInRange(block.location, $0) }) else { return nil }
        while block.location > 0 {
            let prev = ns.paragraphRange(for: NSRange(location: block.location - 1, length: 0))
            guard sameCodeBlock(prev.location, block.location, in: storage) else { break }
            block = NSUnionRange(prev, block)
        }
        while NSMaxRange(block) < ns.length {
            let next = ns.paragraphRange(for: NSRange(location: NSMaxRange(block), length: 0))
            let last = ns.paragraphRange(for: NSRange(location: NSMaxRange(block) - 1, length: 0))
            guard sameCodeBlock(last.location, next.location, in: storage) else { break }
            block = NSUnionRange(block, next)
        }
        return block
    }

    /// 代码块底色的位置（文字容器的坐标）
    func codeBlockRect(_ block: NSRange) -> NSRect? {
        guard let storage = textStorage, let container = textContainers.first else { return nil }
        let glyphs = glyphRange(forCharacterRange: block, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        // 用实际占用的高度：行框里还含有代码块前后多留的空（codeEdgeSpacing），底色不画进去
        let first = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let top = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
        let last = lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
        let pad = container.lineFragmentPadding
        // 折叠块里、列表项里的代码块整体右移：按段落缩进算（代码块本身的内边距是 RichStyle.codePadding）
        let style = storage.attribute(.paragraphStyle, at: block.location, effectiveRange: nil) as? NSParagraphStyle
        let shift = max(0, (style?.headIndent ?? RichStyle.codePadding) - RichStyle.codePadding)
        return NSRect(x: first.minX + pad + shift, y: top - 12, width: first.width - pad * 2 - shift, height: last.maxY - top + 24)
    }

    /// 代码块：连续的代码段落画成一整块圆角卡片，有语言名时在右上角标出
    private func drawCodeBlocks(_ glyphsToShow: NSRange, origin: NSPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let langAttrs = Self.codeLangAttrs
        var loc = ns.paragraphRange(for: NSRange(location: min(chars.location, ns.length - 1), length: 0)).location
        while loc < NSMaxRange(chars) && loc < ns.length {
            guard let block = codeBlock(at: loc) else {
                loc = NSMaxRange(ns.paragraphRange(for: NSRange(location: loc, length: 0)))
                continue
            }
            loc = NSMaxRange(block)
            guard let rect = codeBlockRect(block)?.offsetBy(dx: origin.x, dy: origin.y) else { continue }
            let card = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            RichStyle.codeBlockBackground.setFill()
            card.fill()
            RichStyle.codeBlockBorderColor.setStroke()
            card.lineWidth = 0.75
            card.stroke()
            if let lang = storage.attribute(DMKey.code, at: block.location, effectiveRange: nil) as? String, !lang.isEmpty {
                let size = (lang as NSString).size(withAttributes: langAttrs)
                let x = rect.maxX - size.width - 42
                // 第一行代码伸到右上角时不画语言名，否则压在代码上
                let firstLine = lineFragmentUsedRect(forGlyphAt: glyphRange(forCharacterRange: block, actualCharacterRange: nil).location,
                                                     effectiveRange: nil)
                if rect.width > size.width + 56, origin.x + firstLine.maxX + 8 < x {
                    (lang as NSString).draw(at: NSPoint(x: x, y: rect.minY + 10), withAttributes: langAttrs)
                }
            }
        }
    }

    /// 提示框：Apple DocC Aside 风格全圆角卡片 + 左强调条 + 细边框
    private func drawCallouts(_ glyphsToShow: NSRange, origin: NSPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let hidden = hiddenRanges
        var loc = ns.paragraphRange(for: NSRange(location: min(chars.location, ns.length - 1), length: 0)).location
        // 从屏幕上第一段所在的提示框开头算起，否则往下滚时提示框上半截不画
        while loc > 0, RichBridge.kind(of: storage.attributes(at: loc, effectiveRange: nil)) == .quote,
              storage.attribute(DMKey.callout, at: loc, effectiveRange: nil) == nil {
            let prev = ns.paragraphRange(for: NSRange(location: loc - 1, length: 0))
            guard RichBridge.kind(of: storage.attributes(at: prev.location, effectiveRange: nil)) == .quote else { break }
            loc = prev.location
        }
        while loc < NSMaxRange(chars) && loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(para)
            guard let header = storage.attribute(DMKey.callout, at: para.location, effectiveRange: nil) as? String,
                  let type = MDCallout(header: header),
                  !hidden.contains(where: { NSLocationInRange(para.location, $0) }) else { continue }
            // 提示框到下一个不是引用的段落、或下一个提示框标题为止
            var block = para
            while NSMaxRange(block) < ns.length {
                let next = ns.paragraphRange(for: NSRange(location: NSMaxRange(block), length: 0))
                let a = storage.attributes(at: next.location, effectiveRange: nil)
                guard RichBridge.kind(of: a) == .quote, a[DMKey.callout] == nil,
                      Self.sameQuote(storage.attributes(at: para.location, effectiveRange: nil), a),
                      !hidden.contains(where: { NSLocationInRange(next.location, $0) }) else { break }
                block = NSUnionRange(block, next)
            }
            loc = NSMaxRange(block)
            let glyphs = glyphRange(forCharacterRange: block, actualCharacterRange: nil)
            guard glyphs.length > 0, let container = textContainers.first else { continue }
            let first = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let top = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY
            let bottom = lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY
            let shift = storage.attribute(DMKey.inDetails, at: para.location, effectiveRange: nil) != nil ? RichStyle.detailsIndent : 0
            let pad = container.lineFragmentPadding
            let rect = NSRect(x: origin.x + first.minX + shift + pad, y: origin.y + top - 10,
                              width: first.width - pad * 2 - shift, height: bottom - top + 20)
            let accent = RichStyle.calloutColor(type)
            let card = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            accent.withAlphaComponent(0.07).setFill()
            card.fill()
            NSGraphicsContext.saveGraphicsState()
            card.addClip()
            accent.withAlphaComponent(0.85).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: 3.5, height: rect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
            accent.withAlphaComponent(0.22).setStroke()
            card.lineWidth = 0.75
            card.stroke()
        }
    }

    /// 引用段落属于哪种提示框
    func callout(at location: Int, in storage: NSTextStorage) -> MDCallout? {
        guard let header = Self.calloutHeader(at: location, in: storage) else { return nil }
        return (storage.attribute(DMKey.callout, at: header.location, effectiveRange: nil) as? String).flatMap { MDCallout(header: $0) }
    }

    /// 引用段落所在提示框的标题行（[!NOTE] 那一段）：向前找到这个引用块的第一段；不是引用或不在提示框里时为 nil
    static func calloutHeader(at location: Int, in storage: NSTextStorage) -> NSRange? {
        let ns = storage.string as NSString
        var para = ns.paragraphRange(for: NSRange(location: location, length: 0))
        guard RichBridge.kind(of: storage.attributes(at: para.location, effectiveRange: nil)) == .quote else { return nil }
        while true {
            if storage.attribute(DMKey.callout, at: para.location, effectiveRange: nil) != nil { return para }
            guard para.location > 0 else { return nil }
            let prev = ns.paragraphRange(for: NSRange(location: para.location - 1, length: 0))
            let a = storage.attributes(at: prev.location, effectiveRange: nil)
            guard RichBridge.kind(of: a) == .quote,
                  sameQuote(a, storage.attributes(at: para.location, effectiveRange: nil)) else { return nil }
            para = prev
        }
    }

    /// 第一层列表项是不是有序列表；不是第一层列表项时为 nil
    static func topLevelOrdered(_ kind: RichKind) -> Bool? {
        switch kind {
        case .ordered(0): return true
        case .bullet(0), .task(0, _): return false
        default: return nil
        }
    }

    /// 两段引用属于同一段引用（空行隔开的两段编号不同；新打的、没有编号的算同一段；折叠块里外不是同一段）
    static func sameQuote(_ a: [NSAttributedString.Key: Any], _ b: [NSAttributedString.Key: Any]) -> Bool {
        guard (a[DMKey.inDetails] != nil) == (b[DMKey.inDetails] != nil) else { return false }
        guard let x = a[DMKey.quoteBlock] as? String, let y = b[DMKey.quoteBlock] as? String else { return true }
        return x == y
    }

    /// 代码块前后多留一点空（代码块里各行的段间距是 0，否则底色会断开），免得和上下的文字、提示框贴在一起
    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingAfterGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        codeEdgeSpacing(glyphIndex, after: true)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingBeforeGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        codeEdgeSpacing(glyphIndex, after: false)
    }

    /// 系统调用这两个方法时，返回值代替段落样式里的段前 / 段后间距，所以先取段落样式的值，再给代码块、引用和提示框前后加上多留的空
    private func codeEdgeSpacing(_ glyphIndex: Int, after: Bool) -> CGFloat {
        guard let storage = textStorage, storage.length > 0 else { return 0 }
        let ns = storage.string as NSString
        let char = min(characterIndexForGlyph(at: glyphIndex), storage.length - 1)
        let para = ns.paragraphRange(for: NSRange(location: char, length: 0))
        // 段后间距只在段落最后一行之后，段前间距只在第一行之前
        guard after ? char >= NSMaxRange(para) - 1 : char == para.location else { return 0 }
        let attrs = storage.attributes(at: para.location, effectiveRange: nil)
        let style = attrs[.paragraphStyle] as? NSParagraphStyle
        // 系统在文档开头不加段前间距
        let base = (after ? style?.paragraphSpacing : para.location == 0 ? 0 : style?.paragraphSpacingBefore) ?? 0
        guard RichBridge.tableBlock(of: attrs) == nil else { return base }   // 表格里的格子不加
        // 相邻的段落（after 时是下一段，否则是上一段）
        let neighbor: Int? = after ? (NSMaxRange(para) < ns.length ? NSMaxRange(para) : nil)
                                   : (para.location > 0 ? ns.paragraphRange(for: NSRange(location: para.location - 1, length: 0)).location : nil)
        guard let neighbor else { return base }
        let other = storage.attributes(at: neighbor, effectiveRange: nil)
        let kind = RichBridge.kind(of: attrs)
        var extra: CGFloat = 0
        // 表格前后：表格上面留一点；下面和普通两段之间看起来一样宽。
        // 普通两段之间除了段距、行距，上一行字下面还有字的下沿；表格边框下面没有，所以补上
        if RichBridge.tableBlock(of: other) != nil {
            let font = (attrs[.font] as? NSFont) ?? RichStyle.baseFont(for: .body)
            extra = after ? 6 : RichStyle.bodyParagraphSpacing + (style?.lineSpacing ?? 6) + abs(font.descender).rounded()
        }
        // 列表结束后：列表项之间比较紧，整个列表结束时补足一段正常的空
        // 列表项自己的段后很小，补到正文段距；加在表格前多留的空上，不丢。列表项里的代码块不算结束；进出折叠块算结束
        // 第一层的有序列表和无序 / 待办列表紧挨着是两个列表，也算结束
        // shortcut: 只比较两边都在第一层的项，嵌套项后面紧接另一种列表时不补，遇到再改
        if after, kind.isList, other[DMKey.listCode] == nil {
            let otherKind = RichBridge.kind(of: other)
            let switchesList = Self.topLevelOrdered(kind).flatMap { a in Self.topLevelOrdered(otherKind).map { $0 != a } } ?? false
            if !otherKind.isList || switchesList || (attrs[DMKey.inDetails] != nil) != (other[DMKey.inDetails] != nil) {
                extra += max(0, RichStyle.bodyParagraphSpacing - base)
            }
        }
        // 折叠块（收起或展开）后面的文字
        if !after, attrs[DMKey.inDetails] == nil, attrs[DMKey.summary] == nil,
           other[DMKey.inDetails] != nil || other[DMKey.summary] != nil { extra = max(extra, 10) }
        // 代码块、引用 / 提示框：整块前后多留空（块里各行之间不加，否则底色会断开）
        let isCode = isCodeParagraph(at: para.location, in: storage)
        if isCode || kind == .quote {
            let same: Bool
            if isCode {
                same = sameCodeBlock(neighbor, para.location, in: storage)   // 与 codeBlock 同一规则：分成两块就留空
            } else {
                // 提示框标题行开始新的一块
                same = RichBridge.kind(of: other) == .quote && (after ? other[DMKey.callout] == nil : attrs[DMKey.callout] == nil)
                    && Self.sameQuote(attrs, other)
            }
            if !same {
                if isCode {
                    extra += after ? RichStyle.bodyParagraphSpacing + 12 : 12   // 卡片上下内边距 12：看得见的空和正文段距相近；相加，表格、折叠块旁多留的空不被吞掉
                } else if callout(at: para.location, in: storage) != nil {
                    extra += after ? RichStyle.bodyParagraphSpacing + 4 : 12   // 卡片内边距 10，段后 6
                } else {
                    extra = after ? extra + RichStyle.bodyParagraphSpacing - 6 : max(extra, 8)   // 引用段后 6，补到正文段距；引用没有卡片内边距，段前取较大值
                }
            }
        }
        return base + extra
    }

    /// 段落左侧的竖线（引用、折叠块内容）
    private func drawBar(_ para: NSRange, origin: NSPoint, x: CGFloat, color: NSColor, joinsNext: Bool = false, width: CGFloat = 2.5) {
        guard let container = textContainers.first else { return }
        let glyphs = glyphRange(forCharacterRange: para, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        var rect = boundingRect(forGlyphRange: glyphs, in: container)
        var line = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        // 与下一段相连时画到本段最后一行的底部（包括段后间距）
        var bottom = joinsNext ? lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil).maxY : rect.maxY
        // 表格单元格：竖线画在正文左边（不画进每个单元格），高度是整个单元格，各行连成一条
        if let storage = textStorage, let cell = RichBridge.tableBlock(of: storage.attributes(at: para.location, effectiveRange: nil)) {
            guard cell.startingColumn == 0 else { return }   // 每行只画一次（颜色半透明，叠画会变深）
            line.origin.x = 0
            rect = boundsRect(for: cell, glyphRange: glyphs)
            bottom = rect.maxY
        }
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: origin.x + line.minX + x, y: origin.y + rect.minY, width: width, height: bottom - rect.minY),
                     xRadius: width / 2, yRadius: width / 2).fill()
    }

    /// 分隔线：横跨整个正文宽度
    private func drawRule(_ para: NSRange, origin: NSPoint, shift: CGFloat) {
        guard let container = textContainers.first else { return }
        let glyph = glyphIndexForCharacter(at: para.location)
        guard glyph < numberOfGlyphs else { return }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let pad = container.lineFragmentPadding
        let x = origin.x + line.minX + pad + shift
        NSColor.separatorColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: (origin.y + line.midY).rounded() - 0.5,
                                         width: max(0, origin.x + line.maxX - pad - x), height: 1),
                     xRadius: 0.5, yRadius: 0.5).fill()
    }

    /// 有序列表项的编号：向前数同一层级、连续的有序列表项
    func number(at location: Int, depth: Int, in storage: NSTextStorage) -> Int {
        let ns = storage.string as NSString
        var n = 1
        var loc = location
        // 列表不从 1 开始时（5. 五），第一项上记着起始编号
        if let start = storage.attribute(DMKey.start, at: location, effectiveRange: nil) as? Int { return start }
        let inDetails = storage.attribute(DMKey.inDetails, at: location, effectiveRange: nil) != nil
        while loc > 0 {
            let prev = ns.paragraphRange(for: NSRange(location: loc - 1, length: 0))
            loc = prev.location
            let a = storage.attributes(at: prev.location, effectiveRange: nil)
            if (a[DMKey.inDetails] != nil) != inDetails { return n }   // 折叠块里外的列表各数各的
            if a[DMKey.listCode] != nil { continue }   // 列表项里的代码块不打断编号
            switch RichBridge.kind(of: a) {
            case .ordered(let d) where d == depth:
                if let start = a[DMKey.start] as? Int { return start + n }
                n += 1
            case .ordered(let d) where d > depth: continue
            case .bullet(let d) where d > depth: continue
            case .task(let d, _) where d > depth: continue
            default: return n
            }
        }
        return n
    }
}
