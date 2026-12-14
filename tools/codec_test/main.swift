import Foundation

var failures = 0
func check(_ name: String, _ input: String, _ expected: String? = nil) {
    let blocks = MarkdownCodec.parse(input)
    let out = MarkdownCodec.serialize(blocks)
    let want = expected ?? input
    // 再次往返必须稳定
    let again = MarkdownCodec.serialize(MarkdownCodec.parse(out))
    if out != want || again != out {
        failures += 1
        print("FAIL \(name)\n--- want\n\(want)--- got\n\(out)--- again\n\(again)")
    } else {
        print("ok   \(name)")
    }
}

check("heading+para", "# 标题\n\n正文 **粗体** 和 *斜体*。\n")
check("lists", "- a\n- b\n  - c\n\n1. x\n2. y\n")
check("tasks", "- [ ] 未完成\n- [x] 已完成\n")
check("斜体里套粗体，结尾连在一起", "*斜**体***\n")
check("粗体里套斜体，结尾连在一起", "**粗*斜***\n")
check("粗斜交错：用 <b> 免得 ***** 读错", "*斜**体***<b>。</b>\n")
check("列表代码块后紧跟正文", "1. 步骤\n   ```sh\n   ls\n   ```\n正文\n", "1. 步骤\n   ```sh\n   ls\n   ```\n\n正文\n")
check("列表代码块后的嵌套项", "- a\n  - b\n    ```\n    x\n    ```\n    - c\n- d\n")
check("quote", "> 引用一\n> 引用二\n")
check("code", "```swift\nlet a = 1\n```\n")
check("table", "| 列 1 | 列 2 |\n| --- | --- |\n| a | b\\|c |\n")
check("rule", "上\n\n---\n\n下\n")
check("link+image", "看 [官网](https://example.com) 和 ![图](images/a%20b.png)\n")
check("underline+strike", "<u>下划线</u> ~~删除~~ `code`\n")
check("math", "公式 $E=mc^2$ 与金额 \\$5\n")
check("rawhtml", "<div>\n原样\n</div>\n")
check("mathblock", "$$\nx^2\n$$\n")
check("escapes", "a\\*b snake_case \\_x\\_ 1. 不是列表\n")
check("nested", "***粗斜*** **粗 *斜* 粗**\n")
check("empty para", "a\n\n&nbsp;\n\nb\n")
check("soft wrap", "第一行\n第二行\n")
check("4-space nested", "- a\n    - b\n", "- a\n  - b\n")
check("star bullets", "* a\n* b\n", "- a\n- b\n")
check("heading closing", "## 标题 ##\n", "## 标题\n")
check("crlf", "a\r\n\r\nb\r\n", "a\n\nb\n")
check("empty", "", "")
check("hash text", "\\# 不是标题\n")

// 模型 → Markdown：样式边界与空白
let runs = [MDRun(text: "粗体 ", bold: true), MDRun(text: "普通"), MDRun(text: " 斜", italic: true)]
let s = MarkdownCodec.inline(runs)
print(s == "**粗体** 普通 *斜*" ? "ok   whitespace" : "FAIL whitespace: \(s)")
if s != "**粗体** 普通 *斜*" { failures += 1 }
let adj = MarkdownCodec.inline([MDRun(text: "a", bold: true), MDRun(text: "b", bold: true, underline: true)])
print(adj == "**a<u>b</u>**" ? "ok   adjacent" : "FAIL adjacent: \(adj)")
if adj != "**a<u>b</u>**" { failures += 1 }
// 换行后的一行会被读成列表、标题时改回空格
let soft = MarkdownCodec.serialize([.line(MDLine(kind: .body, runs: [MDRun(text: "a\n- b\n=\nc")]))])
print(soft == "a - b =\nc\n" ? "ok   soft break fallback" : "FAIL soft break fallback: \(soft)")
if soft != "a - b =\nc\n" { failures += 1 }

