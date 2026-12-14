import AppKit

// AI 整理、转表格、翻译的结果写回单页：只换选中的部分，不拆开选区所在的段落、表格
extension RichTextView {
    /// 选区在同一段里：不跨段，也不含分隔线、公式块这种自成一段的内容
    func isInlineSelection(_ sel: NSRange) -> Bool {
        guard let storage = textStorage, sel.length > 0, NSMaxRange(sel) <= storage.length else { return false }
        let breaks = CharacterSet(charactersIn: "\n\r\u{2029}")
        guard (storage.string as NSString).rangeOfCharacter(from: breaks, options: [], range: sel).location == NSNotFound else { return false }
        var block = false
        storage.enumerateAttributes(in: sel, options: []) { a, _, stop in
            if a[DMKey.rule] != nil || (a[DMKey.math] != nil && a[DMKey.raw] != nil) { block = true; stop.pointee = true }
        }
        return !block
    }

    /// 一段里选中的字：待办开头的“☐ ”是显示用的，不算
    private func inlineRange(_ sel: NSRange) -> NSRange {
        let para = paragraphRange(at: sel.location)
        guard case .task = RichBridge.kind(of: paragraphAttributes(para)), sel.location < para.location + 2 else { return sel }
        let start = min(para.location + 2, NSMaxRange(sel))
        return NSRange(location: start, length: NSMaxRange(sel) - start)
    }

    /// 选中的是一段里的字时返回这几个字的范围；三击选中整段（从段首连着末尾的换行）也算
    private func paragraphSelection(_ sel: NSRange) -> NSRange? {
        if isInlineSelection(sel) { return sel }
        guard let storage = textStorage, sel.length > 1, NSMaxRange(sel) <= storage.length,
              (storage.string as NSString).character(at: NSMaxRange(sel) - 1) == 0x0A,
              sel.location == paragraphRange(at: sel.location).location else { return nil }
        let one = NSRange(location: sel.location, length: sel.length - 1)
        return isInlineSelection(one) ? one : nil
    }

    /// 两头的空格、段内换行不送给 AI，也不换掉：AI 返回的结果两头没有空格
    private func trimmed(_ r: NSRange) -> NSRange {
        guard let ns = textStorage?.string as NSString? else { return r }
        let blank: Set<unichar> = [0x20, 0x09, 0xA0, 0x2028]
        var a = r.location, b = NSMaxRange(r)
        while a < b, blank.contains(ns.character(at: a)) { a += 1 }
        while b > a, blank.contains(ns.character(at: b - 1)) { b -= 1 }
        return a < b ? NSRange(location: a, length: b - a) : r
    }

    /// 选区交给 AI 的 Markdown。一段里的几个字只送文字本身的格式：标题、表头、折叠块标题本身的粗体，
    /// 待办、列表、表格格子这些段落样式都不送，否则原样返回也会被当成另一段插回来
    func aiMarkdown(for sel: NSRange) -> String {
        guard let storage = textStorage else { return "" }
        guard let one = paragraphSelection(sel) else { return MarkdownCodec.serialize(RichBridge.blocks(from: storage.attributedSubstring(from: sel))) }
        let r = inlineRange(one)
        let para = paragraphAttributes(paragraphRange(at: sel.location))
        let kind = RichBridge.kind(of: para)
        if kind.isMonospaced { return (storage.string as NSString).substring(with: r) }   // 代码、原样内容照原文送
        var seen: Set<String> = []
        let header = RichBridge.tableBlock(of: para)?.startingRow == 0
        return MarkdownCodec.inline(RichBridge.runs(storage, &seen, trimmed(r)), heading: kind.isHeading || header || kind == .summary)
    }

