import Foundation

// 行内语法的解析：**粗体**、*斜体*、~~删除线~~、==高亮==、<u>下划线</u>、`代码`、[链接](地址)、![图片](路径)、$公式$、[^脚注]

extension MarkdownCodec {
    static func parseInline(_ s: String) -> [MDRun] {
        let chars = Array(s)
        return InlineParser(c: chars).parse(0, chars.count, InlineStyle())
    }

    /// c[i] 开始的 [[双链]] 的结束位置（不含）。解析和保存共用这条规则。后面跟 ( 或 [ 时是链接写法，不算。
    static func wikiLinkEnd(_ c: [Character], _ i: Int, _ hi: Int) -> Int? {
        guard i + 2 < hi, c[i] == "[", c[i + 1] == "[" else { return nil }
        var j = i + 2
        while j < hi, !"[]\\".contains(c[j]), !c[j].isNewline { j += 1 }
        guard j > i + 2, j + 1 < hi, c[j] == "]", c[j + 1] == "]" else { return nil }
        if j + 2 < hi, c[j + 2] == "(" || c[j + 2] == "[" { return nil }
        return j + 2
    }
}

private struct InlineStyle {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var highlight = false
    var sup = false
    var sub = false
    var kbd = false
    var link: String?
    var title: String?

    func run(_ text: String) -> MDRun {
        MDRun(text: text, bold: bold, italic: italic, underline: underline, strike: strike, highlight: highlight,
              sup: sup, sub: sub, kbd: kbd, link: link, title: title)
    }

    /// 原样保留的片段（公式、HTML 标签等）：只带外面的链接，写回时链接不丢
    func literal(_ text: String) -> MDRun {
        var r = MDRun(text: text, link: link, title: title)
        r.literal = true
        return r
    }

    /// 行内 HTML 标签对应的样式
    func with(tag: String) -> InlineStyle {
        var s = self
        switch tag {
        case "u": s.underline = true
        case "sup": s.sup = true
        case "sub": s.sub = true
        case "kbd": s.kbd = true
        case "mark": s.highlight = true
        case "b", "strong": s.bold = true
        case "i", "em": s.italic = true
        case "s", "del": s.strike = true
        default: break
        }
        return s
    }

    static let tags = ["u", "sup", "sub", "kbd", "mark", "b", "strong", "i", "em", "s", "del"]
}

private struct LinkMatch {
    let labelLo: Int
    let labelHi: Int
    let url: String
    let title: String?
    let end: Int
}

private struct InlineParser {
    let c: [Character]

