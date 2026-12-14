import Foundation

// 段落模型 → Markdown 文本

extension MarkdownCodec {
    static func serialize(_ blocks: [MDBlock], breaks: String = "<br>") -> String {
        let all = parts(blocks, breaks: breaks)
        return all.isEmpty ? "" : all.map { $0.separator + $0.text }.joined() + "\n"
    }

    /// 保存：和原文 base 比较，没改过的块照抄原文（写法、空行都不变），只有改过的才按标准写法写。
    /// base 可以是上次写回的结果，所以每次写回都能用
    static func serialize(_ blocks: [MDBlock], preserving base: String) -> String {
        let breaks = hardBreakStyle(base)
        let paren = usesParenOrdered(base)
        let new = parts(blocks, breaks: breaks)
        let old = parseWithSource(base)
        let oldParts = parts(emojiBoldLikeEditor(old.blocks), breaks: breaks)
        // 分隔也要比：两段引用合成一段、一段拆成两段时文字不变，只有中间的空行变了
        if new.map({ $0.separator + "\u{0}" + $0.text }) == oldParts.map({ $0.separator + "\u{0}" + $0.text }) { return base }
        // 每一块属于哪段原文；一段原文解析出几块时，要整段都没改才能照抄
        var groupOf = [Int](repeating: -1, count: old.blocks.count)
        for (g, group) in old.groups.enumerated() { for b in group.blocks { groupOf[b] = g } }
        let match = matchedParts(oldParts.map(\.text), new.map(\.text))
        var startsAt: [Int: (group: Int, count: Int)] = [:]   // 新内容的第几块开始是一段没改过的原文
        var p = 0
        while p < oldParts.count {
            let g = groupOf[oldParts[p].block]
            var q = p
            while q < oldParts.count, groupOf[oldParts[q].block] == g { q += 1 }
            // 整段照抄：每块都对得上，段内各块之间的分隔也没变（一段引用拆成两段时文字一样、中间多了空行）
            if g >= 0, let first = match[p], (p..<q).allSatisfy({ match[$0] == first + $0 - p }),
               (p + 1..<q).allSatisfy({ new[first + $0 - p].separator == oldParts[$0].separator }) {
                startsAt[first] = (g, q - p)
            }
            p = q
        }
        let kept = Set(startsAt.values.map(\.group))
        var oldSeparator: [Int: String] = [:]   // 每段原文第一块前面按标准写法该有的分隔
        for part in oldParts where groupOf[part.block] >= 0 && oldSeparator[groupOf[part.block]] == nil {
            oldSeparator[groupOf[part.block]] = part.separator
        }
        /// 新内容第 k 块是不是原地修改了第 g 段原文：同一种块，改完前后的间隔还能照旧（标题改成正文时，紧贴的下一段会并进来）
        func replaces(_ k: Int, _ g: Int) -> Bool {
            guard g < old.groups.count, !kept.contains(g), old.groups[g].blocks.count == 1 else { return false }
            return sameKind(blocks[new[k].block], old.blocks[old.groups[g].blocks.lowerBound])
        }
        var out = ""
        var prevGroup: Int?
        var k = 0
        while k < new.count {
            let next = (prevGroup ?? -1) + 1
            let group: Int? = startsAt[k]?.group ?? ((k == 0 || prevGroup != nil) && replaces(k, next) ? next : nil)
            if let group {
                let lines = old.groups[group].lines
                if let prevGroup, prevGroup == group - 1, oldSeparator[group] == new[k].separator {
                    let gap = old.lines[old.groups[prevGroup].lines.upperBound..<lines.lowerBound]
                    out += gap.isEmpty ? "\n" : "\n" + gap.joined(separator: "\n") + "\n"
                } else if k == 0, group == 0, lines.lowerBound > 0 {
                    out += old.lines[0..<lines.lowerBound].joined(separator: "\n") + "\n"
                } else if k > 0 {
                    out += new[k].separator
                }
                out += startsAt[k] != nil ? old.lines[lines].joined(separator: "\n")
                    : keepingDelimiter(new[k].text, Array(old.lines[lines]), blocks[new[k].block], paren: paren)
                prevGroup = group
                k += startsAt[k]?.count ?? 1
            } else {
                out += new[k].separator + keepingParen(new[k].text, blocks[new[k].block], paren)
                prevGroup = nil
                k += 1
            }
        }
        // 文件结尾：最后一段没改就照原样（可能没有换行、可能有多个空行）
        if let prevGroup, prevGroup == old.groups.count - 1 {
            let end = old.groups[prevGroup].lines.upperBound
            if end < old.lines.count { out += "\n" + old.lines[end...].joined(separator: "\n") }
        } else if !out.isEmpty {
            out += "\n"
        }
        // 换行照原文多数行的写法：只有一两行是 CRLF（如粘贴进来的）时不把整篇改成 CRLF
        var lf = 0, crlf = 0, previous: UInt8 = 0
        for byte in base.utf8 {
            if byte == 10 { lf += 1; if previous == 13 { crlf += 1 } }
            previous = byte
        }
        if crlf * 2 > lf { out = out.replacingOccurrences(of: "\n", with: "\r\n") }
        return base.hasPrefix("\u{FEFF}") ? "\u{FEFF}" + out : out
    }