    /// 用 AI 返回的 Markdown 换掉选区（不是整篇）
    func replaceSelection(_ sel: NSRange, withAIMarkdown markdown: String, baseURL: URL?) {
        guard let storage = textStorage, NSMaxRange(sel) <= storage.length else { return }
        let blocks = MarkdownCodec.parse(markdown)
        let para = paragraphAttributes(paragraphRange(at: sel.location))
        let cell = RichBridge.tableBlock(of: para)
        if let one = paragraphSelection(sel) {
            var r = inlineRange(one)
            let kind = RichBridge.kind(of: para)
            if kind.isMonospaced {
                let text = NSAttributedString(string: markdown.trimmingCharacters(in: .newlines), attributes: storage.attributes(at: r.location, effectiveRange: nil))
                replace(r, with: text, caret: r.location + text.length)
                refreshTypingAttributes()
                return
            }
            r = trimmed(r)
            // 结果是一段文字（AI 可能带上标题、待办等写法）：只取文字，按这一段的样式排（标题字号、表头粗体、折叠块）。
            // 表格格子里只能放一段：几段用段内换行连起来；表格、代码块、分隔线放不进去，AI 返回的原文当普通文字放进去
            let lines = blocks.compactMap { b -> MDLine? in if case .line(let l) = b { return l } else { return nil } }
            var runs: [MDRun]?
            // 三击选中整段时 AI 返回标题、列表等写法：按整段换，可以改成别的段落样式
            if !lines.isEmpty, lines.count == blocks.count, lines.count == 1 || cell != nil,
               cell != nil || one == sel || kind == .summary || lines.allSatisfy({ $0.kind == .body }) {
                runs = Array(lines.map(\.runs).joined(separator: [MDRun(text: "\u{2028}")]))
            } else if cell != nil {
                let text = markdown.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                runs = [MDRun(text: text.replacingOccurrences(of: "\n", with: "\u{2028}"))]
            }
            if var runs {
                if cell?.startingRow == 0 { runs = runs.map { var x = $0; x.bold = true; return x } }
                let rendered = fitted(RichBridge.runsString(runs, kind: cell == nil ? kind : .body, baseURL: baseURL, inCell: cell != nil), to: para)
                replace(r, with: rendered, caret: r.location + rendered.length)
                refreshTypingAttributes()
                return
            }
        }
        var writeRange = isInlineSelection(sel) ? inlineRange(sel) : sel   // 待办开头的方框不换掉
        var rendered = NSMutableAttributedString(attributedString: RichBridge.attributed(from: blocks, baseURL: baseURL))
        let ns = storage.string as NSString
        var isBlock = true
        if blocks.count == 1, case .line(let l) = blocks[0], l.kind == .body { isBlock = false }
        let endsWithNewline = writeRange.length > 0 && ns.character(at: NSMaxRange(writeRange) - 1) == 0x0A
        let textBefore = writeRange.location > 0 && ns.character(at: writeRange.location - 1) != 0x0A
        let atLineEnd = !endsWithNewline && NSMaxRange(writeRange) < ns.length && ns.character(at: NSMaxRange(writeRange)) == 0x0A
        let textAfter = !endsWithNewline && NSMaxRange(writeRange) < ns.length && !atLineEnd
        // 表格、分隔线、折叠块后面补的空段落只在文末才要
        switch blocks.last {
        case .table?, .rule?, .details?:
            if NSMaxRange(writeRange) < ns.length, rendered.string.hasSuffix("\n\n") { rendered.deleteCharacters(in: NSRange(location: rendered.length - 1, length: 1)) }
        default: break
        }
        if isBlock, atLineEnd {
            writeRange.length += 1   // 连这一行的换行一起换掉：整段内容用自己的换行结尾（表格最后一格的换行不能换成正文的）
        } else if rendered.string.hasSuffix("\n"), !endsWithNewline, !(isBlock && textAfter) {
            rendered.deleteCharacters(in: NSRange(location: rendered.length - 1, length: 1))
        }
        if isBlock, textBefore {
            rendered.insert(NSAttributedString(string: "\n", attributes: newlineAttributes(at: writeRange.location - 1)), at: 0)
        }
        if isBlock, para[DMKey.inDetails] != nil { RichBridge.markInDetails(rendered) }   // 留在折叠块里
        // 只是一段文字：照所在段落的样式（表格一格、标题、列表、折叠块），不把那一段改成正文
        if !isBlock { rendered = NSMutableAttributedString(attributedString: fitted(rendered, to: para)) }
        replace(writeRange, with: rendered, caret: writeRange.location + rendered.length)
        refreshTypingAttributes()
    }

