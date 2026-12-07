import AppKit

extension RichTextView {
    // MARK: - 粘贴：只保留 Markdown 能保存的格式

    /// 刚粘贴进来的内容：去掉保存不了的格式，链接、列表转成单页的写法
    /// kind：粘贴前目标段落的样式（标题、列表等），只贴进一行字时照用，否则从段首替换时这一段会变回正文
    func cleanPasted(_ range: NSRange, html: String? = nil, inDetails: Bool = false, kind: RichKind? = nil) {
        let lists = pastedLists(range)   // 清理格式前先记下：清理后系统的列表信息就没了
        normalizePasted(range, inDetails: inDetails, kind: kind)
        // 标题去掉开头的 ☐ 会少几个字：后面列表段落的位置跟着挪
        let shifts = html.map { applyHTMLFormats($0, range) } ?? []
        listify(lists.map { p, depth in
            let d = shifts.filter { $0.at < p.location }.reduce(0) { $0 + $1.delta }
            return (NSRange(location: p.location + d, length: p.length), depth)
        })
    }

    private static let htmlToken = try! NSRegularExpression(pattern: #"<!--.*?-->|<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>|[^<]+"#, options: .dotMatchesLineSeparators)
    private static let htmlItalic = try! NSRegularExpression(pattern: #"(^|[;\s"'])font-style\s*:\s*italic"#, options: .caseInsensitive)   // 不算 Word 的 mso-bidi-font-style
    private static let htmlBold = try! NSRegularExpression(pattern: #"(^|[;\s"'])font-weight\s*:\s*(bold|[6-9]00)"#, options: .caseInsensitive)
    private static let htmlNotBold = try! NSRegularExpression(pattern: #"(^|[;\s"'])font-weight\s*:\s*(normal|[1-4]00)"#, options: .caseInsensitive)   // Google 文档整篇包在 <b style="font-weight:normal"> 里

    /// HTML 里的一段文字：是否粗体、斜体，属于几级标题（0 = 不是标题）
    static func htmlChunks(_ html: String) -> [(text: String, bold: Bool, italic: Bool, heading: Int)] {
        let token = htmlToken, italicStyle = htmlItalic, boldStyle = htmlBold, notBold = htmlNotBold
        let voidTags: Set<String> = ["br", "img", "meta", "link", "hr", "input", "col", "base", "wbr"]
        let hidden: Set<String> = ["head", "style", "script", "title"]
        let ns = html as NSString
        var open: [(tag: String, bold: Bool, italic: Bool)] = []
        var out: [(text: String, bold: Bool, italic: Bool, heading: Int)] = []
        for m in token.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if m.range(at: 2).location != NSNotFound {
                let tag = ns.substring(with: m.range(at: 2)).lowercased()
                let attrs = ns.substring(with: m.range(at: 3))
                if ns.substring(with: m.range(at: 1)) == "/" {
                    if let i = open.lastIndex(where: { $0.tag == tag }) { open.removeSubrange(i...) }
                } else if !voidTags.contains(tag), !attrs.hasSuffix("/") {
                    func has(_ r: NSRegularExpression) -> Bool { r.firstMatch(in: attrs, range: NSRange(location: 0, length: (attrs as NSString).length)) != nil }
                    open.append((tag, ((tag == "b" || tag == "strong") && !has(notBold)) || has(boldStyle), tag == "em" || tag == "i" || has(italicStyle)))
                }
            } else if ns.character(at: m.range.location) != 60, !open.contains(where: { hidden.contains($0.tag) }) {   // 60 = <，即注释
                let text = MarkdownCodec.decodeHTMLEntities(ns.substring(with: m.range), nbspAsSpace: true)
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if text.isEmpty { continue }
                let level = open.last { $0.tag.count == 2 && $0.tag.first == "h" }.flatMap { Int($0.tag.dropFirst()) } ?? 0
                out.append((text, open.contains { $0.bold }, open.contains { $0.italic }, (1...6).contains(level) ? level : 0))
            }
        }
        return out
    }

    /// 系统读剪贴板时丢掉两样：中文的粗体、斜体（网页的字体没有对应字形）和标题（读成粗体正文）。HTML 里还写着：
    /// 只读它的文字，不交给系统的网页读取。按顺序逐段对上粘贴的文字，对不上的段不处理，所以不会标错地方
    /// 返回标题去掉开头 ☐ 时少了字的位置和字数（后面列表段落的位置要跟着挪）
    private func applyHTMLFormats(_ html: String, _ range: NSRange) -> [(at: Int, delta: Int)] {
        // 超过 1 MB 的 HTML 跳过解析，避免粘贴超大网页内容时卡顿
        guard let storage = textStorage, html.utf8.count < 1_000_000 else { return [] }
        let chunks = Self.htmlChunks(html)
        guard chunks.contains(where: { $0.bold || $0.italic || $0.heading > 0 }) else { return [] }
        let ns = storage.string as NSString
        let end = NSMaxRange(range)
        var from = range.location
        var italics: [NSRange] = [], bolds: [NSRange] = []
        var headings: [Int: (level: Int, text: String)] = [:]   // 段落开头 → 标题级别、这一段里属于标题的文字
        for c in chunks {
            let r = ns.range(of: c.text, range: NSRange(location: from, length: end - from))
            if r.location == NSNotFound { continue }
            from = NSMaxRange(r)
            if c.italic { italics.append(r) }
            if c.bold, c.heading == 0 { bolds.append(r) }
            if c.heading > 0 {
                let start = paragraphRange(at: r.location).location
                headings[start] = (c.heading, (headings[start]?.text ?? "") + c.text)
            }
        }
        for r in italics where storage.attribute(DMKey.inlineCode, at: r.location, effectiveRange: nil) == nil {
            changeAttributes(in: r) { old in
                var a = old
                a[.obliqueness] = RichStyle.italicObliqueness
                return a
            }
        }
        for r in bolds where storage.attribute(DMKey.inlineCode, at: r.location, effectiveRange: nil) == nil {
            changeAttributes(in: r) { old in
                var a = old
                if let font = old[.font] as? NSFont { a[.font] = RichStyle.setBold(font, true) }
                return a
            }
        }
        func compact(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        var shifts: [(at: Int, delta: Int)] = []
        // 从后往前改：前面的标题去掉 ☐ 少了字，后面标题的位置不受影响
        for (start, h) in headings.sorted(by: { $0.key > $1.key }) {
            let para = paragraphRange(at: start)
            let attrs = paragraphAttributes(para)
            let kind = RichBridge.kind(of: attrs)
            // 整段都是标题才改：粘贴到一行中间或表格单元格里时不动这一行
            if kind == .body, RichBridge.tableBlock(of: attrs) == nil, compact(ns.substring(with: para)) == compact(h.text) {
                let delta = restyle(para, to: .heading(h.level), from: kind)
                if delta != 0 { shifts.append((para.location, delta)) }
            }
        }
        return shifts
    }

    /// 粘贴内容里系统标成列表的段落（文本编辑、Word、网页的列表带 NSTextList）及其层级
    private func pastedLists(_ range: NSRange) -> [(NSRange, Int)] {
        guard let storage = textStorage else { return [] }
        let ns = storage.string as NSString
        var out: [(NSRange, Int)] = []
        var loc = range.location
        while loc < NSMaxRange(range), loc < ns.length {
            let p = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            if let lists = (storage.attribute(.paragraphStyle, at: p.location, effectiveRange: nil) as? NSParagraphStyle)?.textLists,
               !lists.isEmpty {
                out.append((p, lists.count - 1))
            }
            loc = NSMaxRange(p)
        }
        return out
    }

    /// 这些段落的文字以“•⇥”“1⇥”这样的列表符号开头：去掉符号，改成单页的列表
    private func listify(_ paras: [(NSRange, Int)]) {
        guard let storage = textStorage else { return }
        for (p, depth) in paras.reversed() {   // 从后往前改，前面段落的位置不变
            guard NSMaxRange(p) <= storage.length else { continue }
            let text = (storage.string as NSString).substring(with: p)
            guard let m = text.range(of: #"^\t*(\S{1,4})\t"#, options: .regularExpression) else { continue }
            let marker = text[m].trimmingCharacters(in: .whitespaces)
            let ordered = marker.first?.isNumber == true || marker.first?.isLetter == true
            let cut = NSRange(location: p.location, length: (String(text[m]) as NSString).length)
            guard shouldChangeText(in: cut, replacementString: "") else { continue }
            storage.replaceCharacters(in: cut, with: "")
            didChangeText()
            let para = paragraphRange(at: p.location)
            _ = restyle(para, to: ordered ? .ordered(depth) : .bullet(depth), from: RichBridge.kind(of: paragraphAttributes(para)))
        }
    }

    private static let keptKeys: Set<NSAttributedString.Key> = [
        .font, .underlineStyle, .strikethroughStyle, .obliqueness, .link, .attachment, .superscript,
        DMKey.inlineCode, DMKey.kbd, DMKey.highlight, DMKey.literal, DMKey.link, DMKey.title, DMKey.linkTitle,
        DMKey.imageID, DMKey.imageWidth, DMKey.imageHeight, DMKey.softBreak, DMKey.image, DMKey.alt, DMKey.math,
        DMKey.htmlInline, DMKey.htmlInlineID, DMKey.underline,
    ]

    // MARK: - 在单页之间复制：另存一份带 DropMD 属性的内容，公式、图片粘贴后不丢

    private static let richType = NSPasteboard.PasteboardType("io.github.dropmd.rich")

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [Self.richType] + super.writablePasteboardTypes
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [Self.richType] + super.readablePasteboardTypes
    }

    // 拖放也先认 DropMD 自己的格式：否则单页里拖图片只能读 RTF，图片变成看不见的占位符
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [Self.richType] + super.acceptableDragTypes
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == Self.richType else { return super.writeSelection(to: pboard, type: type) }
        guard let storage = textStorage else { return false }
        let s = NSMutableAttributedString()
        for value in selectedRanges { s.append(storage.attributedSubstring(from: value.rangeValue)) }
        guard s.length > 0 else { return false }
        // 公式、图片、分隔线不存图片本身，粘贴时按原文重建
        s.removeAttribute(.attachment, range: NSRange(location: 0, length: s.length))
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: s, requiringSecureCoding: true) else { return false }
        return pboard.setData(data, forType: type)
    }

    /// 选区碰到展示型 HTML 块就不让拖：块里的内容删不掉，拖走只会在落点多出一份；
    /// 只拖走多段块里的一段，落点也会带着整块的原文，保存时整块写两次
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        if let storage = textStorage, selectedRanges.contains(where: { value in
            let r = NSIntersectionRange(value.rangeValue, NSRange(location: 0, length: storage.length))
            var hit = false
            storage.enumerateAttribute(DMKey.htmlRaw, in: r) { v, _, stop in if v != nil { hit = true; stop.pointee = true } }
            return hit
        }) {
            NSSound.beep()
            return false
        }
        return super.dragSelection(with: event, offset: mouseOffset, slideBack: slideBack)
    }

    /// 单页内部拖动：一律按移动处理（按住 Option 复制会复用块编号，保存时副本被合并掉）。
    /// 落点在展示型 HTML 块里，或把图片、公式拖进代码块、折叠块标题（那里只存文字，图会丢）：不能放
    override func dragOperation(for dragInfo: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        let index = characterIndexForInsertion(at: convert(dragInfo.draggingLocation, from: nil))
        let text = dragInfo.draggingPasteboard.string(forType: .string) ?? "x"
        if Self.editsInsideHTMLBlock(textStorage, NSRange(location: index, length: 0), text) { return [] }
        let fromSelf = (dragInfo.draggingSource as? NSTextView) === self
        if fromSelf, let storage = textStorage, storage.length > 0 {
            let dest = paragraphAttributes(paragraphRange(at: min(index, storage.length - 1)))
            if Self.isCodeBlock(dest) || dest[DMKey.summary] != nil, selectionHasAttachment { return [] }
        }
        let op = super.dragOperation(for: dragInfo, type: type)
        return fromSelf && !op.isEmpty ? .move : op
    }

    private var selectionHasAttachment: Bool {
        guard let storage = textStorage else { return false }
        return selectedRanges.contains { value in
            let r = NSIntersectionRange(value.rangeValue, NSRange(location: 0, length: storage.length))
            var hit = false
            storage.enumerateAttribute(.attachment, in: r) { v, _, stop in if v != nil { hit = true; stop.pointee = true } }
            return hit
        }
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        // 落点在展示型 HTML 块里：整次粘贴、拖放都不接受。返回 false，拖动时原处的内容不会被删掉
        // 用真正要放进来的文字判断：块前贴一整段（以换行结尾）、块后另起一段照常可以
        if Self.editsInsideHTMLBlock(textStorage, selectedRange(), pboard.string(forType: .string) ?? "x") {
            NSSound.beep()
            return false
        }
        guard type == Self.richType else {
            // 粘贴和拖入都走这里：别的程序来的内容去掉保存不了的格式，链接、列表转成单页的写法
            var sel = selectedRange(), before = textStorage?.length ?? 0
            var destPara = paragraphRange(at: sel.location)
            var dest = paragraphAttributes(destPara)
            var emptyDest = (string as NSString).substring(with: destPara).trimmingCharacters(in: .newlines).isEmpty
            // 贴进表格单元格或折叠块标题行：只要文字，换行改成空格（只能有一段，否则整张表或折叠块被拆开）
            if RichBridge.tableBlock(of: dest) != nil || dest[DMKey.summary] != nil,
               let text = pboard.string(forType: .string) ?? pboard.string(forType: .html).map({ Self.htmlChunks($0).map(\.text).joined(separator: " ") }) {
                let flat = text.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
                replace(sel, with: fitInline(RichBridge.runsString([MDRun(text: flat)], kind: .body, baseURL: baseURL), to: dest))
                return true
            }
            var wasMathBlock = false
            var hasTrailingBodyNL = false
            if Self.isMathBlock(dest) {
                let hasRichData = pboard.data(forType: .rtf) != nil || pboard.data(forType: .rtfd) != nil || pboard.string(forType: .html) != nil
                if sel.length == 0, !hasRichData, let text = pboard.string(forType: .string) {
                    return pasteNextToMath(text, sel: sel, destPara: destPara, dest: dest)
                }
                // 有选区或粘贴外部富文本时走正常富文本粘贴：空选区先在公式块前/后建一个正文段落
                wasMathBlock = true
                let bodyDest = RichStyle.typingAttributes(for: .body, inDetails: dest[DMKey.inDetails] != nil)
                if sel.length == 0 {
                    guard prepareBodyParagraphNextToMath(sel: sel, destPara: destPara, dest: dest, consumeFreshNewline: false) else { return false }
                    sel = selectedRange()
                    destPara = paragraphRange(at: sel.location)
                    hasTrailingBodyNL = true
                } else {
                    let ns = string as NSString
                    let end = NSMaxRange(sel)
                    if end == NSMaxRange(destPara) - 1, end < ns.length, [0x0A, 0x2029].contains(ns.character(at: end)) {
                        changeAttributes(in: NSRange(location: end, length: 1), releaseHTMLAnchor: false) { _ in bodyDest }
                        hasTrailingBodyNL = true
                    }
                }
                dest = bodyDest
                emptyDest = true
                before = textStorage?.length ?? 0
            }
            // 多行贴进代码块：只要纯文字，每行都用这一块的格式（语言、块编号），否则网页的富文本把代码块拆成正文段落
            if Self.isCodeBlock(dest), let text = pboard.string(forType: .string), text.contains(where: \.isNewline) {
                replace(sel, with: codeText(text, to: dest))
                return true
            }
            guard super.readSelection(from: pboard, type: type) else { return false }
            var inserted = (textStorage?.length ?? 0) - before + sel.length
            if hasTrailingBodyNL, inserted > 0 {
                let ns = string as NSString
                let afterEnd = sel.location + inserted
                if [0x0A, 0x2029].contains(ns.character(at: afterEnd - 1)), afterEnd < ns.length,
                   [0x0A, 0x2029].contains(ns.character(at: afterEnd)) {
                    _ = replace(NSRange(location: afterEnd, length: 1), with: NSAttributedString(), caret: afterEnd)
                }
                inserted = min(inserted, max(0, (textStorage?.length ?? 0) - sel.location))
            }
            if inserted > 0 {
                let range = NSRange(location: sel.location, length: inserted)
                let oneLine = !(string as NSString).substring(with: range).contains { $0.isNewline }
                let beforeClean = textStorage?.length ?? 0
                cleanPasted(range, html: pboard.string(forType: .html), inDetails: dest[DMKey.inDetails] != nil,
                            kind: (oneLine || wasMathBlock) ? RichBridge.kind(of: dest) : nil)
                // cleanPasted 可能删字（如列表符号“•\t”），范围按长度变化缩短，否则越界或改到下一段
                let cleaned = NSRange(location: sel.location, length: max(0, inserted + (textStorage?.length ?? 0) - beforeClean))
                let keepHeading = emptyDest && RichBridge.kind(of: dest) == .body
                    && RichBridge.kind(of: paragraphAttributes(paragraphRange(at: sel.location))).isHeading
                if oneLine, cleaned.length > 0, !keepHeading {   // 列表层级、代码块编号等段落属性也照目标段落
                    changeAttributes(in: cleaned, releaseHTMLAnchor: false) { old in
                        var a = old
                        for k in Self.paragraphLevelKeys { a[k] = dest[k] }
                        return a
                    }
                }
            }
            if wasMathBlock { refreshTypingAttributes() }
            return true
        }
        // 只接受文字、字体、颜色、段落样式等固定的类型（剪贴板内容可能来自别的程序）
        let classes: [AnyClass] = [NSAttributedString.self, NSString.self, NSNumber.self, NSDictionary.self, NSArray.self,
                                   NSFont.self, NSColor.self, NSURL.self, NSParagraphStyle.self, NSTextTab.self,
                                   NSTextTable.self, NSTextTableBlock.self]
        guard let data = pboard.data(forType: type),
              let s = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data) as? NSAttributedString else { return false }
        let pasted = NSMutableAttributedString(attributedString: RichBridge.restoringAttachments(s, baseURL: baseURL))
        Self.stripOrphanContainerTags(pasted)
        var sel = selectedRange()
        var destPara = paragraphRange(at: sel.location)
        var dest = paragraphAttributes(destPara)
        if Self.isMathBlock(dest) {
            if sel.length == 0, Self.isPlainText(pasted) {
                return pasteNextToMath(Self.plainText(of: pasted), sel: sel, destPara: destPara, dest: dest)
            }
            // 有选区或贴入图片/链接/公式/表格/富文本时走正常粘贴：空选区先在公式块前/后建一个正文段落
            let bodyDest = RichStyle.typingAttributes(for: .body, inDetails: dest[DMKey.inDetails] != nil)
            if sel.length == 0 {
                guard prepareBodyParagraphNextToMath(sel: sel, destPara: destPara, dest: dest,
                                                   consumeFreshNewline: pasted.string.hasSuffix("\n")) else { return false }
                sel = selectedRange()
                destPara = paragraphRange(at: sel.location)
            } else {
                let ns = string as NSString
                let end = NSMaxRange(sel)
                if end == NSMaxRange(destPara) - 1, end < ns.length, [0x0A, 0x2029].contains(ns.character(at: end)) {
                    if pasted.string.hasSuffix("\n") {
                        setSelectedRange(NSRange(location: sel.location, length: sel.length + 1))
                        sel = selectedRange()
                    } else {
                        changeAttributes(in: NSRange(location: end, length: 1), releaseHTMLAnchor: false) { _ in bodyDest }
                    }
                }
            }
            dest = bodyDest
        }
        if dest[DMKey.inDetails] != nil { Self.summariesToBody(pasted) }
        if RichBridge.tableBlock(of: dest) == nil, dest[DMKey.summary] == nil, !RichBridge.kind(of: dest).isMonospaced,
           let block = Self.singleBlockAttachment(from: pasted) {
            pasteBlockParagraph(block, dest: dest)
            return true
        }
        if !pasted.string.contains("\n") || RichBridge.tableBlock(of: dest) != nil || dest[DMKey.summary] != nil {
            // 一行里的字、或贴进表格单元格、折叠块标题行：用目标这一段的格式和字号，不把这一段（或整张表、折叠块）拆开
            replace(selectedRange(), with: fitInline(pasted, to: dest))
            return true
        }
        if Self.isCodeBlock(dest) {
            // 多段贴进代码块：都当作这一块的代码（纯文字），不保留别的语言、块编号，否则这一块被拆开
            replace(selectedRange(), with: codeText(Self.plainText(of: pasted), to: dest))
            return true
        }
        // 贴进来的以 HTML 块（或看不见的外框标签）开头、又贴在一段中间：先断开这一段，否则前半段的字并进那一段，保存时写回 HTML 原文、字丢了
        func isHTML(_ i: Int) -> Bool { pasted.attribute(DMKey.htmlHidden, at: i, effectiveRange: nil) != nil || pasted.attribute(DMKey.htmlRaw, at: i, effectiveRange: nil) != nil }
        if pasted.length > 0, isHTML(0), selectedRange().location > paragraphRange(at: selectedRange().location).location {
            pasted.insert(NSAttributedString(string: "\n", attributes: newlineAttributes(at: selectedRange().location - 1)), at: 0)
        }
        // 以 HTML 块结尾（没有换行）、后面还有字：补上换行，后面的字留在自己那一段
        let tail = NSMaxRange(selectedRange())
        if pasted.length > 0, !pasted.string.hasSuffix("\n"), isHTML(pasted.length - 1),
           tail < NSMaxRange(paragraphRange(at: tail)), (string as NSString).character(at: tail) != 0x0A {
            pasted.append(NSAttributedString(string: "\n", attributes: pasted.attributes(at: pasted.length - 1, effectiveRange: nil)))
        }
        if dest[DMKey.inDetails] != nil {
            // 多段贴进折叠块：没有折叠块标记的段落补上，否则保存时折叠块在这里提前结束
            var outside: [NSRange] = []
            pasted.enumerateAttribute(DMKey.inDetails, in: NSRange(location: 0, length: pasted.length)) { v, r, _ in
                if v == nil { outside.append(r) }
            }
            for r in outside {
                let part = NSMutableAttributedString(attributedString: pasted.attributedSubstring(from: r))
                RichBridge.markInDetails(part)
                pasted.replaceCharacters(in: r, with: part)
            }
        } else {
            // 贴到折叠块外：只保留剪贴板里自带完整折叠块（有标题行）的内容，游离的折叠块标记和缩进全部去掉
            Self.stripOrphanDetails(pasted)
        }
        // 引用、原样内容的块编号是复制来源那里的：每段换一个新编号（复制来的两段仍是两段，也不和文中别的块重号）；
        // 只有一段、贴进同一种块的中间时，用目标那一块的编号，不把它切开
        let all = NSRange(location: 0, length: pasted.length)
        for (key, isKind) in [(DMKey.quoteBlock, { (a: [NSAttributedString.Key: Any]) in RichBridge.kind(of: a) == .quote }),
                              (DMKey.codeBlock, { (a: [NSAttributedString.Key: Any]) in a[DMKey.raw] != nil && a[DMKey.math] == nil })] {
            var ids: [String: String] = [:]
            pasted.enumerateAttributes(in: all) { a, r, _ in
                guard isKind(a), let old = a[key] as? String else { return }
                if ids[old] == nil { ids[old] = UUID().uuidString }
                pasted.addAttribute(key, value: ids[old]!, range: r)
            }
            // 提示框标题行开始的是新的一段：贴的内容里有提示框、或贴在提示框标题行上，都不沿用目标的编号
            var hasCallout = false
            pasted.enumerateAttribute(DMKey.callout, in: all) { v, _, stop in if v != nil { hasCallout = true; stop.pointee = true } }
            let calloutInvolved = key == DMKey.quoteBlock && (hasCallout || dest[DMKey.callout] != nil)
            if ids.count == 1, isKind(dest), let target = dest[key] as? String, !calloutInvolved {
                pasted.enumerateAttributes(in: all) { a, r, _ in
                    if isKind(a), a[key] != nil { pasted.addAttribute(key, value: target, range: r) }
                }
            }
        }
        replace(selectedRange(), with: pasted)
        return true
    }