    /// 改了一块里的字：表格分隔行、代码块的 ~~~ 围栏和缩进写法、1) 编号照原文写法（|---| 不改成 | --- |）
    private static func keepingDelimiter(_ text: String, _ oldLines: [String], _ block: MDBlock, paren: Bool) -> String {
        if case .line(let l) = block {
            let text = keepingParen(text, block, paren)
            // 列表项照原文的缩进（4 格、Tab）：只改了一项时还和旁边的项对齐，读回来层级不变
            guard l.kind.listDepth != nil, let first = oldLines.first else { return text }
            let oldIndent = String(first.prefix { $0 == " " || $0 == "\t" }), newIndent = String(text.prefix { $0 == " " })
            guard oldIndent != newIndent else { return text }
            return text.components(separatedBy: "\n").map { $0.hasPrefix(newIndent) ? oldIndent + $0.dropFirst(newIndent.count) : $0 }.joined(separator: "\n")
        }
        if case .code(let lang, let lines, nil) = block, let first = oldLines.first, !lines.isEmpty, lines != [""] {
            // 缩进写的代码块（第一行可能就是 ~~~）：首尾不能是空行（读的时候会去掉）
            let blank = { (l: String) in l.trimmingCharacters(in: .whitespaces).isEmpty }
            if first.hasPrefix("    ") || first.hasPrefix("\t") {
                guard lang.isEmpty, !blank(lines[0]), !blank(lines[lines.count - 1]) else { return text }
                return lines.map { $0.isEmpty ? "" : "    " + $0 }.joined(separator: "\n")
            }
            if first.trimmingCharacters(in: .whitespaces).hasPrefix("~~~") {
                let fence = String(repeating: "~", count: max(3, (lines.map { longestRun(of: "~", in: $0) }.max() ?? 0) + 1))
                return fence + lang + "\n" + lines.joined(separator: "\n") + "\n" + fence
            }
            return text
        }
        guard case .table = block, oldLines.count > 1 else { return text }
        var lines = text.components(separatedBy: "\n")
        guard lines.count > 1,
              serialize(MarkdownCodec.parse(lines[0] + "\n" + oldLines[1])).components(separatedBy: "\n").dropFirst().first == lines[1]
        else { return text }
        lines[1] = oldLines[1]
        return lines.joined(separator: "\n")
    }

    /// 原文段内换行（硬换行）的写法：行尾 \、行尾两个空格还是 <br>，照用得多的那种；都没有时用 <br>
    static func hardBreakStyle(_ base: String) -> String {
        var slash = 0, spaces = 0, html = 0
        let lines = proseLines(base)
        for (i, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("|") { continue }   // 表格里只能写 <br>，不算
            let prose = withoutCodeSpans(line)   // 行内代码里的 <br> 不算
            html += brTag.numberOfMatches(in: prose, range: NSRange(location: 0, length: (prose as NSString).length))
            guard i + 1 < lines.count, !lines[i + 1].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if line.hasSuffix("  ") { spaces += 1 } else if line.hasSuffix("\\"), !line.hasSuffix("\\\\") { slash += 1 }
        }
        guard slash + spaces > html else { return "<br>" }
        return slash >= spaces ? "\\" : "  "
    }

    /// 去掉行内代码：几个反引号开头就找同样几个反引号结尾，找不到的反引号当普通字
    private static func withoutCodeSpans(_ s: String) -> String {
        var out = "", i = s.startIndex
        while i < s.endIndex {
            guard s[i] == "`" else { out.append(s[i]); i = s.index(after: i); continue }
            let run = s[i...].prefix { $0 == "`" }
            var j = run.endIndex, close: String.Index?
            while j < s.endIndex {
                guard s[j] == "`" else { j = s.index(after: j); continue }
                let other = s[j...].prefix { $0 == "`" }
                if other.count == run.count { close = other.endIndex; break }
                j = other.endIndex
            }
            if let close { i = close } else { out += run; i = run.endIndex }
        }
        return out
    }

