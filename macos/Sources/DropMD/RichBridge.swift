import AppKit

/// Markdown 段落模型 ⇄ 富文本（NSAttributedString）
enum RichBridge {
    // MARK: - Markdown → 富文本

    static func attributed(markdown: String, baseURL: URL?) -> NSAttributedString {
        attributed(from: MarkdownCodec.parse(markdown), baseURL: baseURL)
    }

    /// 双页的对照表：每段原文从第几行开始、到第几行结束（lines），在单页里从第几个字开始（offset）。按顺序排列
    typealias LineMap = [(line: Int, endLine: Int, offset: Int)]

    static func attributedWithLineMap(markdown: String, baseURL: URL?) -> (NSAttributedString, LineMap) {
        let parsed = MarkdownCodec.parseWithSource(markdown)
        var starts: [Int] = []
        let s = attributed(from: parsed.blocks, baseURL: baseURL) { starts.append($0) }
        var lineCursor: [Int: Int] = [:]
        var map: LineMap = []
        for g in parsed.groups {
            let linesCount = max(1, g.lines.count)
            let blocksCount = max(1, g.blocks.count)
            for (idx, b) in g.blocks.enumerated() where b < starts.count {
                var subStart = g.lines.lowerBound + (idx * linesCount) / blocksCount
                var subEnd = g.lines.lowerBound + ((idx + 1) * linesCount) / blocksCount
                // 列表、引用一段原文可能包含多项：逐行对上各自的列表符号或 >，使双页标记精确到单行
                if g.blocks.count > 1, case .line(let l) = parsed.blocks[b], l.kind.tight {
                    let from = lineCursor[g.lines.lowerBound] ?? g.lines.lowerBound
                    var nextFrom = min(from + 1, g.lines.upperBound)
                    if idx + 1 >= g.blocks.count {
                        nextFrom = g.lines.upperBound
                    } else if l.kind != .quote {
                        // 引用每一行（包括不带 > 的续行：> a、b、c、> d）各是一块：一块对一行；列表每项本来就单独一组，到不了这里
                        nextFrom = g.lines.upperBound
                    }
                    subStart = min(from, max(g.lines.lowerBound, g.lines.upperBound - 1))
                    subEnd = max(subStart + 1, nextFrom)
                    lineCursor[g.lines.lowerBound] = nextFrom
                }
                map.append((line: subStart, endLine: max(subStart + 1, subEnd), offset: starts[b]))
            }
        }
        return (s, map)
    }

    static func attributed(from blocks: [MDBlock], baseURL: URL?, blockStart: ((Int) -> Void)? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let divInfo = RichHTML.pairedAlignDivs(in: blocks)

        var lastRaw = false
        var listDepth = 0   // 上一个列表项的层级：列表项里的代码块缩进到它的文字下面
        var listOrdered = false
        var quoteID: String?  // 当前这段引用的编号
        for (idx, block) in blocks.enumerated() {
            blockStart?(out.length)
            if case .line(let l) = block, l.kind == .quote {
                if quoteID == nil || l.quoteStart { quoteID = UUID().uuidString }
            } else {
                quoteID = nil
            }
            if case .line(let l) = block, let d = l.kind.listDepth {
                listDepth = d
                listOrdered = l.kind.isOrdered
            }

            var renderedHTML: NSAttributedString?
            var isLiteralRawCard = false
            if case .raw(let text) = block, !isMathBlock(text) {
                if divInfo.tags.contains(idx) {
                    renderedHTML = RichHTML.hiddenMarkerParagraph(raw: text)
                } else if RichHTML.isBreakOnlyBlock(text) {
                    renderedHTML = RichHTML.breakParagraph(raw: text)
                } else if let html = RichHTML.renderBlock(text, inheritedAlignment: divInfo.alignments[idx], baseURL: baseURL) {
                    renderedHTML = html
                } else {
                    isLiteralRawCard = true
                }
            }

            // 相邻的两段原样内容卡片之间显示一个空行（不保存；两段编号不同，保存时自动空行），看得出是两块
            if isLiteralRawCard {
                if lastRaw {
                    let gap = NSMutableAttributedString(attributedString: paragraph(NSAttributedString(), kind: .body))
                    gap.addAttribute(DMKey.codeGap, value: true, range: NSRange(location: 0, length: gap.length))
                    out.append(gap)
                }
                lastRaw = true
            } else {
                lastRaw = false
            }
            switch block {
            case .line(let line):
                let kind = RichKind(line.kind)
                var content = runsString(line.runs, kind: kind, baseURL: baseURL)
                if case .task(_, let done) = kind {
                    let box = NSMutableAttributedString(string: (done ? RichStyle.taskDone : RichStyle.taskTodo) + " ",
                                                        attributes: RichStyle.attributes(for: MDRun(), kind: kind))
                    box.append(content)
                    content = box
                }
                let p = NSMutableAttributedString(attributedString: paragraph(content, kind: kind))
                // 整段只包含一张（或多张）真实图片且在正文里时：居中显示、上下留白，更美观
                if kind == .body, line.runs.allSatisfy({ $0.image != nil || $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                   p.containsAttachments,
                   let style = (p.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                    style.alignment = .center
                    style.paragraphSpacingBefore = 8
                    style.paragraphSpacing = RichStyle.bodyParagraphSpacing
                    p.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: p.length))
                } else if let divAlign = divInfo.alignments[idx],
                          let style = (p.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                    style.alignment = divAlign
                    p.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: p.length))
                }
                if let start = line.start { p.addAttribute(DMKey.start, value: start, range: NSRange(location: 0, length: p.length)) }
                if let quoteID { p.addAttribute(DMKey.quoteBlock, value: quoteID, range: NSRange(location: 0, length: p.length)) }
                if kind == .body, line.runs.isEmpty { p.addAttribute(DMKey.keepEmpty, value: true, range: NSRange(location: 0, length: p.length)) }
                out.append(p)

            case .code(let lang, let lines, let listGap):
                // 相邻的代码块之间显示一个空行（不保存），看得出是两块，光标也能停在中间
                if out.length > 0, out.attribute(DMKey.code, at: out.length - 1, effectiveRange: nil) != nil {
                    let gap = NSMutableAttributedString(attributedString: paragraph(NSAttributedString(), kind: .body))
                    gap.addAttribute(DMKey.codeGap, value: true, range: NSRange(location: 0, length: gap.length))
                    out.append(gap)
                }
                let id = UUID().uuidString
                for l in (lines.isEmpty ? [""] : lines) {
                    let p = NSMutableAttributedString(attributedString:
                        paragraph(runsString([MDRun(text: l)], kind: .code(lang), baseURL: baseURL), kind: .code(lang)))
                    p.addAttribute(DMKey.codeBlock, value: id, range: NSRange(location: 0, length: p.length))
                    if let listGap {
                        p.addAttribute(DMKey.listCode, value: listGap, range: NSRange(location: 0, length: p.length))
                        let style = (p.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                        if let style {
                            let step = listOrdered ? RichStyle.orderedIndent : RichStyle.indent
                            style.firstLineHeadIndent += CGFloat(listDepth + 1) * step
                            style.headIndent += CGFloat(listDepth + 1) * step
                            p.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: p.length))
                        }
                    }
                    out.append(p)
                }

            case .table(let rows, let align):
                let cols = max(1, rows.map { $0.count }.max() ?? 1)
                let table = makeTable(columns: cols)
                let widths = columnWidths(rows, columns: cols)
                for (r, row) in rows.enumerated() {
                    for c in 0..<cols {
                        out.append(cellParagraph(table: table, row: r, column: c, runs: c < row.count ? row[c] : [],
                                                 baseURL: baseURL, alignment: alignment(c < align.count ? align[c] : "---"),
                                                 width: widths[c]))
                    }
                }