    /// 段落是整行公式块（样式为原样且带公式标记）
    private static func isMathBlock(_ a: [NSAttributedString.Key: Any]) -> Bool {
        RichBridge.kind(of: a) == .raw && a[DMKey.math] != nil
    }

    /// 段落在代码块里，或在原样保存的块里（YAML、原样 HTML；公式块不算）
    private static func isCodeBlock(_ a: [NSAttributedString.Key: Any]) -> Bool {
        switch RichBridge.kind(of: a) {
        case .code: return a[DMKey.math] == nil
        case .raw: return a[DMKey.math] == nil
        default: return false
        }
    }

    /// 提取富文本片段中的纯文字（跳过隐藏标签，公式还原为源码）
    private static func plainText(of pasted: NSAttributedString) -> String {
        var text = ""
        pasted.enumerateAttributes(in: NSRange(location: 0, length: pasted.length)) { a, r, _ in
            guard a[DMKey.htmlHidden] == nil else { return }
            text += (a[DMKey.math] as? String) ?? (pasted.string as NSString).substring(with: r).replacingOccurrences(of: "\u{FFFC}", with: "")
        }
        return text
    }

    /// 折叠块不能嵌套：贴进折叠块的折叠块标题行改成正文段落，内容留在外层折叠块里
    private static func summariesToBody(_ s: NSMutableAttributedString) {
        let ns = s.string as NSString
        var ranges: [NSRange] = []
        s.enumerateAttribute(DMKey.summary, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            if v != nil { ranges.append(ns.paragraphRange(for: r)) }
        }
        for r in ranges { s.setAttributes(RichStyle.typingAttributes(for: .body, inDetails: true), range: r) }
    }