    private static let brTag = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: .caseInsensitive)

    /// 原文各行，代码里的行（``` / ~~~ 围栏里、空行后缩进 4 格的）换成空行：只看正文的写法
    private static func proseLines(_ base: String) -> [String] {
        var out: [String] = []
        var fence: (mark: Character, count: Int, indent: Int)?
        var indented = false
        var inList = false   // 在列表项里：缩进 4 格以上的 ``` 也是围栏
        for raw in base.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let t = line.trimmingCharacters(in: .whitespaces)
            let previousBlank = out.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true
            // 行首缩进（Tab 算到下一个 4 的倍数）
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 }
            if let f = fence {
                // 结束的围栏顶格时最多缩进 3 格；列表里的围栏和开头一样缩进
                if indent <= max(3, f.indent), t.count >= f.count, t.allSatisfy({ $0 == f.mark }) { fence = nil }
                out.append("")
                continue
            }
            if !t.isEmpty {
                if line.range(of: #"^[ \t]*([-*+]|[0-9]{1,9}[.)])([ \t]|$)"#, options: .regularExpression) != nil { inList = true } else if indent == 0 { inList = false }
            }
            // ```foo``` 开头的一行是行内代码：反引号围栏后面不能再有反引号
            if indent < 4 || inList, let c = t.first, c == "`" || c == "~", t.prefix(while: { $0 == c }).count >= 3,
               c == "~" || !t.drop(while: { $0 == c }).contains("`") {
                fence = (c, t.prefix(while: { $0 == c }).count, indent)
                indented = false
                out.append("")
                continue
            }
            if indent >= 4 {
                indented = indented || previousBlank   // 空行后缩进 4 格是缩进代码
            } else if !t.isEmpty {
                indented = false
            }
            out.append(indented ? "" : line)
        }
        return out
    }

    /// 原文的有序列表都写成 1)（没有 1.）
    static func usesParenOrdered(_ base: String) -> Bool {
        var paren = 0, dot = 0
        for line in proseLines(base) {
            guard let r = line.range(of: #"^[ \t]*[0-9]{1,9}[.)]([ \t]|$)"#, options: .regularExpression) else { continue }
            if line[r].contains(")") { paren += 1 } else { dot += 1 }
        }
        return paren > 0 && dot == 0
    }

    /// 原文的有序列表都写成 1) 时，改过的、新加的项也写成 1)，否则 GitHub 当成另一个列表。
    /// shortcut: 1. 和 1) 混用的文档照旧写 1.，要分开记每个列表的写法时再改
    private static func keepingParen(_ text: String, _ block: MDBlock, _ paren: Bool) -> String {
        guard paren, case .line = block, let dot = text.range(of: #"^ *[0-9]+\."#, options: .regularExpression) else { return text }
        return text.replacingCharacters(in: text.index(before: dot.upperBound)..<dot.upperBound, with: ")")
    }

    private static func sameKind(_ a: MDBlock, _ b: MDBlock) -> Bool {
        switch (a, b) {
        case (.line(let x), .line(let y)): return x.kind == y.kind
        case (.table, .table), (.rule, .rule), (.details, .details), (.raw, .raw): return true
        case (.code(_, _, let x), .code(_, _, let y)): return x == y
        default: return false
        }
    }

    /// 旧内容的第几块对应新内容的第几块（最长公共子序列）。先去掉首尾相同的部分，平常只改一处时很快
    private static func matchedParts(_ a: [String], _ b: [String]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { result[head] = head; head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] {
            result[a.count - 1 - tail] = b.count - 1 - tail
            tail += 1
        }
        let n = a.count - head - tail, m = b.count - head - tail
        guard n > 0, m > 0 else { return result }
        guard n * m <= 4_000_000 else {
            // 中间太大（长文档里相隔很远的两处改动）：不逐格对比，两边按顺序往后走，对不上时看哪边跳得近
            // （旧的删了一块、还是新的插了一块），没改的块照样照抄原文。
            // shortcut: 一次插入或删除超过 w 块时，那之后的块对不上、按标准写法写
            let w = max(64, 4_000_000 / max(n, m))
            var i = 0, j = 0
            while i < n, j < m {
                if a[head + i] == b[head + j] {
                    result[head + i] = head + j
                    i += 1
                    j += 1
                    continue
                }
                let skipNew = (j + 1..<min(m, j + w)).first(where: { b[head + $0] == a[head + i] }).map { $0 - j }
                let skipOld = (i + 1..<min(n, i + w)).first(where: { a[head + $0] == b[head + j] }).map { $0 - i }
                switch (skipOld, skipNew) {
                case let (o?, s?): if o <= s { i += o } else { j += s }
                case let (o?, nil): i += o
                case let (nil, s?): j += s
                case (nil, nil): i += 1; j += 1   // 这一块改了
                }
            }
            return result
        }
        var table = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[head + i] == b[head + j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var i = 0, j = 0
        while i < n, j < m {
            if a[head + i] == b[head + j] {
                result[head + i] = head + j
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }

    /// 按标准写法写出的每一块：前面的分隔、文字、是第几个 block（内容为空的块没有）
    private static func parts(_ blocks: [MDBlock], breaks: String = "<br>") -> [(separator: String, text: String, block: Int)] {
        var out: [(separator: String, text: String, block: Int)] = []
        var prev: MDBlock?
        var numbering = MDNumbering()
        var listTypes: [Int: Bool] = [:]   // 各层级最近一个列表项是否为有序列表
        var lastCodeIndent: Int?
        var contentCols: [Int] = []          // 各层级项目文字开始的列：下一层缩进到这里（1. 下面 3 格），否则会被读成同级
        for (blockIndex, block) in blocks.enumerated() {
            var text: String
            var newList = false
            // 列表项里的代码块：缩进到上一项的文字下面
            var codeIndent: Int?
            if case .code(_, _, .some) = block {
                if case .line(let p)? = prev, let d = p.kind.listDepth, d < contentCols.count {
                    codeIndent = contentCols[d]
                } else if case .code(_, _, .some)? = prev {
                    codeIndent = lastCodeIndent   // 同一项里接着的第二个代码块
                }
            }
            lastCodeIndent = codeIndent
            if case .line(let line) = block, let d = line.kind.listDepth {
                listTypes = listTypes.filter { $0.key <= d }
                if let wasOrdered = listTypes[d], wasOrdered != line.kind.isOrdered { newList = true }
                listTypes[d] = line.kind.isOrdered
            } else if codeIndent != nil {
                // 保留各层缩进和列表类型：代码块后面的项还属于同一个列表
            } else {
                listTypes = [:]
                contentCols = []
            }
            let number = numbering.number(for: block)?.n ?? 0
            switch block {
            case .line(let line):
                var indent = 0
                if let d = line.kind.listDepth {
                    indent = d == 0 ? 0 : d - 1 < contentCols.count ? contentCols[d - 1] : (contentCols.last ?? 0) + 2
                    contentCols = Array(contentCols.prefix(d)) + [indent + (line.kind.isOrdered ? "\(number).".count + 1 : 2)]
                }
                text = render(line, number: number, indent: indent, breaks: breaks)
            case .code(let lang, let lines, _):
                // 语言那一行里有反引号时（原文是 ~~~ 围栏）不能用 ``` 围栏，否则读回来不是代码块
                let mark: Character = lang.contains("`") ? "~" : "`"
                let longest = lines.map { longestRun(of: mark, in: $0) }.max() ?? 0
                let fence = String(repeating: mark, count: max(3, longest + 1))
                // 空代码块在单页里显示成一个空行，读回来是 [""]：和没有内容一样写，否则不改也会被改写
                text = fence + lang + "\n" + (lines.isEmpty || lines == [""] ? "" : lines.joined(separator: "\n") + "\n") + fence
                if let n = codeIndent {
                    let pad = String(repeating: " ", count: n)
                    text = text.components(separatedBy: "\n").map { $0.isEmpty ? $0 : pad + $0 }.joined(separator: "\n")
                }
            case .table(let rows, let align):
                text = renderTable(rows, align)
            case .rule:
                text = "---"
            case .details(let summary, let body, let open):
                let inner = serialize(body, breaks: breaks).trimmingCharacters(in: .newlines)
                let title = summary.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                // <summary> 之后要空一行，里面的 Markdown 才会被解析
                text = (open ? "<details open>" : "<details>") + "\n<summary>" + title + "</summary>\n\n" + (inner.isEmpty ? "" : inner + "\n\n") + "</details>"
            case .raw(let s):
                text = s
            }
            if text.isEmpty { continue }
            // 同一层级的无序列表与有序列表之间要空行，否则会连成一个列表
            let sep = prev.map { newList ? "\n\n" : separator($0, block) } ?? ""
            out.append((sep, text, blockIndex))
            prev = block
        }
        return out
    }

    private static func separator(_ a: MDBlock, _ b: MDBlock) -> String {
        // 列表项里的代码块：原文前后有没有空行就照原样（有空行的列表项间距大）
        if case .code(_, _, let gap?) = b, case .line(let x) = a, x.kind.listDepth != nil { return gap ? "\n\n" : "\n" }
        if case .code(_, _, let gap?) = a, case .line(let y) = b, y.kind.listDepth != nil { return gap ? "\n\n" : "\n" }
        // 提示框的标题行开始一个新的引用块，与上面的引用之间要空行，否则会连成一个
        if case .line(let y) = b, y.kind == .quote, y.runs.count == 1, y.runs[0].literal,
           MDCallout(header: y.runs[0].text) != nil { return "\n\n" }
        // 空行隔开的另一段引用（如提示框下面的普通引用）
        if case .line(let y) = b, y.kind == .quote, y.quoteStart { return "\n\n" }
        if case .line(let x) = a, case .line(let y) = b, x.kind.tight, y.kind.tight {
            // 引用与列表之间要空行
            if x.kind.listDepth == nil, y.kind.listDepth != nil { return "\n\n" }
            if x.kind.listDepth != nil, y.kind.listDepth == nil { return "\n\n" }
            return "\n"
        }
        return "\n\n"
    }

    private static func render(_ line: MDLine, number: Int, indent: Int, breaks: String) -> String {
        // 能分行的段落：段内换行照原文写法写成行尾的 \ 或两个空格
        func lines(_ runs: [MDRun]) -> String { hardBreaks(keepingBreaks(inline(runs, hardBreak: hardBreakMark)), breaks) }
        switch line.kind {
        case .body:
            let body = lines(droppingLeadingBreaks(line.runs))
            return body.isEmpty ? "&nbsp;" : body   // 空段落用 &nbsp; 保留
        case .heading(let level):
            var body = oneLine(inline(line.runs, heading: true))
            // 结尾是“空格 + #”：读的时候会当成标题的结束符号去掉，前面加 \ 保留（# C \#）
            if let r = body.range(of: #"(?:^|[ \t])#+[ \t]*$"#, options: .regularExpression),
               let hash = body[r].firstIndex(of: "#") {
                body.insert("\\", at: hash)
            }
            return String(repeating: "#", count: min(max(level, 1), 6)) + (body.isEmpty ? "" : " " + body)
        case .quote:
            let body = oneLine(inline(droppingLeadingBreaks(line.runs)))
            return body.isEmpty ? ">" : "> " + body
        case .bullet:
            return item(indent, "-", lines(line.runs))
        case .ordered:
            return item(indent, "\(number).", lines(line.runs))
        case .task(_, let done):
            return item(indent, (line.start.map { "\($0)." } ?? "-") + (done ? " [x]" : " [ ]"), lines(line.runs))
        }
    }

    /// 段落里换行后的一行若会被读成列表、标题等，就改回空格
    private static func keepingBreaks(_ s: String) -> String {
        let lines = s.components(separatedBy: "\n")
        var out = lines[0]
        for l in lines.dropFirst() { out += (startsBlock(l) || isSetextUnderline(l) || isTableDelimiter(l) ? " " : "\n") + l }
        return out
    }

    private static let hardBreakMark = "\u{E002}"

    /// 正文、引用开头的段内换行去掉：<br> 开头的一行读回来是原样显示的 HTML
    private static func droppingLeadingBreaks(_ runs: [MDRun]) -> [MDRun] {
        var runs = runs
        while let first = runs.first, !first.literal, !first.code, first.image == nil {
            let rest = first.text.drop { $0 == "\u{2028}" || $0.isWhitespace }
            if !rest.isEmpty { runs[0].text = String(rest); break }
            runs.removeFirst()
        }
        return runs
    }

    /// 显示时用的字体没有粗体的字（表情；编辑器里按实际字体判断 ❤✔ 这类，见 RichStyle.lacksBold）
    nonisolated(unsafe) static var lacksBold: (Character) -> Bool = { c in
        c.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" }
    }

    /// 表情符号、❤✔ 这类符号用的字体没有粗体：前后最近的普通文字都是粗体才算粗体。
    /// 编辑器读回来的（fontEmoji：用了表情字体的片段）和原文解析出来的都这样算，比较时 **🔄重点**、**❤a** 这种没改过的写法不算改过
    static func emojiBold(_ runs: [MDRun], fontEmoji: Set<Int> = []) -> [MDRun] {
        let isEmoji = lacksBold
        var out: [MDRun] = [], emoji: Set<Int> = []
        for (i, r) in runs.enumerated() {
            if fontEmoji.contains(i) { emoji.insert(out.count); out.append(r); continue }
            guard !r.literal, r.image == nil, r.text.contains(where: isEmoji) else { out.append(r); continue }
            var start = r.text.startIndex
            while start < r.text.endIndex {
                let e = isEmoji(r.text[start])
                let end = r.text[start...].firstIndex(where: { isEmoji($0) != e }) ?? r.text.endIndex
                var piece = r
                piece.text = String(r.text[start..<end])
                if e { emoji.insert(out.count) }
                out.append(piece)
                start = end
            }
        }
        for i in emoji.sorted() {
            let before = out[..<i].indices.last(where: { !emoji.contains($0) })
            let after = out[(i + 1)...].indices.first(where: { !emoji.contains($0) })
            out[i].bold = before.map { out[$0].bold } == true && after.map { out[$0].bold } == true
        }
        return out
    }

    /// 原文的块照编辑器读回来的样子算表情的粗体
    private static func emojiBoldLikeEditor(_ blocks: [MDBlock]) -> [MDBlock] {
        blocks.map { b in
            switch b {
            case .line(var l): l.runs = emojiBold(l.runs); return .line(l)
            case .table(let rows, let align): return .table(rows.map { $0.map { emojiBold($0) } }, align: align)
            case .details(let summary, let body, let open): return .details(summary: summary, body: emojiBoldLikeEditor(body), open: open)
            default: return b
            }
        }
    }

    /// 段内换行写成 style（行尾 \ 或两个空格再换行）；在行首、段末，或下一行会被读成列表、标题、表格分隔行等时，写成 <br>
    private static func hardBreaks(_ s: String, _ style: String) -> String {
        // 换行后紧跟的段内换行：这一行已经断开，不再另起一行写 <br>（行首的 <br> 读回来是原样显示的 HTML）
        let pieces = s.replacingOccurrences(of: "\n[ \t\n]*" + hardBreakMark, with: hardBreakMark, options: .regularExpression).components(separatedBy: hardBreakMark)
        var out = pieces[0]
        for piece in pieces.dropFirst() {
            let next = String(piece.prefix { $0 != "\n" })
            let current = out.lastIndex(of: "\n").map { out[out.index(after: $0)...] } ?? out[...]
            let asLine = style != "<br>" && !current.trimmingCharacters(in: .whitespaces).isEmpty && !next.trimmingCharacters(in: .whitespaces).isEmpty
                && !startsBlock(next) && !isSetextUnderline(next) && !isTableDelimiter(next)
            out += (asLine ? style + "\n" : "<br>") + piece
        }
        return out
    }

    /// 段落里的换行只在正文里保留（正文改成标题、列表等时合并为空格）
    private static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
    }

    private static func item(_ spaces: Int, _ marker: String, _ body: String) -> String {
        let indent = String(repeating: " ", count: spaces)
        // 续行缩进到项目文字下面
        let text = body.replacingOccurrences(of: "\n", with: "\n" + indent + String(repeating: " ", count: marker.count + 1))
        return indent + marker + (body.isEmpty ? "" : " " + text)
    }

    private static func renderTable(_ rows: [[[MDRun]]], _ align: [String]) -> String {
        guard !rows.isEmpty else { return "" }
        let cols = max(1, rows.map { $0.count }.max() ?? 1)
        var lines: [String] = []
        for (r, row) in rows.enumerated() {
            let cells = (0..<cols).map { c in c < row.count ? oneLine(inline(row[c], heading: r == 0, inCell: true)) : "" }
            lines.append("| " + cells.joined(separator: " | ") + " |")
            if r == 0 { lines.append("|" + (0..<cols).map { c in " \(c < align.count ? align[c] : "---") |" }.joined()) }
        }
        return lines.joined(separator: "\n")
    }

    private static func longestRun(of ch: Character, in s: String) -> Int {
        var longest = 0, run = 0
        for x in s {
            if x == ch {
                run += 1
                longest = max(longest, run)
            } else {
                run = 0
            }
        }
        return longest
    }

    // MARK: - 行内

    private enum Mark: Equatable {
        case link(String, String?), underline, sup, sub, kbd, strike, highlight, bold, italic
        case htmlBold, htmlItalic   // 紧跟在 * 后面时用：***** 读回来会乱

        var opening: String {
            switch self {
            case .link: return "["
            case .underline: return "<u>"
            case .sup: return "<sup>"
            case .sub: return "<sub>"
            case .kbd: return "<kbd>"
            case .strike: return "~~"
            case .highlight: return "=="
            case .bold: return "**"
            case .italic: return "*"
            case .htmlBold: return "<b>"
            case .htmlItalic: return "<i>"
            }
        }

        var closing: String {
            switch self {
            case .link(let url, let title): return "](" + MarkdownCodec.encodeURL(url) + (title.map { " " + $0 } ?? "") + ")"
            case .underline: return "</u>"
            case .sup: return "</sup>"
            case .sub: return "</sub>"
            case .kbd: return "</kbd>"
            case .strike: return "~~"
            case .highlight: return "=="
            case .bold: return "**"
            case .italic: return "*"
            case .htmlBold: return "</b>"
            case .htmlItalic: return "</i>"
            }
        }
    }

    /// 标题和表头本身就是粗体，其中的粗体不再单独标记
    private struct InlineKey: Hashable { let runs: [MDRun], heading: Bool, inCell: Bool, hardBreak: String }
    private static let inlineLock = NSLock()
    private static var inlineCache: [InlineKey: String] = [:]

    /// 每次写回都要把整篇每一段重写一遍和原文比：同样的一段记下结果，长文档里不用每段重新解析好几遍
    static func inline(_ runs: [MDRun], heading: Bool = false, inCell: Bool = false, hardBreak: String = "<br>") -> String {
        let key = InlineKey(runs: runs, heading: heading, inCell: inCell, hardBreak: hardBreak)
        if let hit = inlineLock.withLock({ inlineCache[key] }) { return hit }
        let text = uncachedInline(runs, heading: heading, inCell: inCell, hardBreak: hardBreak)
        inlineLock.withLock {
            if inlineCache.count >= 20_000 { inlineCache.removeAll(keepingCapacity: true) }
            inlineCache[key] = text
        }
        return text
    }

    private static func uncachedInline(_ runs: [MDRun], heading: Bool, inCell: Bool, hardBreak: String) -> String {
        // 先试不加多余反斜杠的写法：读回来和原来一样才用（*.md、单独的 _、== 不必转义），否则用保守写法
        let light = render(runs, heading: heading, inCell: inCell, minimal: true, hardBreak: hardBreak)
        // 原样文字（脚注编号、HTML 标签等）只比文字：单页里脚注显示成上标、提示框标题显示成粗体，这些不算格式
        func plain(_ r: MDRun) -> MDRun {
            if r.literal { return MDRun(text: r.text, literal: true, link: r.link, title: r.link == nil ? nil : r.title) }
            var r = r
            if heading { r.bold = false }
            return r
        }
        let back = merged(MarkdownCodec.parseInline(hardBreak == "<br>" ? light : light.replacingOccurrences(of: hardBreak, with: "<br>")).map(plain), mergeLiterals: true)
        let want = merged(runs.map(plain), mergeLiterals: true)
        return back == want ? light : render(runs, heading: heading, inCell: inCell, minimal: false, hardBreak: hardBreak)
    }

    private static func render(_ runs: [MDRun], heading: Bool, inCell: Bool, minimal: Bool, hardBreak: String) -> String {
        var out = ""
        var open: [Mark] = []
        var pending = ""   // 尚未输出的空白：标记不能紧挨空白，需要把空白移到标记外面

        func transition(_ needed: [Mark]) {
            var k = 0
            while k < open.count && k < needed.count && open[k] == needed[k] { k += 1 }
            for m in open[k...].reversed() { out += m.closing }
            var afterStar = k < open.count && pending.isEmpty && out.hasSuffix("*")
            open.removeSubrange(k...)
            out += pending
            pending = ""
            for var m in needed[k...] {
                if afterStar { m = m == .bold ? .htmlBold : m == .italic ? .htmlItalic : m }
                afterStar = false
                out += m.opening
                open.append(m)
            }
        }

        // 标题、表头里的粗体不写：先去掉再合并，个别字（换了显示字体的）不是粗体时也不会把一段拆开、多加转义
        let parts = merged(heading ? runs.map { var r = $0; r.bold = false; return r } : runs)
        // $ 只在这一段真有公式写法时才转义，$99、$5 和 $10 照原文
        let plain = parts.filter { !$0.literal && !$0.code && $0.image == nil }.map(\.text).joined()
        let dollarIsRisky = plain.contains("$")
            && (parts.contains { $0.literal && $0.text.contains("$") } || parseInline(plain).contains { $0.literal && $0.text.contains("$") })
        for (index, r) in parts.enumerated() {
            if let src = r.image {
                transition(r.link.map { [.link($0, r.linkTitle)] } ?? [])
                out += "![" + escapeAlt(r.text, inCell: inCell) + "](" + encodeURL(src) + (r.title.map { " " + $0 } ?? "") + ")"
                continue
            }
            if r.literal {
                transition(r.link.map { [.link($0, r.title)] } ?? [])
                out += r.text
                continue
            }
            if r.code {
                transition(r.link.map { [.link($0, r.title)] } ?? [])
                // 段内换行不能写进代码里（`a<br>b` 会原样显示 <br>），在换行处断开
                out += r.text.components(separatedBy: "\u{2028}").map { $0.isEmpty ? "" : codeSpan($0) }.joined(separator: "\u{2028}")
                continue
            }
            var wanted: [Mark] = []
            if let url = r.link { wanted.append(.link(url, r.title)) }
            if r.underline { wanted.append(.underline) }
            if r.sup { wanted.append(.sup) }
            if r.sub { wanted.append(.sub) }
            if r.kbd { wanted.append(.kbd) }
            if r.strike { wanted.append(.strike) }
            if r.highlight { wanted.append(.highlight) }
            if r.bold && !heading { wanted.append(.bold) }
            if r.italic { wanted.append(.italic) }
            // 尽量沿用已经打开的标记，避免 **a****b** 这样的写法
            var keep: [Mark] = []
            for m in open {
                guard wanted.contains(m) else { break }
                keep.append(m)
            }

            let (lead, core, trail) = splitWhitespace(r.text)
            if core.isEmpty {
                pending += r.text
                transition(keep)   // 只关闭不再需要的标记，空白放在标记外面
                continue
            }
            pending += lead
            transition(keep + wanted.filter { !keep.contains($0) })
            let atStart = open.isEmpty && out.trimmingCharacters(in: .whitespaces).isEmpty
            let keepEscaped = r.link != nil || (trail.isEmpty && index + 1 < parts.count && core.hasSuffix("]"))
            // 紧挨着的删除线 ~~、高亮 ==：文字开头或结尾的单个 ~ / = 会和它们连成 ~~~，读回来就变了
            let next = index + 1 < parts.count ? parts[index + 1] : MDRun()
            let around = (before: out.last, tildeAfter: trail.isEmpty && next.strike != r.strike,
                          equalsAfter: trail.isEmpty && next.highlight != r.highlight)
            out += escape(core, atStart: atStart, inCell: inCell, keepBracketsEscaped: keepEscaped, keepDollarEscaped: dollarIsRisky, minimal: minimal, around: around)
            pending = trail
        }
        transition([])
        // 段内换行（\u{2028}）也算空白：先换成 <br> 再去首尾空白，否则段首、段末的 <br> 被去掉
        return (out + pending).replacingOccurrences(of: "\u{2028}", with: hardBreak)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #" +\n"#, with: "\n", options: .regularExpression)   // 换行前的空格会变成强制换行
    }

    /// 合并样式完全相同的相邻文字；比对时也合并相邻且链接相同的原样片段
    private static func merged(_ runs: [MDRun], mergeLiterals: Bool = false) -> [MDRun] {
        var out: [MDRun] = []
        for r in runs where !r.text.isEmpty || r.image != nil {
            // 行内代码不写其他样式，相邻两段代码要合成一段，否则写成 `a``b` 重开就变了
            if var last = out.last, last.image == nil, r.image == nil,
               last.literal == r.literal,
               (mergeLiterals && last.literal) || (!last.literal && last.code == r.code && (last.code || (last.bold == r.bold && last.italic == r.italic &&
               last.underline == r.underline && last.strike == r.strike && last.highlight == r.highlight &&
               last.sup == r.sup && last.sub == r.sub && last.kbd == r.kbd))),
               last.link == r.link, last.title == r.title {
                last.text += r.text
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out
    }

    private static func splitWhitespace(_ s: String) -> (String, String, String) {
        let chars = Array(s)
        var a = 0
        while a < chars.count && chars[a].isWhitespace { a += 1 }
        var b = chars.count
        while b > a && chars[b - 1].isWhitespace { b -= 1 }
        return (String(chars[0..<a]), String(chars[a..<b]), String(chars[b...]))
    }

    /// 这段文字里的方括号会不会被读成链接、脚注、提示框、待办。不会的话（[1]、[注]、[[1,2],[3,4]]）不转义，保存后和原文一样
    private static func bracketsAreRisky(_ s: String, atStart: Bool) -> Bool {
        ["](", "][", "]:", "[^", "[!"].contains { s.contains($0) }
            || (atStart && s.range(of: #"^\[[ xX]\]"#, options: .regularExpression) != nil)
    }

    private static func escape(_ s: String, atStart: Bool, inCell: Bool, keepBracketsEscaped: Bool, keepDollarEscaped: Bool, minimal: Bool,
                               around: (before: Character?, tildeAfter: Bool, equalsAfter: Bool) = (nil, false, false)) -> String {
        let chars = Array(s)
        let escapeBrackets = keepBracketsEscaped || bracketsAreRisky(s, atStart: atStart && !inCell)   // 表格里没有待办
        // 行首的“1. ”会被当成有序列表
        var orderedMarker = -1
        if atStart && !inCell {   // 表格格子里不会变成列表
            var d = 0
            while d < chars.count && chars[d].isNumber { d += 1 }
            if d > 0, d < chars.count, chars[d] == "." || chars[d] == ")" { orderedMarker = d }
        }
        var out = ""
        var wikiEnd = 0
        for (i, ch) in chars.enumerated() {
            // [[双链]] 原样写出；表格里的 | 仍要转义，否则会被当成分列
            if i >= wikiEnd, let end = wikiLinkEnd(chars, i, chars.count) { wikiEnd = end }
            if i < wikiEnd {
                out += ch == "|" && inCell ? "\\|" : String(ch)
                continue
            }
            // 由 inline() 读回来检查过；行首的不算（* 会变列表，=== 会变标题，``` 会变代码块，读行内时看不出来）
            let lineStart = (atStart && i == 0) || (i > 0 && chars[i - 1].isNewline)
            if minimal, !lineStart, "*_=~`".contains(ch) {
                out += String(ch)
                continue
            }
            switch ch {
            case "[", "]":
                out += escapeBrackets ? "\\" + String(ch) : String(ch)
            case "$":
                out += keepDollarEscaped ? "\\$" : "$"
            case "\\":
                // 后面不是标点时反斜杠就是它自己：C:\Users、\n
                let literal = i + 1 < chars.count && !chars[i + 1].isNewline && !"!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".contains(chars[i + 1])   // 行尾的反斜杠是换行
                out += literal ? "\\" : "\\\\"
            case "<":
                // 后面是字母、/、! 才可能是 HTML；“1 < 2”不是
                let inert = i + 1 < chars.count && !(chars[i + 1].isLetter || "/!?".contains(chars[i + 1]))
                out += inert ? "<" : "\\<"
            case "*":
                // 前后都是空格的星号不是格式：2 * 3
                let inert = i > 0 && i + 1 < chars.count && chars[i - 1].isWhitespace && chars[i + 1].isWhitespace
                out += inert ? "*" : "\\*"
            case "~":
                // 两个连着才是删除线
                let paired = (i > 0 ? chars[i - 1] == "~" : around.before == "~")
                    || (i + 1 < chars.count ? chars[i + 1] == "~" : around.tildeAfter)
                out += paired ? "\\~" : "~"
            case "`":
                out += "\\`"
            case "|":
                out += inCell ? "\\|" : "|"
            case "=":
                // 两个等号相邻会被当成 ==高亮==
                let paired = (i > 0 ? chars[i - 1] == "=" : around.before == "=")
                    || (i + 1 < chars.count ? chars[i + 1] == "=" : around.equalsAfter)
                out += paired ? "\\=" : "="
            case "_":
                let inWord = i > 0 && i + 1 < chars.count
                    && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                    && (chars[i + 1].isLetter || chars[i + 1].isNumber)
                out += inWord ? "_" : "\\_"
            case "#", ">", "+", "-":
                out += (atStart && i == 0) ? "\\" + String(ch) : String(ch)
            default:
                out += (i == orderedMarker) ? "\\" + String(ch) : String(ch)
            }
        }
        return out
    }

    static func escapeAlt(_ s: String, inCell: Bool = false) -> String {
        let out = s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        return inCell ? out.replacingOccurrences(of: "|", with: "\\|") : out   // 表格里 | 会切开单元格
    }

    static func encodeURL(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: " ", with: "%20")
        // 成对的括号可以直接写（维基百科的 Foo_(bar)）；不成对才编码
        var depth = 0
        for ch in spaced {
            if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1; if depth < 0 { break } }
        }
        return depth == 0 ? spaced : spaced.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    private static func codeSpan(_ text: String) -> String {
        let fence = String(repeating: "`", count: longestRun(of: "`", in: text) + 1)
        // 两头是反引号、或两头都是空格（读的时候会各去掉一个）：各补一个空格（CommonMark）
        let spaced = text.hasPrefix(" ") && text.hasSuffix(" ") && !text.allSatisfy { $0 == " " }
        let pad = text.hasPrefix("`") || text.hasSuffix("`") || spaced ? " " : ""
        return fence + pad + text + pad + fence
    }
}