            case .rule:
                out.append(paragraph(ruleAttachment(), kind: .rule))

            case .raw(let text) where isMathBlock(text):
                out.append(mathBlockParagraph(text))

            case .raw(let text):
                if let renderedHTML {
                    out.append(renderedHTML)
                } else {
                    let id = UUID().uuidString   // 与代码块相同：相邻的两段原样内容靠编号分开
                    for l in text.components(separatedBy: "\n") {
                        let p = NSMutableAttributedString(attributedString: paragraph(runsString([MDRun(text: l)], kind: .raw, baseURL: baseURL), kind: .raw))
                        p.addAttribute(DMKey.codeBlock, value: id, range: NSRange(location: 0, length: p.length))
                        out.append(p)
                    }
                }

            case .details(let summary, let body, let open):
                let title = NSMutableAttributedString(attributedString: paragraph(
                    runsString([MDRun(text: summary)], kind: .summary, baseURL: baseURL), kind: .summary))
                // 与浏览器相同：打开文件时 <details> 是收起的，<details open> 是展开的
                title.addAttribute(open ? DMKey.detailsOpen : DMKey.collapsed, value: true,
                                   range: NSRange(location: 0, length: title.length))
                out.append(title)
                // 编辑器中不支持嵌套折叠块，内层的原样保留
                let inner: [MDBlock] = body.map { b in
                    if case .details = b {
                        return .raw(MarkdownCodec.serialize([b]).trimmingCharacters(in: .newlines))
                    }
                    return b
                }
                let content = NSMutableAttributedString(attributedString: attributed(from: inner, baseURL: baseURL))
                if content.length == 0 {
                    content.append(paragraph(NSAttributedString(), kind: .body))
                }
                markInDetails(content)
                out.append(content)
            }
        }
        // 文末是表格或分隔线时补一个空段落，光标才能移到它后面（保存时会去掉）
        switch blocks.last {
        case .table?, .rule?, .details?:
            out.append(paragraph(NSAttributedString(), kind: .body))
        default:
            break
        }
        return out
    }

    /// 一块原文从开头到光标的这一段，在单页里排出来有多少字（双页把左边的光标对到右边）。
    /// 原文里的 ** []() 等符号右边没有，按这样算普通文字是准的。换行可能是 \r\n（Swift 里算一个字符，不等于 "\n"），按最后一个 \n 判断；<br> 排出的软换行不算
    static func renderedLength(ofSourcePrefix source: String) -> Int {
        var prefix = source
        // 嵌套列表项单行去掉缩进再试排，避免单独排一行时 4 格以上缩进被当成缩进代码块
        if !prefix.unicodeScalars.contains("\n") {
            let trimmed = prefix.replacingOccurrences(of: #"^[ \t]+"#, with: "", options: .regularExpression)
            if trimmed.range(of: #"^([-*+]|\d{1,9}[.)])(?:[ \t]|$)"#, options: .regularExpression) != nil {
                prefix = trimmed
            }
        }
        var rendered = attributed(markdown: prefix, baseURL: nil).string
        while rendered.unicodeScalars.last == "\n" { rendered.unicodeScalars.removeLast() }
        // 光标在一行开头（前面是换行）：排出来的字后面本来就有分段
        let extra = prefix.unicodeScalars.last == "\n" && !rendered.isEmpty ? 1 : 0
        return (rendered as NSString).length + extra
    }

    /// 把一段内容标记为折叠块中的内容，并增加缩进
    static func markInDetails(_ s: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: s.length)
        guard whole.length > 0 else { return }
        var styles: [(NSRange, NSParagraphStyle)] = []
        s.enumerateAttribute(.paragraphStyle, in: whole, options: []) { value, range, _ in
            if let p = value as? NSParagraphStyle { styles.append((range, p)) }
        }
        for (range, p) in styles {
            // 表格整体右移（单元格里的文字不再额外缩进）
            if let cell = p.textBlocks.first as? NSTextTableBlock {
                cell.table.setWidth(RichStyle.detailsIndent, type: .absoluteValueType, for: .margin, edge: .minX)
                continue
            }
            guard let m = p.mutableCopy() as? NSMutableParagraphStyle else { continue }
            m.firstLineHeadIndent += RichStyle.detailsIndent
            m.headIndent += RichStyle.detailsIndent
            s.addAttribute(.paragraphStyle, value: m, range: range)
        }
        s.addAttribute(DMKey.inDetails, value: true, range: whole)
    }

    /// 一个完整段落：内容 + 换行符，并设置段落样式
    static func paragraph(_ content: NSAttributedString, kind: RichKind, block: NSTextBlock? = nil) -> NSAttributedString {
        let p = NSMutableAttributedString(attributedString: content)
        // 换行符也带上字体，空段落才有正确的行高
        p.append(NSAttributedString(string: "\n", attributes: RichStyle.attributes(for: MDRun(), kind: kind)))
        let whole = NSRange(location: 0, length: p.length)
        p.addAttribute(.paragraphStyle, value: RichStyle.paragraphStyle(kind, block: block), range: whole)
        for (key, value) in RichStyle.marks(for: kind) {
            p.addAttribute(key, value: value, range: whole)
        }
        return p
    }

    static func runsString(_ runs: [MDRun], kind: RichKind, baseURL: URL?, inCell: Bool = false) -> NSMutableAttributedString {
        let s = NSMutableAttributedString()
        var i = 0
        while i < runs.count {
            let r = runs[i]
            if let src = r.image {
                s.append(imageString(path: src, alt: r.text, title: r.title, link: r.link, linkTitle: r.linkTitle, baseURL: baseURL))
                i += 1
                continue
            }
            if r.literal, isInlineMath(r.text) {
                s.append(mathString(r.text, display: false, attributes: RichStyle.attributes(for: r, kind: kind)))
                i += 1
                continue
            }
            if r.literal, kind == .quote, runs.count == 1, let c = MDCallout(header: r.text) {
                // 提示框标题行显示为中文标题，保存时写回原文
                var a = RichStyle.attributes(for: r, kind: kind)
                a[DMKey.callout] = r.text.trimmingCharacters(in: .whitespaces)
                s.append(NSAttributedString(string: c.title, attributes: a))
                i += 1
                continue
            }
            // 行内 HTML：<a href="...">...</a>
            // 外面已经是 Markdown 链接（[<a …>…</a>](…)）的不渲染：保存时会再包一层链接
            if r.literal, !kind.isMonospaced, r.link == nil, let anchor = RichHTML.parseAnchorOpenTag(r.text),
               let close = ((i + 1)..<runs.count).first(where: { runs[$0].literal && RichHTML.isAnchorCloseTag(runs[$0].text) }),
               runs[close].link == nil {
                let inner = Array(runs[(i + 1)..<close])
                // 仅当内部全是单行纯文字或 <img> 标签时渲染为带链接富文本，其余回退原样标签
                let canRenderInner = inner.allSatisfy { sub in
                    if sub.literal {
                        return sub.link == nil && RichHTML.renderImageTag(sub.text, baseURL: baseURL) != nil
                    }
                    return sub.image == nil && !sub.bold && !sub.italic && !sub.underline && !sub.strike
                        && !sub.highlight && !sub.sup && !sub.sub && !sub.kbd && !sub.code
                        && sub.link == nil && !sub.text.contains("\n")
                }
                // 按保存时的写法拼回原文（文字要重新转义），没改过时才和原文对得上、照抄原文。
                // 单独拼这一段和整行一起拼转义可能不同（两段 <a> 之间成对的 \*、整行里另有 $ 公式）：对不上就不渲染，照原样标签显示
                let rawJoined = MarkdownCodec.inline(Array(runs[i...close]), inCell: inCell)
                // 把这一段换成原样文字后整行写出来要和原来完全一样（不能只看包含：同一行别处恰好有一样的字会误判）
                var replaced = Array(runs[..<i])
                var rawRun = MDRun(text: rawJoined); rawRun.literal = true
                replaced.append(rawRun)
                replaced += runs[(close + 1)...]
                if !inner.isEmpty, canRenderInner,
                   MarkdownCodec.inline(replaced, heading: kind.isHeading, inCell: inCell) == MarkdownCodec.inline(runs, heading: kind.isHeading, inCell: inCell) {
                    let rendered = NSMutableAttributedString()
                    for sub in inner {
                        if sub.literal, let img = RichHTML.renderImageTag(sub.text, link: anchor.href, linkTitle: anchor.title, baseURL: baseURL) {
                            rendered.append(img)
                        } else {
                            var linked = sub
                            linked.link = anchor.href
                            linked.title = anchor.title
                            rendered.append(NSAttributedString(string: linked.text, attributes: RichStyle.attributes(for: linked, kind: kind)))
                        }
                    }
                    if rendered.length > 0 {
                        let whole = NSRange(location: 0, length: rendered.length)
                        rendered.addAttribute(DMKey.htmlInline, value: rawJoined, range: whole)
                        rendered.addAttribute(DMKey.htmlInlineID, value: UUID().uuidString, range: whole)
                        s.append(rendered)
                        i = close + 1
                        continue
                    }
                }
            }
            // 行内 HTML：独立 <img ...>
            if r.literal, !kind.isMonospaced,
               let img = RichHTML.renderImageTag(r.text, link: r.link, linkTitle: r.linkTitle ?? r.title, baseURL: baseURL) {
                let marked = NSMutableAttributedString(attributedString: img)
                let whole = NSRange(location: 0, length: marked.length)
                marked.addAttribute(DMKey.htmlInline, value: r.text, range: whole)
                marked.addAttribute(DMKey.htmlInlineID, value: UUID().uuidString, range: whole)
                s.append(marked)
                i += 1
                continue
            }
            // 普通文字中的 &nbsp;：在单页中显示为不换行空格，保存时无损还原为 &nbsp;
            let a = RichStyle.attributes(for: r, kind: kind)
            if !r.code, !r.literal, !kind.isMonospaced, kind != .summary, r.text.contains("&nbsp;") {
                var soft = a
                soft[DMKey.softBreak] = true
                for (k, part) in r.text.components(separatedBy: "\n").enumerated() {
                    if k > 0 { s.append(NSAttributedString(string: " ", attributes: soft)) }
                    let pieces = part.components(separatedBy: "&nbsp;")
                    for (pIdx, piece) in pieces.enumerated() {
                        if pIdx > 0 {
                            var nbspAttrs = a
                            nbspAttrs[DMKey.htmlInline] = "&nbsp;"
                            nbspAttrs[DMKey.htmlInlineID] = UUID().uuidString
                            s.append(NSAttributedString(string: "\u{00A0}", attributes: nbspAttrs))
                        }
                        if !piece.isEmpty {
                            s.append(NSAttributedString(string: piece, attributes: a))
                        }
                    }
                }
                i += 1
                continue
            }
            // 段落里的单个换行显示为空格
            var soft = a
            soft[DMKey.softBreak] = true
            for (k, part) in r.text.components(separatedBy: "\n").enumerated() {
                if k > 0 { s.append(NSAttributedString(string: " ", attributes: soft)) }
                s.append(NSAttributedString(string: part, attributes: a))
            }
            i += 1
        }
        return s
    }

    // MARK: 表格

    /// 表格占满正文栏，各列按固定比例分（见 columnWidths）。
    /// 不用系统的“按内容自动分列宽”：它的结果跟上次排版、当时多宽有关，窄的时候会把一列挤成一字一行，时好时坏
    static func makeTable(columns: Int) -> NSTextTable {
        let table = NSTextTable()
        table.numberOfColumns = max(columns, 1)
        table.collapsesBorders = true
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.setContentWidth(100, type: .percentageValueType)
        return table
    }

    /// 各列占的百分比：按这一列最长的文字算（中日韩文字按两个英文字宽）。
    /// 取平方根：字多的列宽一些，但字少的列（序号、“时长”）也留够地方放下表头，不会挤成一字一行
    static func columnWidths(_ rows: [[[MDRun]]], columns: Int) -> [CGFloat] {
        let weights = (0..<columns).map { c -> CGFloat in
            let longest = rows.map { row -> Int in
                guard c < row.count else { return 0 }
                return row[c].map(\.text).joined().unicodeScalars.reduce(0) { $0 + ($1.value >= 0x2E80 ? 2 : 1) }
            }.max() ?? 0
            return CGFloat(min(max(longest, 4), 60)).squareRoot()
        }
        let total = weights.reduce(0, +)
        return weights.map { $0 / total * 100 }
    }

    /// 表格列的对齐：Markdown 的 :--、:-:、--: ⇄ 单元格段落的对齐方式
    static func alignment(_ marker: String) -> NSTextAlignment {
        [":--": .left, ":-:": .center, "--:": .right][marker] ?? .natural
    }

    static func marker(_ alignment: NSTextAlignment) -> String {
        [NSTextAlignment.left: ":--", .center: ":-:", .right: "--:"][alignment] ?? "---"
    }

    /// width：这一列占表格宽度的百分比
    static func cellParagraph(table: NSTextTable, row: Int, column: Int, runs: [MDRun], baseURL: URL?,
                              alignment: NSTextAlignment = .natural, width: CGFloat) -> NSAttributedString {
        let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        block.setValue(width, type: .percentageValueType, for: .width)
        // 每格四边都画（表格合并相邻边框，不成双线）：只重画一格时也是完整的框，不靠邻格补线
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setBorderColor(RichStyle.tableBorderColor)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(12, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(9, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(9, type: .absoluteValueType, for: .padding, edge: .maxY)
        // 第一行是表头：加粗、浅色底
        var cellRuns = runs
        if row == 0 {
            block.backgroundColor = RichStyle.headerBackground
            cellRuns = runs.map { r in
                var r = r
                r.bold = true
                return r
            }
        }
        let p = NSMutableAttributedString(attributedString: paragraph(runsString(cellRuns, kind: .body, baseURL: baseURL, inCell: true),
                                                                      kind: .body, block: block))
        if alignment != .natural,
           let style = (p.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            style.alignment = alignment
            p.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: p.length))
        }
        return p
    }

    // MARK: 图片与分隔线

    static let maxImageWidth: CGFloat = 560   // 只用于找不到的图片的占位框

    /// 在线图片下载好或开关改变：只换图片本身（占位框 ⇄ 图片），文字、撤销记录都不动
    static func refreshRemoteImages(in storage: NSTextStorage, baseURL: URL?) {
        rebuildImages(in: storage, baseURL: baseURL, remoteOnly: true)
    }

    /// 按图片地址重新生成图片对象。导出 PDF 时复制的文档要用：和编辑区共用图片对象会被打印排版改掉（动图停住、尺寸变 A4）
    static func rebuildImages(in storage: NSTextStorage, baseURL: URL?, remoteOnly: Bool = false) {
        let ns = storage.string as NSString
        var jobs: [(Int, NSAttributedString)] = []
        // 逐个字符看：相邻两张同一地址的图片各有自己的大小和说明，不能当成一张
        storage.enumerateAttribute(DMKey.image, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let path = value as? String, !remoteOnly || RemoteImages.isRemote(path) else { return }
            for i in range.location..<NSMaxRange(range) where ns.character(at: i) == 0xFFFC {
                var a = storage.attributes(at: i, effectiveRange: nil)
                // 已经显示出来的在线图片不再去取：被清出缓存的会重新下载，下完又挤掉别的，一直循环
                if remoteOnly, RemoteImages.enabled, (a[.attachment] as? NSTextAttachment)?.attachmentCell is ImageAttachmentCell { continue }
                let fresh = imageString(path: path, alt: a[DMKey.alt] as? String ?? "", title: a[DMKey.title] as? String,
                                        link: a[DMKey.link] as? String, linkTitle: a[DMKey.linkTitle] as? String,
                                        htmlWidth: a[DMKey.imageWidth] as? String, htmlHeight: a[DMKey.imageHeight] as? String, baseURL: baseURL)
                guard let attachment = fresh.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment else { continue }
                // 已显示的在线图片被系统清出缓存时会拿到占位框：保留原来的图片，开关关掉时才换回占位框
                if attachment.attachmentCell is PlaceholderAttachmentCell, RemoteImages.enabled,
                   (a[.attachment] as? NSTextAttachment)?.attachmentCell is ImageAttachmentCell { continue }
                a[.attachment] = attachment
                jobs.append((i, NSAttributedString(string: "\u{FFFC}", attributes: a)))
            }
        }
        guard !jobs.isEmpty else { return }
        // 按“改了字”通知排版（长度不变，撤销记录的位置仍然对）：表格里图片变高时整行一起重排
        storage.beginEditing()
        for (i, s) in jobs { storage.replaceCharacters(in: NSRange(location: i, length: 1), with: s) }
        storage.endEditing()
    }

    static func imageString(path: String, alt: String, title: String? = nil, link: String? = nil, linkTitle: String? = nil,
                            htmlWidth: String? = nil, htmlHeight: String? = nil, baseURL: URL?) -> NSAttributedString {
        var image: NSImage?
        let lower = path.lowercased()
        let embedded = lower.hasPrefix("data:")
        if embedded {
            image = URL(string: path).flatMap { try? Data(contentsOf: $0) }.flatMap { NSImage(data: $0) }
        // 在线图片为保护隐私默认不加载；设置里打开“显示在线图片”后在后台下载
        } else if RemoteImages.isRemote(path) {
            image = RemoteImages.image(for: path)
        } else if !path.isEmpty {
            image = NSImage(contentsOf: URL(fileURLWithPath: path.removingPercentEncoding ?? path, relativeTo: baseURL))
        }
        var marks: [NSAttributedString.Key: Any] = [DMKey.image: path, DMKey.alt: alt]
        marks[DMKey.title] = title
        marks[DMKey.link] = link
        marks[DMKey.linkTitle] = linkTitle
        marks[DMKey.imageWidth] = htmlWidth
        marks[DMKey.imageHeight] = htmlHeight
        marks[DMKey.imageID] = UUID().uuidString
        guard let loaded = image, loaded.size.width > 0, loaded.size.height > 0 else {
            // 找不到或没下载的图片：显示虚线占位框（整块，不会被折行拆开），保存时仍写回原来的图片地址
            let base = RichStyle.baseFont(for: .body)
            let name = alt.isEmpty ? (embedded ? "data:" : (path as NSString).lastPathComponent) : alt
            let label = RemoteImages.isRemote(path) ? String(localized: "在线图片未加载：\(name)") : String(localized: "找不到图片：\(name)")
            let attachment = NSTextAttachment()
            // 找不到的本地图片写了宽或高：和快速查看一样，按图片原本的大小留出一个框
            let sized = !RemoteImages.isRemote(path) && (htmlWidth?.isEmpty == false || htmlHeight?.isEmpty == false)
                ? fittedImageSize(natural: NSSize(width: 4, height: 3), htmlWidth: htmlWidth, htmlHeight: htmlHeight, cap: maxImageWidth) : nil
            let cell = PlaceholderAttachmentCell(label: sized == nil ? label : name, font: base.withSize(base.pointSize * 0.85),
                                                 frameSize: sized?.0, widthFraction: sized?.1)
            cell.setAccessibilityLabel(label)   // 旁白读出“找不到图片：…”
            attachment.attachmentCell = cell
            let s = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
            s.addAttributes(marks, range: NSRange(location: 0, length: s.length))
            return s
        }
        let attachment = NSTextAttachment()
        // 按最大位图表示的像素尺寸计算，无位图表示时退回 loaded.size
        let natural: NSSize
        if let rep = loaded.representations
            .compactMap({ $0 as? NSBitmapImageRep })
            .filter({ $0.pixelsWide > 0 && $0.pixelsHigh > 0 })
            .max(by: { Double($0.pixelsWide) * Double($0.pixelsHigh) < Double($1.pixelsWide) * Double($1.pixelsHigh) }) {
            natural = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else {
            natural = loaded.size
        }
        let (size, widthFraction) = fittedImageSize(natural: natural, htmlWidth: htmlWidth, htmlHeight: htmlHeight)
        let cell = ImageAttachmentCell(image: loaded, size: size, widthFraction: widthFraction)
        attachment.attachmentCell = cell
        let s = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        s.addAttributes(marks, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// 图片显示大小，和 GitHub 一样：没写宽高按原图大小；宽度写了像素照写的、写了百分比按正文宽的百分比；只写高度当作最大高度。
    /// 最宽不超过正文宽（排版时在 ImageAttachmentCell 里按当前栏宽再缩）。cap 只给占位框用
    private static func fittedImageSize(natural: NSSize, htmlWidth: String?, htmlHeight: String?, cap placeholderCap: CGFloat? = nil) -> (NSSize, CGFloat?) {
        let ratio = natural.height / max(natural.width, 1)
        let cap = placeholderCap ?? .greatestFiniteMagnitude
        if let rawW = htmlWidth?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawW.isEmpty {
            if rawW.hasSuffix("%"), let pct = Double(rawW.dropLast().trimmingCharacters(in: .whitespaces)),
               pct > 0, pct <= 100 {
                let frac = CGFloat(pct / 100)
                let w = max(40, ((placeholderCap ?? natural.width) * frac).rounded())   // 排版时再按栏宽算
                return (NSSize(width: w, height: max(1, (w * ratio).rounded())), frac)
            }
            if let px = parsePixelValue(rawW) {
                let w = min(max(px, 16), cap)
                let h = htmlHeight.flatMap(parsePixelValue).map { max(16, min($0, cap * 2)) } ?? max(1, (w * ratio).rounded())
                return (NSSize(width: w, height: h), nil)
            }
        }
        if let h = htmlHeight.flatMap(parsePixelValue) {
            // 只写高度：GitHub 当作最大高度，原图更矮就按原图，更高就等比缩到这个高度
            if placeholderCap == nil {
                let scale = min(1, h / max(natural.height, 1))
                return (NSSize(width: max(1, (natural.width * scale).rounded()), height: max(1, (natural.height * scale).rounded())), nil)
            }
            // 占位框没有原图，按写的高度画
            let clampedH = max(16, min(h, cap * 2))
            let w = min(cap, max(16, (clampedH / max(ratio, 0.01)).rounded()))
            return (NSSize(width: w, height: max(1, (w * ratio).rounded())), nil)
        }
        let scale = min(1, cap / max(natural.width, 1))
        return (NSSize(width: natural.width * scale, height: natural.height * scale), nil)
    }

    private static func parsePixelValue(_ raw: String) -> CGFloat? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasSuffix("px") { t = String(t.dropLast(2)).trimmingCharacters(in: .whitespaces) }
        guard let v = Double(t), v > 0 else { return nil }
        return CGFloat(v)
    }

    // MARK: 公式

    static func isInlineMath(_ text: String) -> Bool {
        text.count >= 3 && text.hasPrefix("$") && text.hasSuffix("$") && !text.hasPrefix("$$")
            || text.count >= 5 && text.hasPrefix("\\(") && text.hasSuffix("\\)")
    }

    static func isMathBlock(_ text: String) -> Bool { MarkdownCodec.isMathBlock(text) }

    /// 公式显示为一张图片（一个字符），保存时写回原文
    static func mathString(_ source: String, display: Bool, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let font = (attributes[.font] as? NSFont) ?? RichStyle.baseFont(for: .body)
        let attachment = NSTextAttachment()
        attachment.attachmentCell = MathAttachmentCell(source: source, display: display, font: font)
        let s = NSMutableAttributedString(attachment: attachment)
        var a = attributes
        a[DMKey.math] = source
        a[DMKey.literal] = nil
        a[.foregroundColor] = nil
        s.addAttributes(a, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// 公式块：单独一段、居中
    static func mathBlockParagraph(_ source: String) -> NSAttributedString {
        let p = NSMutableAttributedString(attributedString: paragraph(
            mathString(source, display: true, attributes: RichStyle.attributes(for: MDRun(), kind: .body)), kind: .raw))
        let style = (RichStyle.paragraphStyle(.body).mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.alignment = .center
        p.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: p.length))
        return p
    }

    /// 复制粘贴后：按原文重建公式、图片和分隔线（剪贴板里不存图片本身）
    static func restoringAttachments(_ source: NSAttributedString, baseURL: URL?) -> NSAttributedString {
        let s = NSMutableAttributedString(attributedString: source)
        let whole = NSRange(location: 0, length: s.length)
        // 行内 HTML 换新编号：保存时同一编号只写一次，粘贴出的副本用旧编号会被当成重复丢掉。
        // 展示型 HTML 块、代码块同理：贴在原块旁边时会被当成同一块
        var freshIDs: [String: String] = [:]
        for key in [DMKey.htmlInlineID, DMKey.htmlBlockID, DMKey.codeBlock] {
            s.enumerateAttribute(key, in: whole) { value, range, _ in
                guard let old = value as? String else { return }
                let new = freshIDs[old] ?? UUID().uuidString
                freshIDs[old] = new
                s.addAttribute(key, value: new, range: range)
            }
        }
        var jobs: [(NSRange, NSAttributedString)] = []
        var lastImageID: String?
        s.enumerateAttributes(in: whole, options: []) { a, range, _ in
            if let math = a[DMKey.math] as? String {
                // 每个公式一个字符
                for i in 0..<range.length {
                    jobs.append((NSRange(location: range.location + i, length: 1),
                                 mathString(math, display: isMathBlock(math), attributes: a)))
                }
            } else if let path = a[DMKey.image] as? String {
                // 同一张图片的占位文字可能分成几段属性（如末尾字距）：并成一段，只重建一次
                let id = a[DMKey.imageID] as? String
                if let id, id == lastImageID, let last = jobs.last, NSMaxRange(last.0) == range.location {
                    jobs[jobs.count - 1].0.length += range.length
                    return
                }
                lastImageID = id
                let image = NSMutableAttributedString(attributedString: imageString(path: path, alt: (a[DMKey.alt] as? String) ?? "",
                                                                                         title: a[DMKey.title] as? String, link: a[DMKey.link] as? String,
                                                                                         linkTitle: a[DMKey.linkTitle] as? String,
                                                                                         htmlWidth: a[DMKey.imageWidth] as? String,
                                                                                         htmlHeight: a[DMKey.imageHeight] as? String, baseURL: baseURL))
                var rest = a
                rest[.attachment] = nil
                for (k, v) in rest where image.attribute(k, at: 0, effectiveRange: nil) == nil {
                    image.addAttribute(k, value: v, range: NSRange(location: 0, length: image.length))
                }
                jobs.append((range, image))
            } else if a[DMKey.rule] != nil, (s.string as NSString).substring(with: range).contains("\u{FFFC}") {
                let rule = NSMutableAttributedString(attributedString: ruleAttachment())
                rule.addAttributes(a, range: NSRange(location: 0, length: rule.length))
                let ns = s.string as NSString
                let at = ns.range(of: "\u{FFFC}", range: range)
                jobs.append((at, rule))
            }
        }
        for (range, value) in jobs.reversed() { s.replaceCharacters(in: range, with: value) }
        return s
    }

    /// 分隔线占位（透明）。线本身由 RichLayoutManager 按整行宽度画出，与正文、代码块左右对齐。
    static func ruleAttachment() -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: NSSize(width: 1, height: 9), flipped: false) { _ in true }
        return NSAttributedString(attachment: attachment)
    }

    // MARK: - 富文本 → Markdown

    static func markdown(from storage: NSAttributedString) -> String {
        MarkdownCodec.serialize(blocks(from: storage))
    }

    private enum Item {
        case line(MDLine)
        case code(String, String, listGap: Bool?, id: String?)
        case raw(String, id: String?)
        case htmlRaw(String, id: String?)
        case rule
        case summary(String, open: Bool)
        case math(String)
        case cell(NSTextTable, Int, Int, [MDRun], NSTextAlignment)
    }

    private struct Entry {
        var item: Item
        let inDetails: Bool
        var quoteID: String? = nil
        var keepEmpty = false   // 原文的 &nbsp;：在末尾也不去掉
    }

    static func blocks(from storage: NSAttributedString) -> [MDBlock] {
        MarkdownCodec.lacksBold = RichStyle.lacksBold   // 保存时和原文比较也按编辑器的字体算
        let ns = storage.string as NSString
        var seen: Set<String> = []
        var items: [Entry] = []
        var index = 0
        while index < ns.length {
            // 只按换行（\n、段落分隔符）分段：原文段落里单独的 \r（老式 Mac 换行）不算分段，否则没改也被拆成两段
            var end = index
            while end < ns.length {
                let c = ns.character(at: end)
                end += 1
                if c == 0x0A || c == 0x2029 { break }
            }
            let para = NSRange(location: index, length: end - index)
            index = end
            var content = para
            if content.length > 0, [0x0A, 0x2029].contains(ns.character(at: NSMaxRange(content) - 1)) {
                content.length -= 1
            }
            let attrs = para.length > 0 ? storage.attributes(at: para.location, effectiveRange: nil) : [:]
            if attrs[DMKey.codeGap] != nil, content.length == 0 { continue }
            let inDetails = attrs[DMKey.inDetails] != nil
            // 分隔线、公式块那一行里又打了字：字单独成段，分隔线和公式都不丢
            if let at = blockAttachment(storage, ns, content), content.length > 1 {
                let before = NSRange(location: content.location, length: at.location - content.location)
                let after = NSRange(location: NSMaxRange(at), length: NSMaxRange(content) - NSMaxRange(at))
                if before.length > 0 { items.append(Entry(item: .line(MDLine(kind: .body, runs: runs(storage, &seen, before))), inDetails: inDetails)) }
                let source = storage.attribute(DMKey.math, at: at.location, effectiveRange: nil) as? String
                items.append(Entry(item: source.map { .math($0) } ?? .rule, inDetails: inDetails))
                if after.length > 0 { items.append(Entry(item: .line(MDLine(kind: .body, runs: runs(storage, &seen, after))), inDetails: inDetails)) }
                continue
            }
            let item = classify(storage, ns, content: content, attrs: attrs, seen: &seen)
            // 提示框的标题要单独一行才算提示框：这一行里打的别的字另起一行，放进提示框的内容里
            if case .line(let l) = item, l.kind == .quote, l.runs.count > 1,
               hasCallout(storage, content),
               let h = l.runs.firstIndex(where: { $0.literal && MDCallout(header: $0.text) != nil }) {
                var rest = l.runs
                let header = rest.remove(at: h)
                let id = attrs[DMKey.quoteBlock] as? String
                items.append(Entry(item: .line(MDLine(kind: .quote, runs: [header])), inDetails: inDetails, quoteID: id))
                if rest.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty || $0.image != nil }) {
                    items.append(Entry(item: .line(MDLine(kind: .quote, runs: rest)), inDetails: inDetails, quoteID: id))
                }
                continue
            }
            items.append(Entry(item: item, inDetails: inDetails, quoteID: attrs[DMKey.quoteBlock] as? String,
                               keepEmpty: attrs[DMKey.keepEmpty] != nil))
        }
        // 相邻两段引用编号不同：原来是空行隔开的两段，保存时不能连成一段
        var runID: String?   // 这一串相邻引用里最近的编号（新打的行没有编号）
        for k in items.indices {
            if k > 0, items[k - 1].inDetails != items[k].inDetails { runID = nil }   // 折叠块里外不是同一段引用
            guard case .line(var l) = items[k].item, l.kind == .quote else { runID = nil; continue }
            if let b = items[k].quoteID {
                if let a = runID, a != b {
                    l.quoteStart = true
                    items[k].item = .line(l)
                }
                runID = b
            }
        }
        // 末尾的空段落没有意义，不写入文件
        while let last = items.last {
            guard case .line(let l) = last.item, l.kind == .body, !last.inDetails, !last.keepEmpty,
                  l.runs.allSatisfy({ $0.text.isEmpty && $0.image == nil }) else { break }
            items.removeLast()
        }
        return group(items)
    }

    /// 段落内是否带有无标题提示框标记
    private static func hasCallout(_ storage: NSAttributedString, _ content: NSRange) -> Bool {
        var found = false
        storage.enumerateAttribute(DMKey.callout, in: content, options: []) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// 段落里的分隔线或公式块（占一个字符）
    private static func blockAttachment(_ storage: NSAttributedString, _ ns: NSString, _ content: NSRange) -> NSRange? {
        var found: NSRange?
        let text = ns.substring(with: content) as NSString
        var from = 0
        while found == nil {
            let r = text.range(of: "\u{FFFC}", range: NSRange(location: from, length: text.length - from))
            guard r.location != NSNotFound else { break }
            let at = NSRange(location: content.location + r.location, length: 1)
            let a = storage.attributes(at: at.location, effectiveRange: nil)
            if a[DMKey.rule] != nil || (a[DMKey.math] as? String).map(isMathBlock) == true { found = at }
            from = NSMaxRange(r)
        }
        return found
    }

    /// 段落的样式（以段落第一个字符的属性为准）
    static func kind(of a: [NSAttributedString.Key: Any]) -> RichKind {
        if a[DMKey.rule] != nil { return .rule }
        if a[DMKey.summary] != nil { return .summary }
        if let lang = a[DMKey.code] as? String { return .code(lang) }
        if a[DMKey.raw] != nil { return .raw }
        if let level = a[DMKey.heading] as? Int { return .heading(level) }
        if let state = a[DMKey.task] as? Int { return .task((a[DMKey.depth] as? Int) ?? 0, state == 2) }
        if let list = a[DMKey.list] as? String {
            let depth = (a[DMKey.depth] as? Int) ?? 0
            return list == "ordered" ? .ordered(depth) : .bullet(depth)
        }
        if a[DMKey.quote] != nil { return .quote }
        return .body
    }

    static func tableBlock(of a: [NSAttributedString.Key: Any]) -> NSTextTableBlock? {
        (a[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
    }

    private static func classify(_ storage: NSAttributedString, _ ns: NSString, content: NSRange,
                                 attrs: [NSAttributedString.Key: Any], seen: inout Set<String>) -> Item {
        if let html = attrs[DMKey.htmlRaw] as? String {
            return .htmlRaw(html, id: attrs[DMKey.htmlBlockID] as? String)
        }
        if let block = tableBlock(of: attrs) {
            return .cell(block.table, block.startingRow, block.startingColumn, runs(storage, &seen, content),
                         (attrs[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .natural)
        }
        let k = kind(of: attrs)
        if k == .raw, let source = attrs[DMKey.math] as? String { return .math(source) }
        switch k {
        case .rule:
            // 只带分隔线标记、没有那条线的段落不是分隔线（否则存出一条屏幕上看不到的线）
            guard ns.substring(with: content).contains("\u{FFFC}") else { return .line(MDLine(kind: .body, runs: runs(storage, &seen, content))) }
            return .rule
        case .code(let lang):
            return .code(lang, plainText(ns, content), listGap: attrs[DMKey.listCode] as? Bool, id: attrs[DMKey.codeBlock] as? String)
        case .raw:
            return .raw(plainText(ns, content), id: attrs[DMKey.codeBlock] as? String)
        case .summary:
            return .summary(plainText(ns, content), open: attrs[DMKey.detailsOpen] != nil)
        case .task:
            // 去掉方框（光标在方框前打了字时，方框不在最前面）
            let text = ns.substring(with: content) as NSString
            var box = text.range(of: RichStyle.taskTodo)
            let done = text.range(of: RichStyle.taskDone)
            if box.location == NSNotFound || (done.location != NSNotFound && done.location < box.location) { box = done }
            guard box.location != NSNotFound else {
                return .line(MDLine(kind: k.lineKind, runs: runs(storage, &seen, content), start: attrs[DMKey.start] as? Int))
            }
            if NSMaxRange(box) < text.length, text.substring(with: NSRange(location: NSMaxRange(box), length: 1)) == " " { box.length += 1 }
            let before = NSRange(location: content.location, length: box.location)
            let after = NSRange(location: content.location + NSMaxRange(box), length: content.length - NSMaxRange(box))
            let head = runs(storage, &seen, before)
            return .line(MDLine(kind: k.lineKind, runs: head + runs(storage, &seen, after), start: attrs[DMKey.start] as? Int))
        default:
            return .line(MDLine(kind: k.lineKind, runs: runs(storage, &seen, content), start: attrs[DMKey.start] as? Int))
        }
    }

    private static func plainText(_ ns: NSString, _ range: NSRange) -> String {
        ns.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    /// seen：整篇里已经写过的图片编号。在找不到的图片的占位文字中间按回车会把它分到两段，同一张图也只写一次
    static func runs(_ storage: NSAttributedString, _ seen: inout Set<String>, _ range: NSRange) -> [MDRun] {
        guard range.length > 0 else { return [] }
        let ns = storage.string as NSString
        var out: [MDRun] = []
        var seenPaths: Set<String> = []   // 没有编号的图片（旧剪贴板内容）按路径算，只在同一段里去重
        var calloutDone = false            // 提示框标题同理
        var emojiRuns: [Int] = []          // 用表情字体显示的片段
        storage.enumerateAttributes(in: range, options: []) { a, sub, _ in
            if let htmlInline = a[DMKey.htmlInline] as? String {
                let fresh = (a[DMKey.htmlInlineID] as? String).map { seen.insert($0).inserted } ?? true
                guard fresh else { return }
                if htmlInline == "&nbsp;" {
                    out.append(makeRun(text: a[DMKey.inlineCode] != nil ? "\u{00A0}" : "&nbsp;", attributes: a))   // 代码里实体不还原：写成不断行空格本身
                } else {
                    var r = MDRun(text: htmlInline)
                    r.literal = true
                    // [<img …>](链接)：链接在外面的 Markdown 里；<a href> 自己带着链接，不再套一层
                    if !htmlInline.lowercased().hasPrefix("<a"), let link = a[DMKey.link] as? String {
                        r.link = link
                        r.title = a[DMKey.linkTitle] as? String
                    }
                    out.append(r)
                }
                return
            }
            if let header = a[DMKey.callout] as? String {
                // 标题文字被拆成几段（改了其中一个字的格式、在中间打了字）时也只写一次
                if calloutDone { return }
                calloutDone = true
                var r = MDRun(text: header)
                r.literal = true
                out.append(r)
                return
            }
            if let source = a[DMKey.math] as? String {
                // 每个公式是一个字符；相邻的相同公式各写一次
                for _ in 0..<sub.length {
                    var r = MDRun(text: source, link: a[DMKey.link] as? String)
                    r.title = r.link == nil ? nil : a[DMKey.title] as? String
                    r.literal = true
                    out.append(r)
                }
                return
            }
            if let src = a[DMKey.image] as? String {
                // 同一张图片（或其占位文字）只写一次；没有编号的（旧剪贴板内容）按路径算
                let fresh = (a[DMKey.imageID] as? String).map { seen.insert($0).inserted } ?? seenPaths.insert(src).inserted
                guard fresh else { return }
                var r = MDRun(text: (a[DMKey.alt] as? String) ?? "")
                r.image = src
                r.title = a[DMKey.title] as? String
                r.link = a[DMKey.link] as? String
                r.linkTitle = a[DMKey.linkTitle] as? String
                out.append(r)
                return
            }
            var text = ns.substring(with: sub)
                .replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !text.isEmpty else { return }
            if a[DMKey.softBreak] != nil { text = text.replacingOccurrences(of: " ", with: "\n") }
            if (a[.font] as? NSFont)?.familyName == "Apple Color Emoji" { emojiRuns.append(out.count) }
            out.append(makeRun(text: text, attributes: a))
        }
        MarkdownCodec.lacksBold = RichStyle.lacksBold
        out = MarkdownCodec.emojiBold(out, fontEmoji: Set(emojiRuns))
        // 原样写着 [!NOTE] 的一行字（引用中间那行）不是提示框标题：和读入时一样拆成两段，保存时不另起一段引用
        if !calloutDone, out.count == 1, out[0].literal, MDCallout(header: out[0].text) != nil {
            var rest = out[0]
            rest.text = String(rest.text.dropFirst(2))
            out[0].text = "[!"
            out.append(rest)
        }
        return out
    }

    /// 从富文本属性提取行内格式，供普通文字与 &nbsp; 共用
    private static func makeRun(text: String, attributes a: [NSAttributedString.Key: Any]) -> MDRun {
        var r = MDRun(text: text)
        r.bold = RichStyle.isBold(a[.font] as? NSFont)
        r.italic = ((a[.obliqueness] as? Double) ?? 0) != 0
        r.underline = ((a[.underlineStyle] as? Int) ?? 0) != 0
        r.strike = ((a[.strikethroughStyle] as? Int) ?? 0) != 0
        r.highlight = a[DMKey.highlight] != nil
        let shift = (a[.superscript] as? Int) ?? 0
        r.sup = shift > 0
        r.sub = shift < 0 || shift == 2
        r.kbd = a[DMKey.kbd] != nil
        r.code = a[DMKey.inlineCode] != nil
        r.literal = a[DMKey.literal] != nil
        r.link = a[DMKey.link] as? String
        if r.link != nil {
            r.title = a[DMKey.title] as? String
            r.underline = a[DMKey.underline] != nil   // 链接本身显示为带下划线，只算用户加的（<u>）
        }
        return r
    }

    private static func group(_ entries: [Entry]) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var seenHTMLBlocks: Set<String> = []
        var i = 0
        while i < entries.count {
            let zone = entries[i].inDetails
            // 连续、且同在（或同不在）折叠块中的项目
            func next(_ k: Int) -> Item? { k < entries.count && entries[k].inDetails == zone ? entries[k].item : nil }
            switch entries[i].item {
            case .summary(let title, let open):
                var body: [Entry] = []
                i += 1
                while i < entries.count && entries[i].inDetails {
                    body.append(Entry(item: entries[i].item, inDetails: false, keepEmpty: entries[i].keepEmpty))
                    i += 1
                }
                // 内容末尾的空段落（表格后为放光标补的）不写入文件，否则会保存成 &nbsp;
                while let last = body.last, !last.keepEmpty, case .line(let l) = last.item, l.kind == .body,
                      l.runs.allSatisfy({ $0.text.isEmpty && $0.image == nil }) {
                    body.removeLast()
                }
                blocks.append(.details(summary: title, body: group(body), open: open))
            case .line(let l):
                blocks.append(.line(l))
                i += 1
            case .rule:
                blocks.append(.rule)
                i += 1
            case .math(let source):
                blocks.append(.raw(source))
                i += 1
            case .code(let lang, _, let listGap, let id):
                var lines: [String] = []
                var current = id   // 刚设成代码块的段落没有编号：算进紧挨着的代码块，屏幕上它们也连在一起
                while let item = next(i) {
                    // 没有编号的只接同一语言的：语言不同一定是另一块
                    guard case .code(let otherLang, let text, _, let other) = item,
                          current != nil && other != nil ? other == current : otherLang == lang else { break }
                    current = current ?? other
                    lines.append(text)
                    i += 1
                }
                blocks.append(.code(lang: lang, lines: lines, listGap: listGap))
            case .raw:
                var lines: [String] = []
                var current: String?
                while let item = next(i) {
                    // 编号不同的是另一段原样内容（与代码块相同）；没有编号的（新打的）接着上一段
                    guard case .raw(let text, let id) = item, id == current || id == nil || current == nil else { break }
                    current = current ?? id
                    lines.append(text)
                    i += 1
                }
                blocks.append(.raw(lines.joined(separator: "\n")))
            case .htmlRaw(let source, let id):
                i += 1
                if let id {
                    while let item = next(i), case .htmlRaw(_, let nextID) = item, nextID == id {
                        i += 1
                    }
                    // 块被插进来的内容隔开时，后半截还是同一块：原 HTML 只写一次
                    guard seenHTMLBlocks.insert(id).inserted else { continue }
                }
                blocks.append(.raw(source))
            case .cell(let table, _, _, _, _):
                var cells: [(row: Int, col: Int, runs: [MDRun])] = []
                var aligns: [Int: NSTextAlignment] = [:]   // 按表头一行的对齐方式保存
                while let item = next(i) {
                    guard case .cell(let t, let r, let c, let rs, let a) = item, t === table else { break }
                    cells.append((r, c, rs))
                    if r == 0 { aligns[c] = a }
                    i += 1
                }
                let rows = (cells.map { $0.row }.max() ?? -1) + 1
                let cols = max(table.numberOfColumns, (cells.map { $0.col }.max() ?? -1) + 1)
                var grid = Array(repeating: Array(repeating: [MDRun](), count: cols), count: rows)
                for cell in cells where cell.row >= 0 && cell.col >= 0 {
                    // 跨格选中后打字，一格里会有好几段：用换行连起来，不能后一段盖掉前一段
                    let had = grid[cell.row][cell.col]
                    grid[cell.row][cell.col] = had.isEmpty || cell.runs.isEmpty ? had + cell.runs : had + [MDRun(text: "\u{2028}")] + cell.runs
                }
                blocks.append(.table(grid, align: (0..<cols).map { marker(aligns[$0] ?? .natural) }))
            }
        }
        return blocks
    }
}

/// 没显示出来的图片。在线图片和不知道大小的本地图片：虚线圆角框加一行灰字；
/// 写了宽或高的本地图片：和快速查看一样，按原本的大小画一个细边框，左上角写说明、中间一个问号
final class PlaceholderAttachmentCell: NSTextAttachmentCell {
    let label: String
    let labelFont: NSFont
    /// 原本的大小（来自 HTML 的 width / height）；nil 时是一行高的小框
    let frameSize: NSSize?
    let widthFraction: CGFloat?
    private static let padding = NSSize(width: 8, height: 3)
    private static let gap: CGFloat = 3   // 框外左右各留的空隙：相邻的框不贴在一起

    init(label: String, font: NSFont, frameSize: NSSize? = nil, widthFraction: CGFloat? = nil) {
        self.label = label
        self.labelFont = font
        self.frameSize = frameSize
        self.widthFraction = widthFraction
        super.init()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 文字区可用的宽度（排版时更新）：框不超过它
    private var maxWidth: CGFloat = .greatestFiniteMagnitude

    private var textAttributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return [.font: labelFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style]
    }

    override func cellSize() -> NSSize {
        if let size = frameSize {
            let width = widthFraction.map { min(maxWidth, (maxWidth * $0).rounded(.down) - ($0 < 0.99 ? 4 : 0)) } ?? min(size.width, maxWidth)
            let w = max(40, width.isFinite ? width : size.width)
            return NSSize(width: w, height: max(24, (size.height * w / max(size.width, 1)).rounded()))
        }
        let text = (label as NSString).size(withAttributes: textAttributes)
        let width = ceil(text.width) + 2 * (Self.padding.width + Self.gap)
        return NSSize(width: min(width, maxWidth), height: ceil(text.height) + 2 * Self.padding.height)
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let pad = textContainer.lineFragmentPadding * 2
        let available = lineFrag.width > 0 ? lineFrag.width - pad : textContainer.size.width - pad
        maxWidth = max(60, available)
        return super.cellFrame(for: textContainer, proposedLineFragment: lineFrag, glyphPosition: position, characterIndex: charIndex)
    }

    override func cellBaselineOffset() -> NSPoint {
        frameSize == nil ? NSPoint(x: 0, y: labelFont.descender - Self.padding.height) : .zero
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let flipped = controlView?.isFlipped ?? true
        let textHeight = ceil((label as NSString).size(withAttributes: textAttributes).height)
        if frameSize != nil {
            let box = cellFrame.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
            path.lineWidth = 1
            NSColor.separatorColor.setStroke()
            path.stroke()
            let y = flipped ? cellFrame.minY + 6 : cellFrame.maxY - 6 - textHeight
            let textRect = NSRect(x: cellFrame.minX + 8, y: y, width: max(0, cellFrame.width - 16), height: textHeight)
            (label as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: textAttributes)
            if cellFrame.height >= 60, let mark = NSImage(systemSymbolName: "questionmark.square", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 18, weight: .regular).applying(.init(paletteColors: [.tertiaryLabelColor]))) {
                let s = mark.size
                mark.draw(in: NSRect(x: cellFrame.midX - s.width / 2, y: cellFrame.midY - s.height / 2, width: s.width, height: s.height),
                          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return
        }
        let box = cellFrame.insetBy(dx: Self.gap + 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        path.lineWidth = 1
        path.setLineDash([3, 2], count: 2, phase: 0)
        NSColor.separatorColor.setStroke()
        path.stroke()
        let y = flipped ? cellFrame.minY + Self.padding.height : cellFrame.maxY - Self.padding.height - textHeight
        let textRect = NSRect(x: cellFrame.minX + Self.gap + Self.padding.width, y: y,
                              width: max(0, cellFrame.width - 2 * (Self.gap + Self.padding.width)), height: textHeight)
        (label as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: textAttributes)
    }
}

/// 单页中的图片（支持圆角、细边框、容器自适应缩放、HTML 百分比并排以及 GIF 动图自动播放）
final class ImageAttachmentCell: NSTextAttachmentCell {
    private let maxSize: NSSize
    private let widthFraction: CGFloat?
    private var fittedSize: NSSize
    private weak var layoutManager: NSLayoutManager?
    private var lastCharIndex = 0
    private weak var bitmapRep: NSBitmapImageRep?
    private var frameCount = 1
    private var currentFrame = 0
    private var timer: Timer?

    init(image: NSImage, size: NSSize, widthFraction: CGFloat? = nil) {
        self.maxSize = size
        self.widthFraction = widthFraction
        self.fittedSize = size
        super.init(imageCell: image)
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           let count = rep.value(forProperty: .frameCount) as? Int, count > 1 {
            bitmapRep = rep
            frameCount = count
            scheduleNextFrame()
        }
    }

    required init(coder: NSCoder) { fatalError("不支持") }

    deinit {
        timer?.invalidate()
    }

    private func scheduleNextFrame() {
        guard let rep = bitmapRep, frameCount > 1 else { return }
        let rawDuration = (rep.value(forProperty: .currentFrameDuration) as? Double) ?? 0.1
        let delay = rawDuration >= 0.02 ? rawDuration : 0.1
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceFrame() }
        }
    }

    @MainActor private func advanceFrame() {
        guard let rep = bitmapRep else { return }
        // 若附件已从活动窗口或排版器卸载（如窗口关闭、重排后旧副本退入 Undo 栈），停止动画定时器
        if let lm = layoutManager, lm.textStorage == nil || (lm.firstTextView != nil && lm.firstTextView?.window == nil) {
            timer?.invalidate()
            timer = nil
            return
        }
        // 图已被删掉（还留在撤销记录里）：停掉，不再每帧整篇找它；撤销放回来、重新排版时 cellFrame 再启动
        guard refreshDisplay() else {
            timer?.invalidate()
            timer = nil
            return
        }
        currentFrame = (currentFrame + 1) % frameCount
        rep.setProperty(.currentFrame, withValue: currentFrame)
        scheduleNextFrame()
    }

    /// 重画这张图；图已不在文字里时返回 false
    @MainActor private func refreshDisplay() -> Bool {
        guard let lm = layoutManager, let storage = lm.textStorage, let attachment else { return false }
        if lastCharIndex >= 0, lastCharIndex < storage.length,
           (storage.attribute(.attachment, at: lastCharIndex, effectiveRange: nil) as? NSTextAttachment) === attachment {
            lm.invalidateDisplay(forCharacterRange: NSRange(location: lastCharIndex, length: 1))
            return true
        }
        var found = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard (value as? NSTextAttachment) === attachment else { return }
            lastCharIndex = range.location
            lm.invalidateDisplay(forCharacterRange: range)
            found = true
            stop.pointee = true
        }
        return found
    }

    override func cellSize() -> NSSize {
        NSSize(width: fittedSize.width, height: fittedSize.height + 8)
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        layoutManager = textContainer.layoutManager
        lastCharIndex = charIndex
        if timer == nil, frameCount > 1, bitmapRep != nil { scheduleNextFrame() }
        let pad = textContainer.lineFragmentPadding * 2
        let containerAvail = max(40, (textContainer.size.width > 0 ? textContainer.size.width - pad : maxSize.width))
        if let frac = widthFraction {
            // 按容器宽度比例缩放，留出少许列间距以支持 49% 双图同行并排
            let gap: CGFloat = frac < 0.99 ? 4 : 0
            let targetW = max(40, min(containerAvail, (containerAvail * frac).rounded(.down) - gap))
            let ratio = maxSize.height / max(maxSize.width, 1)
            fittedSize = NSSize(width: targetW, height: max(1, (targetW * ratio).rounded()))
        } else {
            let fragAvail = lineFrag.width > 0 ? lineFrag.width - pad : containerAvail
            let avail = max(40, min(containerAvail, fragAvail))
            let scale = min(1, avail / max(maxSize.width, 1))
            fittedSize = NSSize(width: (maxSize.width * scale).rounded(), height: (maxSize.height * scale).rounded())
        }
        return super.cellFrame(for: textContainer, proposedLineFragment: lineFrag, glyphPosition: position, characterIndex: charIndex)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        guard let image else { return }
        let drawW = max(1, cellFrame.width)
        let drawH = max(1, cellFrame.height - 8)
        let rect = NSRect(x: cellFrame.minX, y: cellFrame.minY + 4, width: drawW, height: drawH)
        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        clip.addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8)
        RichStyle.codeBlockBorderColor.setStroke()
        border.lineWidth = 0.5
        border.stroke()
    }
}