    /// 剪贴板富文本是否仅含普通正文文字（不含图片、链接、公式、表格、分隔线、非正文段落或行内样式）
    private static func isPlainText(_ s: NSAttributedString) -> Bool {
        var plain = true
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length), options: []) { a, _, stop in
            if RichBridge.kind(of: a) != .body || RichBridge.tableBlock(of: a) != nil
                || a[.attachment] != nil || a[DMKey.image] != nil || a[DMKey.math] != nil
                || a[DMKey.rule] != nil || a[DMKey.link] != nil || a[.link] != nil
                || a[DMKey.inlineCode] != nil || a[DMKey.kbd] != nil || a[DMKey.highlight] != nil
                || a[DMKey.underline] != nil || a[DMKey.literal] != nil || a[DMKey.htmlInline] != nil
                || a[DMKey.htmlRaw] != nil || a[DMKey.htmlHidden] != nil || a[DMKey.callout] != nil
                || a[DMKey.summary] != nil
                || RichTrait.bold.isOn(a) || RichTrait.italic.isOn(a) || RichTrait.strike.isOn(a)
                || RichTrait.underline.isOn(a) || RichTrait.sup.isOn(a) || RichTrait.sub.isOn(a) {
                plain = false
                stop.pointee = true
            }
        }
        return plain
    }

    /// 在公式块前或后先建一个空的正文段落，把选区放进去（consumeFreshNewline 为真时选中这一个换行，便于带换行的内容直接替换）
    private func prepareBodyParagraphNextToMath(sel: NSRange, destPara: NSRange, dest: [NSAttributedString.Key: Any], consumeFreshNewline: Bool) -> Bool {
        let bodyAttrs = RichStyle.typingAttributes(for: .body, inDetails: dest[DMKey.inDetails] != nil)
        let ns = string as NSString
        let atStart = sel.location <= destPara.location
        let insertAt = atStart ? destPara.location : NSMaxRange(destPara)
        let out = NSMutableAttributedString()
        var freshLoc = insertAt
        if !atStart {
            let hasNL = destPara.length > 0 && [0x0A, 0x2029].contains(ns.character(at: insertAt - 1))
            if !hasNL {
                out.append(NSAttributedString(string: "\n", attributes: newlineAttributes(at: max(0, insertAt - 1))))
                freshLoc += 1
            }
        }
        out.append(NSAttributedString(string: "\n", attributes: bodyAttrs))
        guard replace(NSRange(location: insertAt, length: 0), with: out, caret: freshLoc) else { return false }
        if consumeFreshNewline {
            setSelectedRange(NSRange(location: freshLoc, length: 1))
        }
        return true
    }

    /// 单字符块附件（分隔线或整行公式，不含换行）：在非表格/非纯文本段落中作为独立块段落插入
    private static func singleBlockAttachment(from pasted: NSAttributedString) -> NSAttributedString? {
        guard pasted.length == 1, pasted.string == "\u{FFFC}" else { return nil }
        let a = pasted.attributes(at: 0, effectiveRange: nil)
        if a[DMKey.rule] != nil {
            return RichBridge.paragraph(RichBridge.ruleAttachment(), kind: .rule)
        }
        if let math = a[DMKey.math] as? String, RichBridge.isMathBlock(math) {
            return RichBridge.mathBlockParagraph(math)
        }
        return nil
    }

    /// 将独立块段落（分隔线、公式块）按当前选区插入，保留折叠块归属
    private func pasteBlockParagraph(_ block: NSAttributedString, dest: [NSAttributedString.Key: Any]) {
        let sel = selectedRange()
        let ns = string as NSString
        let startPara = paragraphRange(at: sel.location)
        var target = sel
        let end = NSMaxRange(sel)
        // 选区停在换行前（包括空段落开头）：把紧随其后的换行一并替换，避免块后多出空段
        if end < ns.length, [0x0A, 0x2029].contains(ns.character(at: end)) {
            target.length += 1
        }
        let out = NSMutableAttributedString()
        if sel.location > startPara.location {
            out.append(NSAttributedString(string: "\n", attributes: newlineAttributes(at: sel.location - 1)))
        }
        let content = NSMutableAttributedString(attributedString: block)
        if dest[DMKey.inDetails] != nil { RichBridge.markInDetails(content) }
        out.append(content)
        guard replace(target, with: out, caret: target.location + out.length) else { return }
        refreshTypingAttributes()
    }

    /// 在公式块旁粘贴或替换公式块：按正文段落插入纯文本，保留折叠块归属
    private func pasteNextToMath(_ text: String, sel: NSRange, destPara: NSRange, dest: [NSAttributedString.Key: Any]) -> Bool {
        // 空行只是段与段的分隔，不另成一段（否则保存成 &nbsp;）
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n").joined(separator: "\n")
        let hadContent = !plain.isEmpty
        let bodyAttrs = RichStyle.typingAttributes(for: .body, inDetails: dest[DMKey.inDetails] != nil)
        let ns = string as NSString
        if sel.length > 0 {
            var target = sel
            let end = NSMaxRange(sel)
            let selEndsWithNL = [0x0A, 0x2029].contains(ns.character(at: end - 1))
            let includesTrailingNL: Bool
            if !selEndsWithNL && end == NSMaxRange(destPara) - 1 && end < ns.length && [0x0A, 0x2029].contains(ns.character(at: end)) {
                target.length += 1
                includesTrailingNL = true
            } else {
                includesTrailingNL = selEndsWithNL
            }
            let body = NSAttributedString(string: includesTrailingNL ? plain + "\n" : plain, attributes: bodyAttrs)
            let caret = target.location + (includesTrailingNL ? max(0, body.length - 1) : body.length)
            guard replace(target, with: body, caret: caret) else { return false }
            refreshTypingAttributes()
            return true
        }
        guard hadContent else { return true }
        let atStart = sel.location <= destPara.location
        let insertAt = atStart ? destPara.location : NSMaxRange(destPara)
        let out = NSMutableAttributedString()
        if !atStart {
            let hasNL = destPara.length > 0 && [0x0A, 0x2029].contains(ns.character(at: insertAt - 1))
            if !hasNL {
                out.append(NSAttributedString(string: "\n", attributes: newlineAttributes(at: max(0, insertAt - 1))))
            }
        }
        out.append(NSAttributedString(string: plain + "\n", attributes: bodyAttrs))
        guard replace(NSRange(location: insertAt, length: 0), with: out, caret: insertAt + out.length - 1) else { return false }
        refreshTypingAttributes()
        return true
    }

    /// 贴进代码块的纯文字：保留换行，每行都用目标段落的字体和段落属性（语言、块编号、列表归属、段落样式）
    private func codeText(_ text: String, to dest: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // 不用 runsString：它把段落里的换行变成显示为空格的软换行，代码的每一行要保持是单独的一段
        let run = MDRun(text: plain)
        return fitted(NSAttributedString(string: plain, attributes: RichStyle.attributes(for: run, kind: RichBridge.kind(of: dest))), to: dest)
    }

    /// 贴到折叠块外时，去掉没有对应折叠块标题的游离折叠标记与缩进（保留各自原有的段落样式）
    /// 复制时只带上了一对看不见的外框标签（<div align>、<div lang>）中的一半：贴进去会和文中别的标签错配，
    /// 保存后重新打开变成原文卡片。只留成对的，落单的整段去掉
    static func stripOrphanContainerTags(_ s: NSMutableAttributedString) {
        let ns = s.string as NSString
        var stack: [NSRange] = [], orphans: [NSRange] = []
        var loc = 0
        while loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(para)
            guard s.attribute(DMKey.htmlHidden, at: para.location, effectiveRange: nil) != nil else { continue }
            let raw = (s.attribute(DMKey.htmlRaw, at: para.location, effectiveRange: nil) as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.hasPrefix("</") { stack.append(para) }
            else if stack.popLast() == nil { orphans.append(para) }
        }
        for r in (orphans + stack).sorted(by: { $0.location > $1.location }) { s.deleteCharacters(in: r) }
    }

    private static func stripOrphanDetails(_ s: NSMutableAttributedString) {
        let ns = s.string as NSString
        var loc = 0
        var inOwnDetails = false
        while loc < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(para)
            let a = s.attributes(at: para.location, effectiveRange: nil)
            if a[DMKey.summary] != nil {
                inOwnDetails = true
            } else if a[DMKey.inDetails] != nil {
                if !inOwnDetails { unmarkInDetails(s, in: para) }
            } else {
                inOwnDetails = false
                s.removeAttribute(DMKey.inDetails, range: para)
            }
        }
    }

    /// 撤回 RichBridge.markInDetails 对段落做过的折叠块标记与缩进
    private static func unmarkInDetails(_ s: NSMutableAttributedString, in range: NSRange) {
        var styles: [(NSRange, NSParagraphStyle)] = []
        s.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, r, _ in
            if let p = value as? NSParagraphStyle { styles.append((r, p)) }
        }
        for (r, p) in styles {
            if let cell = p.textBlocks.first as? NSTextTableBlock {
                cell.table.setWidth(0, type: .absoluteValueType, for: .margin, edge: .minX)
                continue
            }
            guard let m = p.mutableCopy() as? NSMutableParagraphStyle else { continue }
            m.firstLineHeadIndent = max(0, m.firstLineHeadIndent - RichStyle.detailsIndent)
            m.headIndent = max(0, m.headIndent - RichStyle.detailsIndent)
            s.addAttribute(.paragraphStyle, value: m, range: r)
        }
        s.removeAttribute(DMKey.inDetails, range: range)
    }

    private static let newlineRuns = try! NSRegularExpression(pattern: #"[\r\n]+"#)

    /// 行内粘贴：改用目标段落的字体、字号与字距，保留粗体、斜体、行内代码、链接等行内格式
    private func fitInline(_ s: NSAttributedString, to dest: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: s)
        if RichBridge.tableBlock(of: dest) != nil || dest[DMKey.summary] != nil {
            for m in Self.newlineRuns.matches(in: out.string, range: NSRange(location: 0, length: out.length)).reversed() {
                let edge = m.range.location == 0 || NSMaxRange(m.range) == out.length
                out.replaceCharacters(in: m.range, with: edge ? "" : " ")
            }
        }
        guard out.length > 0 else { return out }
        let destKind = RichBridge.kind(of: dest)
        // 代码块、原样内容、折叠块标题只存文字：图片换成说明文字，公式换成原文；表格一格只有一行：整行公式改成行内公式
        let textOnly = destKind.isMonospaced || dest[DMKey.summary] != nil
        let inTable = RichBridge.tableBlock(of: dest) != nil
        var objects: [NSRange] = []
        out.enumerateAttributes(in: NSRange(location: 0, length: out.length)) { a, r, _ in
            guard a[.attachment] != nil || a[DMKey.image] != nil else { return }
            // 找不到的图片显示成占位文字，可能分成好几段：同一张图合成一段，说明文字只写一次
            if let last = objects.last, NSMaxRange(last) == r.location, a[.attachment] == nil, a[DMKey.imageID] != nil,
               (out.attribute(DMKey.imageID, at: last.location, effectiveRange: nil) as? String) == (a[DMKey.imageID] as? String) {
                objects[objects.count - 1] = NSUnionRange(last, r)
            } else { objects.append(r) }
        }
        for r in objects.reversed() {
            var a = out.attributes(at: r.location, effectiveRange: nil)
            let math = a[DMKey.math] as? String, rule = a[DMKey.rule] != nil
            for k in [.attachment, DMKey.math, DMKey.image, DMKey.imageID, DMKey.imageWidth, DMKey.imageHeight, DMKey.alt, DMKey.rule] { a[k] = nil }
            if textOnly {   // 只存文字的地方也不带链接
                for k in [.link, DMKey.link, DMKey.title, DMKey.linkTitle, .underlineStyle, .underlineColor] { a[k] = nil }
            }
            if rule, textOnly || inTable {
                out.deleteCharacters(in: r)   // 分隔线放不进一行
            } else if let math, textOnly {
                out.replaceCharacters(in: r, with: NSAttributedString(string: dest[DMKey.summary] != nil ? math.replacingOccurrences(of: "\n", with: " ") : math, attributes: a))
            } else if let math, inTable, RichBridge.isMathBlock(math) {
                // 去掉首尾的 $$ 或 \[ \]（不能按字符去 $，否则公式末尾的 \$ 也被去掉）
                var inner = math.trimmingCharacters(in: .whitespacesAndNewlines)
                for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where inner.hasPrefix(open) && inner.hasSuffix(close) && inner.count >= open.count + close.count {
                    inner = String(inner.dropFirst(open.count).dropLast(close.count)); break
                }
                inner = inner.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined(separator: " ")
                if inner.isEmpty { out.deleteCharacters(in: r) }
                else { out.replaceCharacters(in: r, with: RichBridge.mathString("$\(inner)$", display: false, attributes: a)) }
            } else if math == nil, textOnly {
                out.replaceCharacters(in: r, with: NSAttributedString(string: out.attribute(DMKey.alt, at: r.location, effectiveRange: nil) as? String ?? "", attributes: a))
            }
        }
        guard out.length > 0 else { return out }
        let destImplicitBold = destKind.isHeading || destKind == .summary || RichBridge.tableBlock(of: dest)?.startingRow == 0
        let kern = RichStyle.kern(for: destKind)
        var runs: [(NSRange, [NSAttributedString.Key: Any])] = []
        out.enumerateAttributes(in: NSRange(location: 0, length: out.length), options: []) { a, r, _ in
            runs.append((r, a))
        }
        for (r, old) in runs {
            if old[.attachment] != nil || old[DMKey.image] != nil { continue }
            var a = old
            if destKind.isMonospaced {
                for key in [DMKey.inlineCode, DMKey.kbd, DMKey.highlight, DMKey.link, DMKey.title, DMKey.literal, DMKey.underline] { a[key] = nil }
                for key: NSAttributedString.Key in [.link, .backgroundColor, .obliqueness, .underlineStyle, .underlineColor, .strikethroughStyle, .superscript, .kern] {
                    a[key] = nil
                }
                a[.font] = RichStyle.baseFont(for: destKind)
                a[.foregroundColor] = RichStyle.textColor(for: destKind)
            } else {
                let srcKind = RichBridge.kind(of: old)
                let srcImplicitBold = srcKind.isHeading || srcKind == .summary || RichBridge.tableBlock(of: old)?.startingRow == 0
                var bold = RichStyle.isBold(old[.font] as? NSFont)
                if destImplicitBold {
                    bold = true
                } else if srcImplicitBold || srcKind.isMonospaced {
                    bold = false
                }
                var font: NSFont
                if a[DMKey.inlineCode] != nil {
                    font = .monospacedSystemFont(ofSize: RichStyle.inlineCodeSize, weight: .regular)
                    if bold { font = RichStyle.setBold(font, true) }
                } else if a[DMKey.kbd] != nil {
                    font = RichStyle.kbdFont
                    if bold { font = RichStyle.setBold(font, true) }
                } else {
                    font = RichStyle.setBold(RichStyle.baseFont(for: destKind), bold)
                }
                if ((a[.superscript] as? Int) ?? 0) != 0 { font = RichStyle.scaled(font, 0.75) }
                a[.font] = font
                a[.kern] = kern
                if a[DMKey.link] == nil && a[DMKey.literal] == nil {
                    a[.foregroundColor] = a[DMKey.inlineCode] != nil ? RichStyle.inlineCodeColor : RichStyle.textColor(for: destKind)
                }
            }
            out.setAttributes(a, range: r)
        }
        return fitted(out, to: dest)
    }

    /// 从网页、Word 等粘贴的文字：去掉颜色、字体、对齐等无法保存的格式，统一为编辑器的样式
    private func normalizePasted(_ range: NSRange, inDetails: Bool, kind: RichKind?) {
        let paragraphKind = kind ?? currentKind
        changeAttributes(in: range, releaseHTMLAnchor: false) { old in
            // 从本编辑器复制的段落保留原样式
            if old[DMKey.heading] != nil || old[DMKey.list] != nil || old[DMKey.task] != nil
                || old[DMKey.code] != nil || old[DMKey.quote] != nil || old[DMKey.summary] != nil {
                return old
            }
            var a = old.filter { Self.keptKeys.contains($0.key) }
            if a[.attachment] == nil { a[DMKey.math] = nil }
            // 别处的上标可能叠两层（值为 2）；DropMD 里 2 表示上标套下标，统一成一层上标或下标
            if let shift = a[.superscript] as? Int, shift != 0 { a[.superscript] = shift > 0 ? 1 : -1 }
            if RichBridge.tableBlock(of: old) != nil { a[.paragraphStyle] = old[.paragraphStyle] }
            let font = old[.font] as? NSFont
            if a[DMKey.inlineCode] == nil, a[DMKey.kbd] == nil, a[.attachment] == nil {
                let bold = paragraphKind.isHeading || paragraphKind == .summary || (!paragraphKind.isMonospaced && RichStyle.isBold(font))
                a[.font] = RichStyle.setBold(RichStyle.baseFont(for: paragraphKind), bold)
                a[.kern] = RichStyle.kern(for: paragraphKind)
                if let font, font.fontDescriptor.symbolicTraits.contains(.italic) {
                    a[.obliqueness] = RichStyle.italicObliqueness
                }
            }
            // 网页、文本编辑里的链接只有系统的 .link，转成单页的链接，否则保存时只剩下划线
            // 别的 App 贴进来的下划线文字（不是链接）：记成用户的下划线，之后加了链接也保存成 <u>
            if a[DMKey.link] == nil, a[.link] == nil, ((a[.underlineStyle] as? Int) ?? 0) != 0 { a[DMKey.underline] = true }
            if a[DMKey.link] == nil, let link = a[.link] {
                let url = (link as? URL)?.absoluteString ?? (link as? String)
                if let url, !url.isEmpty {
                    a[DMKey.link] = url
                    a[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            if a[DMKey.link] != nil { a[.underlineColor] = RichStyle.linkUnderlineColor }
            a[.foregroundColor] = a[DMKey.link] != nil ? NSColor.linkColor
                : a[DMKey.literal] != nil ? NSColor.systemPurple
                : a[DMKey.inlineCode] != nil ? RichStyle.inlineCodeColor : RichStyle.textColor(for: paragraphKind)
            if a[DMKey.highlight] != nil { a[.backgroundColor] = RichStyle.highlightBackground }
            if a[DMKey.inlineCode] != nil { a[.backgroundColor] = RichStyle.codeBackground }
            if inDetails { a[DMKey.inDetails] = true }
            if a[.paragraphStyle] == nil {
                a[.paragraphStyle] = RichStyle.paragraphStyle(paragraphKind, inDetails: inDetails)
                for (k, v) in RichStyle.marks(for: paragraphKind) { a[k] = v }
            }
            return a
        }
    }
}