    /// 解析 c[lo..<hi]
    func parse(_ lo: Int, _ hi: Int, _ st: InlineStyle) -> [MDRun] {
        var out: [MDRun] = []
        var buf = ""
        func flush() {
            if !buf.isEmpty {
                out.append(st.run(buf))
                buf = ""
            }
        }
        var i = lo
        while i < hi {
            let ch = c[i]

            // \(公式\)（ChatGPT 等常用）：原样保留，要在反斜杠转义之前判断
            if ch == "\\", i + 1 < hi, c[i + 1] == "(", let end = parenMathEnd(i, hi) {
                flush()
                out.append(st.literal(String(c[i..<end])))
                i = end
                continue
            }

            // 反斜杠转义
            if ch == "\\", i + 1 < hi, isPunct(c[i + 1]) {
                buf.append(c[i + 1])
                i += 2
                continue
            }

            // [[双链]]：里面的符号不算格式，字原样留在当前样式里
            if let end = MarkdownCodec.wikiLinkEnd(c, i, hi) {
                buf += String(c[i..<end])
                i = end
                continue
            }

            // 行内代码
            if ch == "`" {
                let n = runLength(ch, i, hi)
                if let close = closingBackticks(n, from: i + n, hi) {
                    flush()
                    var code = String(c[(i + n)..<close])
                    if code.count > 2, code.first == " ", code.last == " ", !code.allSatisfy({ $0 == " " }) {
                        code = String(code.dropFirst().dropLast())
                    }
                    out.append(MDRun(text: code, code: true, link: st.link, title: st.title))
                    i = close + n
                    continue
                }
                buf += String(repeating: ch, count: n)
                i += n
                continue
            }

            // 图片
            if ch == "!", i + 1 < hi, c[i + 1] == "[", let m = linkAt(i + 1, hi) {
                flush()
                var r = MDRun(text: unescaped(m.labelLo, m.labelHi))
                r.image = m.url
                r.title = m.title
                r.link = st.link          // [![图](a.png)](链接)
                r.linkTitle = st.title
                out.append(r)
                i = m.end
                continue
            }

            // 带标题的提示框 [!TIP] 标题（Obsidian 等）：标记原样保留
            if ch == "[", i == lo, lo == 0, i + 1 < hi, c[i + 1] == "!", let close = find("]", from: i + 2, hi), close > i + 2,
               c[(i + 2)..<close].allSatisfy({ $0.isLetter }), close + 1 == hi || c[close + 1] == " " {
                flush()
                out.append(st.literal(String(c[i...close])))
                i = close + 1
                continue
            }

            // 脚注引用 [^1]：原样保留；行首的“[^1]:”是脚注说明，冒号一起保留，显示时不作上标
            if ch == "[", i + 1 < hi, c[i + 1] == "^", var end = footnoteEnd(i, hi) {
                if i == 0, end < hi, c[end] == ":" { end += 1 }
                flush()
                out.append(st.literal(String(c[i..<end])))
                i = end
                continue
            }

            // 链接
            if ch == "[", let m = linkAt(i, hi) {
                flush()
                var inner = st
                inner.link = m.url
                inner.title = m.title
                let label = parse(m.labelLo, m.labelHi, inner)
                // 链接文字为空或只有空格（如 [](网址)、[<b></b>](网址)）：显示不出链接，原样当文字，网址不丢
                if label.allSatisfy({ !$0.code && !$0.literal && $0.image == nil && $0.text.allSatisfy(\.isWhitespace) }) {
                    out.append(st.literal(String(c[i..<m.end])))
                    i = m.end
                    continue
                }
                out += label
                i = m.end
                continue
            }

            // 引用式链接 [文字][编号]、[文字][]：原样保留（地址写在文中别处的 [编号]: 网址 里）
            if ch == "[", let close = find("]", from: i + 1, hi), close + 1 < hi, c[close + 1] == "[",
               let end = find("]", from: close + 2, hi) {
                flush()
                out.append(st.literal(String(c[i...end])))
                i = end + 1
                continue
            }

            if ch == "<" {
                // <br>：段内换行
                if let len = ["<br>", "<br/>", "<br />"].first(where: { matches($0, at: i, hi) })?.count {
                    flush()
                    out.append(st.run("\u{2028}"))
                    i += len
                    continue
                }
                // <u> <sup> <sub> <kbd> <mark> 等成对的标签
                if let tag = InlineStyle.tags.first(where: { matches("<\($0)>", at: i, hi) }),
                   let close = find("</\(tag)>", from: i + tag.count + 2, hi) {
                    flush()
                    out += parse(i + tag.count + 2, close, st.with(tag: tag))
                    i = close + tag.count + 3
                    continue
                }
                // <https://自动链接>
                if let end = find(">", from: i + 1, hi) {
                    let url = String(c[(i + 1)..<end])
                    if isAutolink(url) {
                        flush()
                        var r = st.run(url)
                        r.link = url
                        r.title = nil
                        out.append(r)
                        i = end + 1
                        continue
                    }
                }
                // 其他 HTML 标签和注释（<span style=…>、<!-- … -->）：原样保留
                if let end = htmlTagEnd(i, hi) {
                    flush()
                    out.append(st.literal(String(c[i..<end])))
                    i = end
                    continue
                }
            }

            // $$行内公式$$：原样保留
            if ch == "$", i + 1 < hi, c[i + 1] == "$", let close = find("$$", from: i + 2, hi), close > i + 2 {
                flush()
                out.append(st.literal(String(c[i..<(close + 2)])))
                i = close + 2
                continue
            }

            // $公式$：原样保留
            if ch == "$", let end = mathEnd(i, hi) {
                flush()
                out.append(st.literal(String(c[i..<end])))
                i = end
                continue
            }

            // 强调：* ** *** _ __ ___ ~~ ==
            if ch == "*" || ch == "_" || ch == "~" || ch == "=" {
                let n = runLength(ch, i, hi)
                var style = st
                var usable = true
                if ch == "~" {
                    if n == 2 { style.strike = true } else { usable = false }
                } else if ch == "=" {
                    if n == 2 { style.highlight = true } else { usable = false }
                } else if n == 1 {
                    style.italic = true
                } else if n == 2 {
                    style.bold = true
                } else if n == 3 {
                    style.bold = true
                    style.italic = true
                } else {
                    usable = false
                }
                if usable, canOpen(ch, i, n, hi), let close = closingDelimiter(ch, n, from: i + n, hi) {
                    flush()
                    out += parse(i + n, close, style)
                    i = close + n
                    continue
                }
                // ***a* b**：先按粗体处理，剩下的 * 在内部作为斜体
                if n == 3, ch == "*" || ch == "_", canOpen(ch, i, n, hi), let close = closingDelimiter(ch, 2, from: i + 2, hi) {
                    flush()
                    var bold = st
                    bold.bold = true
                    out += parse(i + 2, close, bold)
                    i = close + 2
                    continue
                }
                buf += String(repeating: ch, count: n)
                i += n
                continue
            }

            buf.append(ch)
            i += 1
        }
        flush()
        return out
    }