    /// 选区里有没有译文会变成普通文字的内容：链接、行内代码（公式和图片替换时照原样放回）
    func selectionHasRichTokens(_ sel: NSRange) -> Bool {
        guard let storage = textStorage, NSMaxRange(sel) <= storage.length else { return false }
        var found = false
        storage.enumerateAttributes(in: sel, options: []) { a, _, stop in
            if [NSAttributedString.Key.link, DMKey.link, DMKey.inlineCode].contains(where: { a[$0] != nil }) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// 段落里的行内公式、图片（显示成 ￼）；token 是给翻译看的原文（行内公式的 $…$），图片没有
    private func inlineObjects(in r: NSRange) -> [(string: NSAttributedString, token: String?)] {
        guard let storage = textStorage else { return [] }
        let ns = storage.string as NSString
        return (r.location..<NSMaxRange(r)).compactMap { i in
            guard ns.character(at: i) == 0xFFFC else { return nil }
            let a = storage.attributes(at: i, effectiveRange: nil)
            let token = a[DMKey.raw] == nil ? a[DMKey.math] as? String : nil
            // 行内 HTML（如 <a><img> 文字</a>）里的图片单独放回，不带原来那段 HTML，免得保存时写回没翻译的原文
            let object = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: i, length: 1)))
            object.removeAttribute(DMKey.htmlInline, range: NSRange(location: 0, length: 1))
            object.removeAttribute(DMKey.htmlInlineID, range: NSRange(location: 0, length: 1))
            return (object, token)
        }
    }

    /// 只有 ￼（图片、公式）和空白的一段，至少一个 ￼
    private static func objectsOnly(_ s: String) -> Bool {
        s.contains("\u{FFFC}") && s.allSatisfy { $0 == "\u{FFFC}" || $0.isWhitespace }
    }

    /// 送去翻译的原文：行内公式换成它的 $…$，系统翻译会丢掉 ￼，换成原文才能在译文里找回位置
    func translationSource(for sel: NSRange) -> String {
        guard let storage = textStorage, NSMaxRange(sel) <= storage.length else { return "" }
        let ns = storage.string as NSString
        var out = ""
        var last = sel.location
        for i in sel.location..<NSMaxRange(sel) where ns.character(at: i) == 0xFFFC {
            guard storage.attribute(DMKey.raw, at: i, effectiveRange: nil) == nil,
                  let math = storage.attribute(DMKey.math, at: i, effectiveRange: nil) as? String else { continue }
            out += ns.substring(with: NSRange(location: last, length: i - last)) + math
            last = i + 1
        }
        return out + ns.substring(with: NSRange(location: last, length: NSMaxRange(sel) - last))
    }

    /// 译文换掉选区：译文第几行换掉选区里第几段的字，段落之间的换行、待办的“☐ ”、提示框标题、HTML、分隔线、公式块都照原样留着，
    /// 不会把两段并成一段、把表格两格并成一格。译文行数少了，后面几段留着原文；多了，多出的几行用段内换行接在最后一段（代码另起一行）
    func replaceSelection(_ sel: NSRange, withTranslation translated: String) {
        guard let storage = textStorage, sel.length > 0, NSMaxRange(sel) <= storage.length else { return }
        let ns = storage.string as NSString
        // 每一段在选区里的字（不含换行、待办方框）；keep：照原样留着的段
        var pieces: [(range: NSRange, attributes: [NSAttributedString.Key: Any], keep: Bool)] = []
        var loc = sel.location
        repeat {
            let p = ns.paragraphRange(for: NSRange(location: loc, length: 0))
            var start = max(p.location, sel.location)
            var end = min(NSMaxRange(p), NSMaxRange(sel))
            if end > start, ns.character(at: end - 1) == 0x0A { end -= 1 }
            let a = storage.attributes(at: p.location, effectiveRange: nil)
            let kind = RichBridge.kind(of: a)
            var keep = a[DMKey.callout] != nil || a[DMKey.htmlRaw] != nil || kind == .raw || kind == .rule
            // 只有图片的段落照原样留着（显示成 ￼，和公式块一样按位置对应）；行内公式送去翻译时是 $…$，照常换
            if end > start, Self.objectsOnly(translationSource(for: NSRange(location: start, length: end - start))) { keep = true }
            if case .task = kind {
                let contentEnd = NSMaxRange(p) - (ns.character(at: NSMaxRange(p) - 1) == 0x0A ? 1 : 0)
                keep = keep || (end <= p.location + 2 && contentEnd > p.location + 2 && NSMaxRange(sel) < contentEnd)   // 只选到了方框（空待办不算）
                start = min(max(start, p.location + 2), end)
            }
            pieces.append((NSRange(location: start, length: end - start), start < end ? storage.attributes(at: start, effectiveRange: nil) : a, keep))
            loc = NSMaxRange(p)
        } while loc < NSMaxRange(sel)
        var lines = translated.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.count > pieces.count, lines.last?.isEmpty == true { lines.removeLast() }
        // 译文一行对应一段：行数和段数一样、分隔线和公式块（显示成 ￼）对应的行也还是 ￼ 时按位置对应；
        // 否则译文只对应要换的段，多出的行接在最后一段，一行也不丢
        let open = pieces.indices.filter { !pieces[$0].keep }
        let byIndex = lines.count == pieces.count && pieces.indices.allSatisfy { i in
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            return !pieces[i].keep || !Self.objectsOnly(ns.substring(with: pieces[i].range)) || l.isEmpty || Self.objectsOnly(l)
        }
        let texts = byIndex ? lines : lines.filter { !Self.objectsOnly($0) }   // ￼ 行是留着的分隔线、公式块
        var lineOf: [Int: String] = [:]
        if byIndex {
            for i in open { lineOf[i] = lines[i] }
        } else if let last = open.last {
            for (n, i) in open.enumerated() where n < texts.count { lineOf[i] = texts[n] }
            if texts.count > open.count {
                let kind = RichBridge.kind(of: pieces[last].attributes)
                let separator = { if case .code = kind { return "\n" } else if kind == .summary { return " " } else { return "\u{2028}" } }()
                lineOf[last] = texts[(open.count - 1)...].joined(separator: separator)
            }
        }
        let out = NSMutableAttributedString()
        var cursor = sel.location
        for (i, piece) in pieces.enumerated() {
            out.append(storage.attributedSubstring(from: NSRange(location: cursor, length: piece.range.location - cursor)))
            cursor = NSMaxRange(piece.range)
            guard !piece.keep, var line = lineOf[i] else {
                out.append(storage.attributedSubstring(from: piece.range))
                continue
            }
            let a = piece.attributes
            if case .task = RichBridge.kind(of: a) {
                for box in [RichStyle.taskTodo, RichStyle.taskDone] where line.hasPrefix(box) {
                    line = String(line.dropFirst(box.count)).trimmingCharacters(in: .whitespaces)
                }
            }
            // 行内公式、图片放回去：公式找译文里还没用过的同一个 $…$，图片找还没用过的 ￼，找到就放在那里；
            // 找不到的按原来的顺序接在这一段末尾。不丢、不重复，译文调换了公式顺序也对得上
            let s = line as NSString
            var placed: [(range: NSRange, string: NSAttributedString)] = []
            var tail: [NSAttributedString] = []
            for object in inlineObjects(in: piece.range) {
                let needle = object.token ?? "\u{FFFC}"
                var search = NSRange(location: 0, length: s.length)
                var found: NSRange?
                while search.length > 0 {
                    let r = s.range(of: needle, options: [], range: search)
                    if r.location == NSNotFound { break }
                    if !placed.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) { found = r; break }
                    search = NSRange(location: r.location + 1, length: s.length - r.location - 1)
                }
                if let found { placed.append((found, object.string)) } else { tail.append(object.string) }
            }
            let result = NSMutableAttributedString(string: line, attributes: RichStyle.plainTextLook(a))
            for p in placed.sorted(by: { $0.range.location > $1.range.location }) { result.replaceCharacters(in: p.range, with: p.string) }
            tail.forEach { result.append($0) }
            out.append(result)
        }
        out.append(storage.attributedSubstring(from: NSRange(location: cursor, length: NSMaxRange(sel) - cursor)))
        replace(sel, with: out, caret: sel.location + out.length)
        refreshTypingAttributes()
    }
}