check("bullet then ordered nested", "- a\n  1. x\n  2. y\n- b\n")
check("triple fallback", "***a* b**\n")
check("highlight", "==重点== a = b, x \\=\\= y\n", "==重点== a = b, x == y\n")   // 后面没有成对的 ==，不用转义
check("footnote", "正文[^1]\n\n[^1]: 脚注内容\n")
check("details", "<details>\n<summary>点击展开 & 查看</summary>\n\n- 项目\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n</details>\n", "<details>\n<summary>点击展开 &amp; 查看</summary>\n\n- 项目\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n</details>\n")
// 单页表示不了的写法：原样保存，或换成意思相同的写法
check("YAML 信息", "---\ntitle: 测试\ntags: [a, b]\n---\n\n正文\n")
do {
    let front = " ---\t\r\ntitle: Old\r\n...  "
    let body = "\r\n<div>HTML</div>\n正文"
    let source = "\u{FEFF}" + front + body
    let found = MarkdownCodec.yamlFrontMatter(in: source)
    let ok = found.map { String(source[$0.range]) == front && String(source[$0.range.upperBound...]) == body && $0.lineCount == 3 } == true
        && MarkdownCodec.yamlFrontMatter(in: "\n" + source.dropFirst()) == nil
        && MarkdownCodec.yamlFrontMatter(in: "---\n无闭合标记") == nil
    print(ok ? "ok   YAML range excludes BOM and adjacent body" : "FAIL YAML range excludes BOM and adjacent body")
    if !ok { failures += 1 }

    let bom = "\u{FEFF}", newFront = "---\r\ntitle: New\r\n---"
    let editedBody = "\r\n<div>源文修改</div>\n后来输入，文末无换行"
    let inserted = newFront + "\r\n\r\n"
    let inverseOK = MarkdownCodec.replacingYAMLFrontMatterPrefix(newFront, with: front, in: bom + newFront + editedBody) == bom + front + editedBody
        && MarkdownCodec.replacingYAMLFrontMatterPrefix(inserted, with: "", in: bom + inserted + editedBody) == bom + editedBody
        && MarkdownCodec.replacingYAMLFrontMatterPrefix("", with: inserted, in: bom + editedBody) == bom + inserted + editedBody
        && MarkdownCodec.replacingYAMLFrontMatterPrefix("", with: inserted, in: source) == nil
        && MarkdownCodec.replacingYAMLFrontMatterPrefix(newFront, with: front, in: source) == nil
        && MarkdownCodec.replacingYAMLFrontMatterPrefix(newFront, with: front, in: newFront + "文末分隔不是 YAML") == nil
    print(inverseOK ? "ok   YAML undo/redo preserves later body edits and rejects conflicts" : "FAIL YAML undo/redo preserves later body edits and rejects conflicts")
    if !inverseOK { failures += 1 }
}
check("引用式链接", "见[说明][1]和[另一个][]。\n\n[1]: https://example.com \"标题\"\n[另一个]: https://example.org\n")
check("强制换行", "行一  \n行二\\\n行三\n", "行一<br>行二<br>行三\n")
check("行尾的普通反斜杠", "路径 C:\\\\\n下一行\n")
check("链接和图片的提示文字", "见[说明](https://example.com \"标题\")和![图](a.png 'b')。\n")
check("中文段落里的换行", "第一行\n第二行，**粗\n体**\n第三行\n")
check("标题里的换行", "标题\n接着\n===\n", "# 标题 接着\n")
check("多行脚注", "正文[^1]\n\n[^1]: 第一行\n    第二行\n\n    第二段\n\n后面\n")
check("一行脚注后接正文", "[^1]: 脚注\n\n正文\n")
check("缩进代码", "正文\n\n    代码 1\n\n    代码 2\n", "正文\n\n```\n代码 1\n\n代码 2\n```\n")
check("编号从 5 开始", "5. 五\n6. 六\n")
check("编号被代码打断", "1. 一\n\n```\nx\n```\n\n2. 二\n")
check("编号里有嵌套", "1. 一\n  - 子项\n2. 二\n", "1. 一\n   - 子项\n2. 二\n")
// 下一层缩进到上一层的文字开头，否则其他软件会读成同级
check("编号下嵌套 3 格", "1. 第一步\n   - 子项 a\n   - 子项 b\n2. 第二步\n")
check("两位编号下嵌套 4 格", "10. 十\n    - 子项\n")
check("三层混合", "1. 一\n   - 二\n     1. 三\n")
check("待办下嵌套 2 格", "- [ ] 待办\n  - 子项\n")
// 列表项里的代码块（AI 常写）：拆成列表项和代码块，保存时缩进回去，编号接着数
check("列表项里的代码块", "1. 安装：\n\n   ```bash\n   npm i\n   ```\n\n2. 运行\n")
check("无序列表里的代码块", "- 例子：\n\n  ```python\n  print(1)\n\n  x = 2\n  ```\n\n- 下一项\n")
check("代码块在最后一项", "1. 一\n2. 二：\n\n   ```\n   code\n   ```\n")
check("两位编号的代码块", "10. 十：\n\n    ```\n    x\n    ```\n\n11. 十一\n")
check("列表后面不缩进的代码块不归列表", "1. 一\n\n```\nx\n```\n")
// 还有续段时仍整块原样保存
check("列表项里有续段和代码", "1. 一\n\n   续段\n\n   ```\n   x\n   ```\n")
// AI 工具常用的公式写法
check("行内 \\( \\)", "质能方程 \\(E=mc^2\\) 很有名。\n")
check("公式块 \\[ \\]", "\\[\n\\int_0^1 x\\,dx = \\frac12\n\\]\n")
check("单行 \\[ \\]", "\\[ a^2+b^2=c^2 \\]\n")
check("没有结尾的 \\(", "括号 \\(不是公式\n", "括号 (不是公式\n")
check("引用里的列表", "> 引用\n>\n> - 列表\n>   - 嵌套\n")
check("列表续段", "- 一\n\n  续段\n- 二\n")
check("列表里的代码", "1. 一\n   ```\n   代码\n   ```\n2. 二\n")
check("删除线前后紧挨的 ~", "\\~~~删除~~\\~ 和 \\===高亮==\\=\n")
check("段落后紧跟表格（不空行）", "【分镜】文字\n| a | b |\n| --- | --- |\n| 1 | 2 |\n", "【分镜】文字\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n")
check("段落里有竖线但不是表格", "一 | 二\n三 | 四\n")
check("段落里有竖线、下面是 ---：二级标题不是表格", "文字\na | b\n---\n", "## 文字 a | b\n")
check("表格对齐", "| 左 | 中 | 右 | 默认 |\n| :-- | :-: | --: | --- |\n| 1 | 2 | 3 | 4 |\n")
check("下划线式标题", "标题\n===\n\n副标题\n---\n\n正文\n\n---\n", "# 标题\n\n## 副标题\n\n正文\n\n---\n")
check("列表续行", "- 一\n接着写\n- 二\n", "- 一\n  接着写\n- 二\n")
check("列表续行（缩进）", "- 一\n  接着写\n  - 子项\n    子项续行\n\n1. 编号\n   续行\n\n- [ ] 待办\n      续行\n")
check("引用续行不带 >", "> 引用一\n接着写\n\n正文\n", "> 引用一\n> 接着写\n\n正文\n")
check("引用空行后的正文", "> 引用\n>\n正文\n", "> 引用\n>\n\n正文\n")
check("details open", "<details open>\n<summary>标题</summary>\n\n内容\n\n</details>\n")
check("details multiline opener", "<details\n  open data-x=\">\">\n<summary>标题</summary>\n\n内容\n\n</details>\n", "<details open>\n<summary>标题</summary>\n\n内容\n\n</details>\n")
check("details multiline nested opener", "<details>\n<summary>外</summary>\n\n<details\n open>\n<summary>内</summary>\n\n内容\n\n</details>\n\n外层内容\n\n</details>\n", "<details>\n<summary>外</summary>\n\n<details open>\n<summary>内</summary>\n\n内容\n\n</details>\n\n外层内容\n\n</details>\n")
check("details prefix is not a tag", "<details-widget>相似标签</details-widget>\n\n# 后文\n")
check("details similar nested tag does not consume following text", "<DETAILS data-x=\" open > \" >\n<summary>标题</summary>\n\n<details-other>内文</details-other>\n\n</DETAILS >\n\n# 后文\n", "<details>\n<summary>标题</summary>\n\n<details-other>内文</details-other>\n\n</details>\n\n# 后文\n")
for input in ["<details", "<details open", "<details data-x=\">\"", "<details open\n\n# 后文"] {
    let parsed = MarkdownCodec.parse(input)
    let remainsLiteral = !parsed.contains { if case .details = $0 { return true }; return false }
        && MarkdownCodec.serialize(parsed, preserving: input) == input
    print(remainsLiteral ? "ok   incomplete details: \(input.debugDescription)" : "FAIL incomplete details: \(input.debugDescription)")
    if !remainsLiteral { failures += 1 }
}
check("details nested", "前\n\n<details><summary>外</summary>\n\n<details>\n<summary>内</summary>\n\n内容\n\n</details>\n\n</details>\n\n后\n", "前\n\n<details>\n<summary>外</summary>\n\n<details>\n<summary>内</summary>\n\n内容\n\n</details>\n\n</details>\n\n后\n")
check("details tags inside inline code remain literal", "<details>\n<summary>标题</summary>\n\n保留 `</details>` 和 `` `<details>` ``。\n\n还有内容。\n\n</details>\n\n# 后文\n")
check("details tags inside multiline inline code remain literal", "<details>\n<summary>标题</summary>\n\n保留 `第一行\n还有 </details>\n第三行`。\n\n还有内容。\n\n</details>\n\n# 后文\n")
check("details tags inside HTML comments remain literal", "<details>\n<summary>标题</summary>\n\n<!-- 行内 </details> -->\n\n<!--\n</details>\n<details\n open>\n` -->\n\n还有内容。\n\n</details>\n\n# 后文\n")
check("sup sub kbd", "H<sub>2</sub>O 与 x<sup>2</sup>，按 <kbd>⌘S</kbd> 保存\n")
check("line break", "第一行<br>第二行\n")
check("html tags", "<b>粗</b> <mark>亮</mark>\n", "**粗** ==亮==\n")
check("literal tag", "\\<sup>不是上标\n")
check("callout", "> [!NOTE]\n> 提示内容\n")
check("two callouts", "> [!TIP]\n> 一\n\n> [!WARNING]\n> 二\n")
check("callout warning", "> [!WARNING]\n> 小心\n\n正文\n")
// [[双链]]：AI 工具的记忆、笔记常用，不能转义
check("双链", "见 [[读书会]] 和 ![[图.png]]。\n")
check("双链 别名和小节", "[[笔记#小节|别名]] [[a_b]] [[_下划线_]]\n")
check("双链 里的符号不算格式", "[[a*b]] 和 *斜体* [[c`d]] [[e$f]] [[g*h]]\n")
check("双链 在粗体里", "**见 [[读书会]] 后** ~~[[旧]]~~\n")
check("双链 在列表引用标题", "# [[标题]]\n\n- [[项]]\n- [ ] [[待办]]\n\n> [[引用]]\n")
check("双链 在表格", "| [[甲\\|别名]] | [[乙]] |\n| --- | --- |\n| [[丙]] | b |\n")
check("斜体跨过双链", "*a [[b*c]] d*\n")
check("多行正文", "[[一]]\n[[二]]\n")
check("已被转义的双链恢复", "见 \\[\\[读书会\\]\\]。\n", "见 [[读书会]]。\n")
check("转义的括号后面跟 ( 不能变成链接", "\\[\\[a\\]\\](b)\n")
check("转义的括号后面跟 [ ", "\\[\\[a\\]\\]\\[b\\]\n")
check("链接文字带方括号", "[\\[a\\]](https://example.com)\n")
// 普通的方括号不转义；会被读成链接、脚注、提示框、待办的才转义
check("编号和注", "参考 [1] 和 [注]，还有 a[0]。\n")
check("一行只有方括号", "[1]\n")
check("数组写法", "见 [[1,2],[3,4]] 和 [[]]\n")
check("以前被转义的方括号恢复", "见 \\[1\\] 和 \\[\\[1,2\\],\\[3,4\\]\\]\n", "见 [1] 和 [[1,2],[3,4]]\n")
check("后面跟 ( 仍转义", "见 \\[a\\](b)\n")
check("后面跟 : 仍转义", "\\[a\\]: b\n")
check("脚注写法仍转义", "见 \\[^1\\]\n")
check("提示框写法仍转义", "> \\[!NOTE\\]\n")
check("待办写法仍转义", "- \\[ \\] 不是待办\n- \\[x\\] 也不是\n")
check("后面紧跟其他格式仍转义", "\\[a\\]**b** 和 \\[c\\][d](https://example.com)\n")
check("后面有空格不用转义", "[a] **b**\n")
check("表格里的 [x]", "| [x] | [ ] |\n| --- | --- |\n| [1] | y |\n")
// 图片外层的链接、图片地址的写法：保存后不变
check("带链接的图片", "[![徽章](a.png)](https://example.com)\n")
check("带链接的图片和提示文字", "[![徽章](a.png \"图\")](https://example.com \"链\")\n")
check("一行几个带链接的徽章", "[![a](a.svg)](#a) [![b](b.svg)](#b) [![c](c.svg)](#c)\n")
check("链接里文字加图片", "[看 ![i](i.png) 这里](https://example.com)\n")
check("图片地址的编码", "![a](https://x.io/%E5%B9%B3%E5%8F%B0-macOS%2014%2B?s=1&l=a) ![b](图片/a%20b.png) ![c](100%25.png)\n")
check("图片地址没编码", "![a](图 片.png)\n", "![a](图 片.png)\n")
check("图片地址尖括号", "![a](<图 片.png>)\n", "![a](图%20片.png)\n")
check("图片地址尖括号和提示文字", "![a](<图 片.png> \"题\")\n", "![a](图%20片.png \"题\")\n")
check("引用式定义不受影响","见 [1]。\n\n[1]: https://example.com\n")
// 改过的段落用标准写法，但不能改变意思，也不多加转义
check("金额", "价格 $99 一年\n\n$5 和 $10\n\nA$ 和 B$\n")
check("金额和公式同在", "公式 $x$ 金额 \\$5\n")
check("反斜杠", "路径 C:\\Users\\a 和 \\n\n")
check("转义的反斜杠恢复", "C:\\\\Users\n", "C:\\Users\n")
check("句尾的反斜杠", "结尾 C:\\\\\n")
check("反斜杠后是标点", "\\\\* 不是转义\n")
check("空格中间的星号", "2 * 3 * 4 和 *斜*\n")
check("星号开头仍转义", "\\* 不是列表\n")
check("小于号", "1 < 2 且 3 > 2，a<3\n", "1 < 2 且 3 > 2，a<3\n")
check("HTML 写法仍转义", "\\<b>字\n")
check("单个波浪号", "~近似~ 和 ~~删除~~，H~2~O\n")
check("转义的双波浪号", "\\~\\~不是删除线\n", "\\~~不是删除线\n")   // 行首的仍转义
check("行内 HTML", "<span style=\"color:red\">红</span> 文字 <!-- 注 --> <a href=\"x\">链</a><br/>后\n", "<span style=\"color:red\">红</span> 文字 <!-- 注 --> <a href=\"x\">链</a><br>后\n")
check("行内 $$", "行内 $$x$$ 公式\n")
check("代码块信息", "```python title=\"a.py\" {1,3}\nx\n```\n")
check("带标题的提示框", "> [!TIP] 标题\n> 内容\n")
check("提示框写法不在开头", "见 \\[!TIP\\] 这里\n")
check("空代码块", "```\n```\n")
check("围栏语言行里有反引号", "~~~a `b`\nx\n~~~\n")
check("HTML 后接公式块", "<div>hi</div>\n\n$$\nx^2\n$$\n")
check("折叠块里的代码中有 </details>", "<details>\n<summary>示例</summary>\n\n```html\n</details>\n```\n\n后面文字\n\n</details>\n")
check("图片说明里的转义", "![figure \\[1\\]](a.png)\n")
check("链接包着公式", "[$E=mc^2$](https://example.com)\n")
check("链接里有公式", "[see $x$ here](https://example.com)\n")
check("段末 <br>", "**Bold**<br>\n")
check("列表项里两个代码块", "1. Setup\n\n   ```sh\n   a\n   ```\n\n   ```sh\n   b\n   ```\n\n2. Run\n")
check("表格里图片说明有 |", "| Col |\n| --- |\n| ![a\\|b](a.png) |\n")
// 列表项下面缩进写引用、标题、HTML、分隔线、公式：以前打开就崩溃（解析没完没了地调用自己），现在整块原样保存
for s in ["- a\n  > 引用\n", "- a\n  # 标题\n", "1. 步骤\n   <br>\n", "- a\n <div>\n", "- a\n  ---\n", "- a\n  $$x$$\n", "- a\n  - b\n    > q\n", "- a\n <details>\nx\n</details>\n"] {
    check("列表项下的缩进内容 \(s.debugDescription)", s)
}