    // MARK: - 辅助

    /// 图片说明里的反斜杠转义还原成原字，和写回时的转义对应
    private func unescaped(_ lo: Int, _ hi: Int) -> String {
        var out = ""
        var i = lo
        while i < hi {
            if c[i] == "\\", i + 1 < hi, isPunct(c[i + 1]) { out.append(c[i + 1]); i += 2 } else { out.append(c[i]); i += 1 }
        }
        return out
    }

    private func isPunct(_ ch: Character) -> Bool {
        "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".contains(ch)
    }

    private func isWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber
    }

    private func runLength(_ ch: Character, _ i: Int, _ hi: Int) -> Int {
        var n = 0
        while i + n < hi && c[i + n] == ch { n += 1 }
        return n
    }

    private func matches(_ s: String, at i: Int, _ hi: Int) -> Bool {
        let p = Array(s)
        guard i + p.count <= hi else { return false }
        return Array(c[i..<(i + p.count)]) == p
    }

    private func find(_ s: String, from: Int, _ hi: Int) -> Int? {
        var j = from
        while j < hi {
            if matches(s, at: j, hi) { return j }
            j += 1
        }
        return nil
    }

    private func isAutolink(_ s: String) -> Bool {
        let lower = s.lowercased()
        return (lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:"))
            && !s.contains(where: { $0.isWhitespace })
    }

    private func closingBackticks(_ n: Int, from: Int, _ hi: Int) -> Int? {
        var j = from
        while j < hi {
            if c[j] == "`" {
                let m = runLength("`", j, hi)
                if m == n { return j }
                j += m
            } else {
                j += 1
            }
        }
        return nil
    }

    /// 起始标记之后必须紧跟非空白字符；_ 不能出现在单词中间
    private func canOpen(_ ch: Character, _ i: Int, _ n: Int, _ hi: Int) -> Bool {
        guard i + n < hi, !c[i + n].isWhitespace else { return false }
        if ch == "_", i > 0, isWordChar(c[i - 1]) { return false }
        return true
    }

    private func closingDelimiter(_ ch: Character, _ n: Int, from start: Int, _ hi: Int) -> Int? {
        var j = start
        while j < hi {
            if c[j] == "\\" {
                j += 2
                continue
            }
            if let end = MarkdownCodec.wikiLinkEnd(c, j, hi) {
                j = end
                continue
            }
            if c[j] == ch {
                let m = runLength(ch, j, hi)
                if m == n, j > start, !c[j - 1].isWhitespace,
                   ch != "_" || !(j + m < hi && isWordChar(c[j + m])) {
                    return j
                }
                // *斜**体***：*** 里前面的 ** 关里面的粗体，最后的 * 关这个斜体
                if m == 3, n < 3, ch == "*", j > start, !c[j - 1].isWhitespace, (start..<j).contains(where: { c[$0] == ch }) {
                    return j + m - n
                }
                j += m
                continue
            }
            j += 1
        }
        return nil
    }

    /// c[i] 开始的 HTML 标签或注释的结束位置（不含）。像“1 < 2 且 3 > 2”这样的不算
    private func htmlTagEnd(_ i: Int, _ hi: Int) -> Int? {
        if matches("<!--", at: i, hi), let close = find("-->", from: i + 4, hi) { return close + 3 }
        var j = i + 1
        if j < hi, c[j] == "/" { j += 1 }
        guard j < hi, c[j].isASCII, c[j].isLetter else { return nil }
        while j < hi, c[j].isASCII, c[j].isLetter || c[j].isNumber || c[j] == "-" { j += 1 }
        guard j < hi, c[j] == ">" || c[j] == "/" || c[j].isWhitespace else { return nil }
        // 引号里的 < > 是属性值的一部分（<img alt="a > b">）
        var quote: Character?
        while j < hi {
            let ch = c[j]
            if let q = quote { if ch == q { quote = nil } }
            else if ch == "\"" || ch == "'" { quote = ch }
            else if ch == ">" { return j + 1 }
            else if ch == "<" { return nil }
            j += 1
        }
        return nil
    }

    /// [^标签] 的结束位置（不含）
    private func footnoteEnd(_ i: Int, _ hi: Int) -> Int? {
        var j = i + 2
        while j < hi, c[j] != "]", !c[j].isWhitespace, c[j] != "[" { j += 1 }
        guard j < hi, c[j] == "]", j > i + 2 else { return nil }
        return j + 1
    }

    /// \(...\) 的结束位置（不含）；里面要有字
    private func parenMathEnd(_ i: Int, _ hi: Int) -> Int? {
        var j = i + 2
        while j + 1 < hi {
            if c[j] == "\\", c[j + 1] == ")" {
                return c[(i + 2)..<j].contains { !$0.isWhitespace } ? j + 2 : nil
            }
            j += 1
        }
        return nil
    }

    /// $...$ 的结束位置（不含）。像 $5 和 $10 这样的金额不算公式。
    private func mathEnd(_ i: Int, _ hi: Int) -> Int? {
        guard i + 1 < hi, !c[i + 1].isWhitespace, c[i + 1] != "$" else { return nil }
        var j = i + 2
        while j < hi {
            if c[j] == "$", c[j - 1] != "\\", !c[j - 1].isWhitespace {
                if j + 1 < hi && c[j + 1].isNumber { return nil }
                return j + 1
            }
            j += 1
        }
        return nil
    }

    /// 从 c[open] == "[" 开始匹配 [文字](地址 "标题")
    private func linkAt(_ open: Int, _ hi: Int) -> LinkMatch? {
        var depth = 0
        var j = open
        var close: Int?
        while j < hi {
            if c[j] == "\\" {
                j += 2
                continue
            }
            // 行内代码里的 ] 不算链接文字的结尾
            if c[j] == "`" {
                let n = runLength("`", j, hi)
                if let end = closingBackticks(n, from: j + n, hi) { j = end + n; continue }
                j += n
                continue
            }
            if c[j] == "[" {
                depth += 1
            } else if c[j] == "]" {
                depth -= 1
                if depth == 0 {
                    close = j
                    break
                }
            }
            j += 1
        }
        guard let k = close, k + 1 < hi, c[k + 1] == "(" else { return nil }
        let start = k + 2
        var q = start
        var paren = 0
        while q < hi {
            if c[q] == "(" {
                paren += 1
            } else if c[q] == ")" {
                if paren == 0 { break }
                paren -= 1
            }
            q += 1
        }
        guard q < hi else { return nil }
        var dest = String(c[start..<q]).trimmingCharacters(in: .whitespaces)
        var title: String?
        // <a b.png> 里可以有空格，其他写法第一个空格后是提示文字
        let split = dest.hasPrefix("<") ? dest.firstIndex(of: ">").map { dest.index(after: $0) } : dest.firstIndex(of: " ")
        if let split, split < dest.endIndex {
            let rest = dest[split...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { title = rest }
            dest = String(dest[..<split])
        }
        if dest.hasPrefix("<") && dest.hasSuffix(">") { dest = String(dest.dropFirst().dropLast()) }
        return LinkMatch(labelLo: open + 1, labelHi: k, url: dest, title: title, end: q + 1)
    }
}