// 保存时没改过的段落保持原文
func checkKeep(_ name: String, _ base: String, _ want: String, edit: (inout [MDBlock]) -> Void) {
    var blocks = MarkdownCodec.parse(base)
    edit(&blocks)
    let got = MarkdownCodec.serialize(blocks, preserving: base)
    let again = MarkdownCodec.serialize(blocks, preserving: got)
    if got != want || again != got {
        failures += 1
        print("FAIL \(name)\n--- want\n\(want.debugDescription)\n--- got\n\(got.debugDescription)\n--- again\n\(again.debugDescription)")
    } else {
        print("ok   \(name)")
    }
}
func body(_ s: String) -> MDBlock { .line(MDLine(kind: .body, runs: [MDRun(text: s)])) }
for src in ["**新功能**\n- 一\n", "# 标题\n正文\n", "价格 $99\n", "路径 C:\\Users\\a\n", "2 * 3 * 4\n", "<span>行内</span>\n", "行内 $$x$$\n",
            "```python title=\"a.py\"\nx\n```\n", "- 一\n\n- 二\n", "1. 一\n1. 二\n", "    缩进\n", "没有换行", "多个空行\n\n\n\n", "\n\n开头空行\n", "a\r\nb\r\n", "\u{FEFF}带 BOM\n", "> [!TIP] 标题\n> 内容\n", "第一行  \n第二行\n"] {
    checkKeep("不改就不动 \(src.prefix(6).debugDescription)", src, src) { _ in }
}
let doc = "价格 $99\n# 标题\n正文 C:\\a\n- 一\n\n- 二\n\n\n```python title=\"a\"\nx\n```\n改这里\n\n<span>尾</span>"
let idx = MarkdownCodec.parse(doc).firstIndex { MarkdownCodec.serialize([$0]) == "改这里\n" }!
checkKeep("只改一段", doc, doc.replacingOccurrences(of: "改这里", with: "新* 的")) { $0[idx] = body("新* 的") }
checkKeep("在中间加一段", "a $1\n\nb $2\n", "a $1\n\n新\n\nb $2\n") { $0.insert(body("新"), at: 1) }
checkKeep("删掉一段", "a $1\n\nb\n\n\nc $3\n", "a $1\n\nc $3\n") { $0.remove(at: 1) }
checkKeep("交换两段", "a $1\n\nb $2\n", "b $2\n\na $1\n") { $0.swapAt(0, 1) }
checkKeep("改最后一段：结尾照旧", "a $1\n\nb", "a $1\n\n新") { $0[1] = body("新") }
checkKeep("原地改紧贴的段落：间隔不变", "说明：\n- 一\n- 二\n# 题\n正文\n", "说明：\n- 改\n- 二\n# 题\n新\n") { $0[1] = .line(MDLine(kind: .bullet(0), runs: [MDRun(text: "改")])); $0[4] = body("新") }
checkKeep("标题改成正文：不能和下一段连起来", "# 题\n正文 $\n", "新\n\n正文 $\n") { $0[0] = body("新") }
checkKeep("连续改两段", "a\n\n\nb\n\n\nc $\n", "新\n\n\n二\n\n\nc $\n") { $0[0] = body("新"); $0[1] = body("二") }
checkKeep("相同的段落只改第二个", "同 $\n\n同 $\n\n尾 $\n", "同 $\n\n新\n\n尾 $\n") { $0[1] = body("新") }
checkKeep("列表中间插入：后面的编号要变", "1. 一 $\n2. 二 $\n", "1. 一 $\n2. 新\n3. 二 $\n") { $0.insert(.line(MDLine(kind: .ordered(0), runs: [MDRun(text: "新")])), at: 1) }
checkKeep("CRLF 文件", "a $1\r\n\r\nb\r\n", "a $1\r\n\r\n新\r\n") { $0[1] = body("新") }
checkKeep("BOM 文件", "\u{FEFF}a $1\n\nb\n", "\u{FEFF}a $1\n\n新\n") { $0[1] = body("新") }
checkKeep("开头的空行和 YAML", "\n---\n\na $1\n\nb\n", "\n---\n\na $1\n\n新\n") { $0[$0.count - 1] = body("新") }
checkKeep("YAML 不变", "---\nt:  x\n---\n\n\na $1\n\nb\n", "---\nt:  x\n---\n\n\na $1\n\n新\n") { $0[$0.count - 1] = body("新") }
checkKeep("全部删掉", "a\n\nb\n", "") { $0 = [] }
// 相邻原样内容：保存时不改原文，紧挨着的两段导出时也不多插空行（RichBridge 往返见 editor_test）
let tightRawCases: [(String, String)] = [
    ("YAML + HTML", "---\ntitle: Demo\n---\n<div>HTML</div>\n"),
    ("复杂引用 + HTML", "> - item\n<div>HTML</div>\n"),
    ("复杂列表 + HTML", "- item\n\n  para 2\n<div>HTML</div>\n"),
    ("多行脚注", "[^1]: line 1\n    line 2\n[^2]: line 3\n    line 4\n"),
]
for (label, src) in tightRawCases {
    checkKeep("相邻原样内容不改：\(label)", src, src) { _ in }
    check("相邻原样内容导出：\(label)", src)
}
for (label, src) in [
    ("两个空行隔开的 HTML", "<div>a</div>\n\n\n<div>b</div>\n"),
    ("无结尾换行的两个 HTML", "<div>a</div>\n\n<div>b</div>"),
    ("两个 HTML 后接正文", "<div>a</div>\n\n<div>b</div>\n\n\n正文\n"),
] {
    checkKeep("相邻原样内容不改：\(label)", src, src) { _ in }
}
// 引用分隔改动：合并或拆分两段引用时，保存要按新的分隔写回
checkKeep("引用分隔保存：普通引用并入提示框", "> [!NOTE]\n> a\n\n> b\n", "> [!NOTE]\n> a\n> b\n") {
    $0 = MarkdownCodec.parse("> [!NOTE]\n> a\n> b\n")
}
checkKeep("引用分隔保存：两段引用合并并修改", "> a\n\n> b\n", "> a\n> b2\n") {
    $0 = MarkdownCodec.parse("> a\n> b2\n")
}
checkKeep("引用分隔保存：一段引用拆成两段", "> a\n> b\n", "> a\n\n> b\n") {
    if case .line(var l) = $0[1] { l.quoteStart = true; $0[1] = .line(l) }
}
// 空的链接文字：整段原样保留，网址不丢
check("空链接文字", "看 [](https://example.com) 这里\n")
check("空格链接文字", "看 [ ](https://example.com) 这里\n")
// 强制换行：行尾反斜杠后有空格时反斜杠是普通字符；行内代码里的换行不变成 <br>
check("反斜杠后两个空格换行", "C:\\  \n下一行\n", "C:\\\\<br>下一行\n")
check("行内代码里的换行", "`foo\\\nbar`\n")
// 表格：紧跟的标题另起一块；--- 上面一行带 | 但列数不同时是二级标题
check("表格后紧跟标题", "| A | B |\n| --- | --- |\n| 1 | 2 |\n## 小节 A | B\n", "| A | B |\n| --- | --- |\n| 1 | 2 |\n\n## 小节 A | B\n")
check("带竖线的二级标题", "甲 | 乙\n---\n", "## 甲 | 乙\n")
// 强制换行：没配对的反引号、转义的反引号、[[…]] 不算行内代码
check("没配对的反引号后的强制换行", "a ` b  \nc\n", "a ` b<br>c\n")
check("转义反引号后的强制换行", "\\`foo  \nbar\n", "\\`foo<br>bar\n")
check("双反引号没配对后的强制换行", "`` note `ok`  \nnext\n", "\\`\\` note `ok`<br>next\n")
check("双链里的反引号后的强制换行", "[[a`b]]  \nnext\n", "[[a`b]]<br>next\n")
check("转义反引号后的行内代码里换行", "\\` `foo\\\nbar`\n")
// 表格行开头是图片、公式、数字加点时仍是表格的一行
check("表格行以图片开头", "Icon | Name\n--- | ---\n<img src=\"a.png\"> | Logo\n", "| Icon | Name |\n| --- | --- |\n| <img src=\"a.png\"> | Logo |\n")
check("表格行以公式开头", "F | M\n--- | ---\n$$E=mc^2$$ | Energy\n", "| F | M |\n| --- | --- |\n| $$E=mc^2$$ | Energy |\n")
check("表格行以数字加点开头", "Step | Action\n--- | ---\n2. Beta | Do B\n", "| Step | Action |\n| --- | --- |\n| 2. Beta | Do B |\n")
// 列表后面的多段脚注
check("列表后的多段脚注", "- 项\n\n[^1]: 第一段\n\n    第二段\n")
// 链接文字里的行内代码带 ]
check("链接文字里代码带方括号", "[用 `]` 这里](https://example.com)\n")
// 表格格子里像编号的文字不转义（格子里不会变成列表）
check("表格格子里的版本号", "| 名称 | 版本 |\n| --- | --- |\n| a | 0.1.8 |\n| b | 1. 第一 |\n")
// 反斜杠后面跟 Tab、全角空格：不是强制换行，反斜杠不丢
check("反斜杠后跟 Tab", "C:\\\t\n下一行\n", "C:\\\\\n下一行\n")
check("反斜杠后跟全角空格", "C:\\\u{3000}\n下一行\n", "C:\\\\\n下一行\n")
// 只有转义的竖线：--- 是二级标题，不是一列的表格
check("只有转义竖线的二级标题", "甲 \\| 乙\n---\n", "## 甲 | 乙\n")
// 链接文字解析后是空的：原样保留，网址不丢
check("空粗体做链接文字", "看 [<b></b>](https://example.com) 这里\n")
// 列表后的多段脚注，脚注前缩进 1 格
check("列表后缩进一格的多段脚注", "- 项\n\n [^1]: 第一段\n\n    第二段\n")
// 改表格格子里的字：分隔行照原文写法，对齐改了才按标准写
checkKeep("改表格的字保留分隔行写法", "|a|b|\n|---|:-:|\n|1|2|\n", "| a | b |\n|---|:-:|\n| 9 | 2 |\n") {
    if case .table(var grid, let align) = $0[0] { grid[1][0] = [MDRun(text: "9")]; $0[0] = .table(grid, align: align) }
}
checkKeep("改表格对齐时分隔行按标准写", "|a|b|\n|---|---|\n|1|2|\n", "| a | b |\n| --- | --: |\n| 1 | 2 |\n") {
    if case .table(let grid, _) = $0[0] { $0[0] = .table(grid, align: ["---", "--:"]) }
}
// 段首的行内公式、\[…\] 后面还有字：是普通段落，不当公式块往下吞
func firstIsBody(_ name: String, _ input: String) {
    let blocks = MarkdownCodec.parse(input)
    if case .line(let l)? = blocks.first, l.kind == .body { print("ok   \(name)") }
    else { failures += 1; print("FAIL \(name)\n\(blocks)") }
}
firstIsBody("段首 $$a$$ 后面有字是段落", "$$a + b$$ 是和。\n\n第二段。\n\n$$\nc = d\n$$\n")
firstIsBody("一行两个 $$ 公式是段落", "$$a$$ 和 $$b$$\n")
firstIsBody("段首 \\[a\\] 后面有字是段落", "\\[a\\] 之后的字。\n")
check("段首 $$a$$ 后面有字往返不变", "$$a + b$$ 是和。\n\n第二段。\n\n$$\nc = d\n$$\n")
check("单行公式块仍是公式块", "$$x^2$$\n")
check("引用中间的 [!NOTE] 不拆开引用", "> 开头\n> [!NOTE]\n> 细节\n")
// 改过的一块照原文写法：硬换行（\、两个空格、<br>）、~~~ 围栏、缩进代码块、1) 编号
func appendX(_ b: inout [MDBlock], _ i: Int) {
    if case .line(var l) = b[i] { l.runs.append(MDRun(text: "X")); b[i] = .line(l) }
}
func editCode(_ b: inout [MDBlock], _ i: Int) {
    if case .code(let lang, var lines, let gap) = b[i] { lines[0] += "X"; b[i] = .code(lang: lang, lines: lines, listGap: gap) }
}
checkKeep("硬换行：照原文的反斜杠", "甲\\\n乙\n", "甲\\\n乙X\n") { appendX(&$0, 0) }
checkKeep("硬换行：照原文的两个空格", "甲  \n乙\n", "甲  \n乙X\n") { appendX(&$0, 0) }
checkKeep("硬换行：照原文的 <br>", "甲<br>乙\n", "甲<br>乙X\n") { appendX(&$0, 0) }
checkKeep("硬换行：列表项里的反斜杠", "- 甲\\\n  乙\n", "- 甲\\\n  乙X\n") { appendX(&$0, 0) }
checkKeep("硬换行：编号列表里的两个空格", "1. 甲  \n   乙\n", "1. 甲  \n   乙X\n") { appendX(&$0, 0) }
checkKeep("硬换行：下一行像列表时写 <br>", "甲\\\n乙\n", "甲<br>- 乙\n") {
    if case .line(var l) = $0[0] { l.runs = [MDRun(text: "甲\u{2028}- 乙")]; $0[0] = .line(l) }
}
checkKeep("硬换行：段末写 <br>，段首的去掉", "甲\\\n乙\n\n丙\n", "甲<br>\n\n丙\n") {
    if case .line(var l) = $0[0] { l.runs = [MDRun(text: "\u{2028}甲\u{2028}")]; $0[0] = .line(l) }
}
checkKeep("~~~ 围栏改字后还是 ~~~", "~~~python\nprint(1)\n~~~\n", "~~~python\nprint(1)X\n~~~\n") { editCode(&$0, 0) }
checkKeep("缩进代码块改字后还是缩进", "正文\n\n    a = 1\n    b = 2\n\n后文\n", "正文\n\n    a = 1X\n    b = 2\n\n后文\n") { editCode(&$0, 1) }
checkKeep("1) 编号改字后还是 )", "1) 第一\n2) 第二\n", "1) 第一X\n2) 第二\n") { appendX(&$0, 0) }
checkKeep("1) 编号中间加一项也用 )", "1) 第一\n2) 第二\n", "1) 第一\n2) 新\n3) 第二\n") {
    $0.insert(.line(MDLine(kind: .ordered(0), runs: [MDRun(text: "新")])), at: 1)
}
checkKeep("1) 编号的待办改字后还是 )", "1) [ ] 第一\n2) [ ] 第二\n", "1) [ ] 第一X\n2) [ ] 第二\n") { appendX(&$0, 0) }
checkKeep("1) 编号：多行的项后面加一项也用 )", "1) 第一\n2) 第二\\\n   续行\n", "1) 第一\n2) 第二\\\n   续行\n3) 新\n") {
    $0.append(.line(MDLine(kind: .ordered(0), runs: [MDRun(text: "新")])))
}
checkKeep("1) 编号：带子项的项后面加一项也用 )", "1) 第一\n   - 子项\n", "1) 第一\n   - 子项\n2) 第二\n") {
    $0.append(.line(MDLine(kind: .ordered(0), runs: [MDRun(text: "第二")])))
}
for (name, indent) in [("4 格", "    "), ("Tab", "\t")] {
    checkKeep("1) 编号：\(name)缩进的子列表改字后还是 )、缩进不变", "- 父\n\(indent)1) 子\n\(indent)2) 子二\n", "- 父\n\(indent)1) 子X\n\(indent)2) 子二\n") { appendX(&$0, 1) }
}
// 硬换行：段首的 <br> 在标题、列表、表格里留着；下一行是表格分隔行时写 <br>
for doc in ["| a | <br>b |\n| --- | --- |\n| 1 | 2 |\n", "## <br>标题\n", "- <br>项目\n"] {
    check("段首 <br> 读写不变 \(doc.debugDescription)", doc)
}
checkKeep("硬换行：改了标题，段首 <br> 留着", "## <br>标题\n", "## <br>标题X\n") { appendX(&$0, 0) }
checkKeep("硬换行：改了列表项，段首 <br> 留着", "- <br>项目\n", "- <br>项目X\n") { appendX(&$0, 0) }
checkKeep("硬换行：下一行是表格分隔行时写 <br>", "甲  \n乙\n\n丙\n", "甲  \n乙\n\n丙  \n| a | b |<br>| --- | --- |\n") {
    if case .line(var l) = $0[1] { l.runs = [MDRun(text: "丙\u{2028}| a | b |\u{2028}| --- | --- |")]; $0[1] = .line(l) }
}
// 原文硬换行的写法：代码里的行尾 \、<branch> 这种标签、四个反引号围栏里的 ``` 都不算
checkKeep("硬换行写法：缩进代码里的 \\ 不算", "Run:\n\n    cmd \\\n      --a \\\n      --b\n\n甲<br>乙\n", "Run:\n\n    cmd \\\n      --a \\\n      --b\n\n甲<br>乙X\n") { appendX(&$0, 2) }
checkKeep("硬换行写法：<branch> 不算 <br>", "Use <branch> here\n\n甲\\\n乙\n", "Use <branch> here\n\n甲\\\n乙X\n") { appendX(&$0, 1) }
do {
    let style = MarkdownCodec.hardBreakStyle("````md\n```\na \\\nb \\\n```\n````\n\n甲<br>乙\n")
    if style == "<br>" { print("ok   硬换行写法：四个反引号围栏里的 ``` 不算结束") } else { failures += 1; print("FAIL 硬换行写法：四个反引号围栏 \(style.debugDescription)") }
    let parsed = MarkdownCodec.parse(MarkdownCodec.serialize([body("甲"), .line(MDLine(kind: .body, runs: [MDRun(text: "丙\u{2028}| a | b |\u{2028}| --- | --- |")]))], breaks: "  "))
    if parsed.count == 2 { print("ok   硬换行：表格分隔行不会读成表格") } else { failures += 1; print("FAIL 硬换行：表格分隔行读成了 \(parsed)") }
}
// 原文硬换行的写法：```foo``` 开头的行内代码、缩进 4 格的 ```、空格组成的空行后的缩进代码、行内代码里的 <br> 都看对
for (name, doc, want) in [("```foo``` 开头的行内代码不是围栏", "```foo``` is code\n\n甲\\\n乙\n", "\\"),
                          ("缩进 4 格的 ``` 是代码不是围栏", "Example:\n\n    ```\n    code\n\n甲\\\n乙\n", "\\"),
                          ("围栏里缩进 4 格的 ``` 不算结束", "```md\n    ```\na \\\nb \\\n```\n\n甲<br>乙\n", "<br>"),
                          ("只有空格的空行后是缩进代码", "Run:\n  \n    cmd \\\n      --a \\\n      --b\n\n甲<br>乙\n", "<br>"),
                          ("行内代码里的 <br> 不算", "Use `<br>` for breaks.\n\n甲\\\n乙\n", "\\")] {
    let got = MarkdownCodec.hardBreakStyle(doc)
    if got == want { print("ok   硬换行写法：\(name)") } else { failures += 1; print("FAIL 硬换行写法：\(name) \(got.debugDescription)") }
}
if MarkdownCodec.usesParenOrdered("```foo``` is code\n\n1) First\n2) Second\n") { print("ok   1) 编号：```foo``` 开头的行内代码不挡住") } else { failures += 1; print("FAIL 1) 编号：```foo``` 开头的行内代码挡住了") }
checkKeep("缩进代码块第一行是 ~~~：改字后还是缩进写法", "Example:\n\n    ~~~hello\n    world\n", "Example:\n\n    ~~~helloX\n    world\n") { editCode(&$0, 1) }
// 列表项下面缩进 4 格的围栏代码、两个反引号的行内代码也看对
for (name, doc, want) in [("列表里缩进的围栏代码", "- outer\n  - inner\n    ```sh\n    cmd \\\n      --a \\\n      --b\n    ```\n\n甲<br>乙\n", "<br>"),
                          ("编号列表里缩进的围栏代码", "10. item\n    ```sh\n    cmd \\\n      --a \\\n      --b\n    ```\n\n甲<br>乙\n", "<br>"),
                          ("两个反引号的行内代码里的 <br>", "Use `` `<br>` `` for breaks.\n\n甲\\\n乙\n", "\\"),
                          ("两个反引号的行内代码里有 ```", "Use `` ```a` <br> `` for breaks.\n\n甲\\\n乙\n", "\\"),
                          ("没有结尾的 `` 不吃后面的 <br>", "a `` <br> `code`\n\n甲\\\n乙\n", "<br>"),
                          ("段落续行缩进 4 格的 ``` 不是围栏", "甲\\\n乙\n\nNote:\n    ```\n丙<br>丁\n\n戊<br>己\n", "<br>"),
                          ("缩进 2 格的围栏不被缩进 4 格的 ``` 结束", "  ```md\n    ```\na \\\nb \\\n  ```\n\n甲<br>乙\n", "<br>")] {
    let got = MarkdownCodec.hardBreakStyle(doc)
    if got == want { print("ok   硬换行写法：\(name)") } else { failures += 1; print("FAIL 硬换行写法：\(name) \(got.debugDescription)") }
}
if MarkdownCodec.usesParenOrdered("10) item\n    ```text\n    1. example\n    ```\n") { print("ok   1) 编号：列表里围栏代码中的 1. 不算") } else { failures += 1; print("FAIL 1) 编号：列表里围栏代码中的 1. 算进去了") }
for text in ["a\n \u{2028}b", "a\n\n\u{2028}b"] {
    let got = MarkdownCodec.serialize([body(text)], breaks: "<br>")
    if got == "a<br>b\n" { print("ok   软换行、空格后的段内换行 \(text.debugDescription)") } else { failures += 1; print("FAIL 软换行、空格后的段内换行 \(text.debugDescription): \(got.debugDescription)") }
}
// 软换行后紧跟段内换行：不在行首写 <br>（读回来是原样显示的 HTML）
for (br, want) in [("<br>", "a<br>b\n"), ("\\", "a\\\nb\n"), ("  ", "a  \nb\n")] {
    let got = MarkdownCodec.serialize([body("a\n\u{2028}b")], breaks: br)
    if got == want { print("ok   软换行后的段内换行 \(br.debugDescription)") } else { failures += 1; print("FAIL 软换行后的段内换行 \(br.debugDescription): \(got.debugDescription)") }
}
// 提取待办插在选区所在整块之后：表格、段落、代码块里的空行不算结束
func checkBlockEnd(_ name: String, _ text: String, after needle: String, _ expected: Int) {
    let at = (text as NSString).range(of: needle)
    let got = MarkdownCodec.blockEnd(in: text, at: NSMaxRange(at))
    if got == expected { print("ok   \(name)") } else { failures += 1; print("FAIL \(name): \(got) != \(expected)") }
}
let tbl = "| 审 PR | 待办 |\n|---|---|\n| 发版 | 已完成 |\n\n后文\n"
checkBlockEnd("表格格子里选字：插到整个表格之后", tbl, after: "审 PR", (tbl as NSString).range(of: "\n\n后文").location + 1)
let para = "请周五前更新文档。\r\n第二行\r\n\r\n下一段"
checkBlockEnd("句中选字：插到整段之后（CRLF）", para, after: "更新", (para as NSString).range(of: "\r\n\r\n下").location + 2)
let code = "```\na\n\nb\n```\n\n后文"
checkBlockEnd("代码块里的空行不算结束", code, after: "a", (code as NSString).range(of: "```\n\n").location + 4)
checkBlockEnd("没有空行就到文末", "只有一段", after: "只", 4)
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
