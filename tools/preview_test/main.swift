// 预览页面测试：像 App 一样加载 preview.html，调用 App 用到的每个预览函数，任何一个抛出异常就失败。
import AppKit
import WebKit

let page = URL(fileURLWithPath: CommandLine.arguments[1])
let calls = [
    // 导出 HTML 不先排版预览：提示框标题直接用 App 传入的文字（放在最前面，之前没调用过 render）
    """
    if (!DropMD.exportBody('> [!TIP]\\n> x', {TIP: 'Hint'}).includes('>Hint<')) throw new Error('导出时提示框标题没用传入的文字');
    return true
    """,
    "return DropMD.render('# 日本語\\n\\n今日は **晴れ** $x^2$', '', 'ja')",
    // 公式块后面同一行还有文字时，文字不能丢
    """
    DropMD.render('$$a$$ 后面的字\\n\\n$$\\nb\\n$$ 也在', '', 'zh-Hans');
    const t = document.getElementById('content').textContent;
    if (!t.includes('后面的字') || !t.includes('也在')) throw new Error('公式后的文字丢了：' + t);
    return true
    """,
    // 文档目录用作相对图片的 base 时，脚注和回跳仍锚定在 Quick Look 预览页。
    """
    DropMD.render('正文[^1]\\n\\n[^1]: 脚注', 'file:///tmp/dropmd-preview-assets/', 'zh-Hans');
    const ref = document.querySelector('.footnote-ref a');
    const back = document.querySelector('.footnote-backref');
    const page = location.href.split('#')[0];
    if (ref?.href !== page + '#fn1' || back?.href !== page + '#fnref1') throw new Error('脚注目标不在预览页');
    return true
    """,
    // 导出的 HTML 不带只给预览用的行号
    """
    const h = DropMD.exportBody('# a\\n\\n$$\\nx\\n$$');
    if (h.includes('data-line')) throw new Error('导出带了 data-line：' + h);
    return DropMD.exportBody('> [!TIP]\\n> 提示')
    """,
    // 英文界面：提示框标题和在线图片说明用 App 传入的文字
    """
    DropMD.render('> [!TIP]\\n> x\\n\\n![a](https://example.com/a.png)', '', 'en', {TIP: 'Tip', blockedImage: 'Web image', colon: ': '});
    const h = document.getElementById('content').innerHTML;
    if (!h.includes('>Tip<') || !h.includes('Web image: a')) throw new Error('界面文字没有生效');
    return true
    """,
    // 文件开头的 YAML 信息显示为代码块，不变成分隔线和标题
    """
    DropMD.render('---\\ntitle: 测试\\n---\\n\\n正文', '', 'zh-Hans');
    const h = document.getElementById('content').innerHTML;
    if (h.includes('<hr') || h.includes('<h2') || !h.includes('title: 测试')) throw new Error('YAML 信息显示错了：' + h);
    return true
    """,
    // AI 常写的中文粗体（结尾贴着标点、后面紧跟中文）、\\( \\) 公式、1. 下嵌套 3 格的列表
    """
    DropMD.render('这是**“重点”**内容，参见**结论（重要）**以及 \\\\(x^2\\\\)\\n\\n1. 一\\n   - 子项\\n2. 二', '', 'zh-Hans');
    const h = document.getElementById('content').innerHTML;
    if (h.includes('**')) throw new Error('中文粗体没有生效：' + h);
    if (!h.includes('katex')) throw new Error('\\\\( \\\\) 公式没有显示：' + h);
    if ((h.match(/<ol/g) || []).length !== 1) throw new Error('嵌套列表被拆开了：' + h);
    return true
    """,
    // 导出的 HTML 保留在线图片（预览里为保护隐私不加载），预览同时拦截原始 HTML <img> 且转义提示框标题
    """
    if (!DropMD.exportBody('![a](https://example.com/a.png)').includes('<img src="https://example.com/a.png"')) throw new Error('导出时在线图片丢了');
    DropMD.render('<img src="https://example.com/a.svg" alt="徽章">\\n\\n> [!NOTE]\\n> 正文', '', '', { NOTE: '<b>笔记</b>' });
    const c = document.getElementById('content').innerHTML;
    if (c.includes('<img') || !c.includes('blocked-image') || !c.includes('徽章')) throw new Error('原始 HTML 远程图片没有在预览里拦截：' + c);
    if (c.includes('<b>笔记</b>') || !c.includes('&lt;b&gt;笔记&lt;/b&gt;')) throw new Error('提示框标题未按纯文本转义：' + c);
    if (!DropMD.exportBody('<img src="https://example.com/a.svg" alt="徽章">').includes('<img src="https://example.com/a.svg"')) throw new Error('导出时原始 HTML 在线图片丢了');
    DropMD.render('<img srcset="https://example.com/a.png 1x" alt="高清图">\\n\\n<picture><source srcset="https://example.com/a.webp"><img src="local.png"></picture>', '', '', {});
    const c2 = document.getElementById('content').innerHTML;
    if (c2.includes('<source') || c2.includes('srcset') || !c2.includes('blocked-image') || !c2.includes('高清图') || !c2.includes('<img src="local.png">')) throw new Error('原始 HTML 远程 srcset 没有在预览里拦截：' + c2);
    if (!DropMD.exportBody('<img srcset="https://example.com/a.png 1x" alt="高清图">').includes('https://example.com/a.png')) throw new Error('导出时远程 srcset 丢了');
    return true
    """,
    // B1：DropMD.exportBody 保留原始 HTML（由导出外壳的 CSP 拦截脚本执行）
    """
    const h = DropMD.exportBody('<img src=x onerror="document.body.dataset.xss=\\'1\\'"><script>document.body.dataset.xss=\\'2\\'</script><b>keep</b>');
    if (!h.includes('<b>keep</b>') || !h.includes('<script>') || !h.includes('onerror=')) throw new Error('exportBody 意外删掉了 HTML：' + h);
    return true
    """,
    // B2：frontMatter 支持 CRLF、可选 U+FEFF 和内部反引号围栏
    """
    for (const sample of [
        '---\\r\\ntitle: Hi\\r\\n---\\r\\n\\r\\nBody',
        '\\uFEFF---\\ntitle: Hi\\n---\\n\\nBody',
        '\\uFEFF---\\r\\ntitle: Hi\\r\\n---\\r\\n\\r\\nBody'
    ]) {
        DropMD.render(sample, '', 'en');
        const c = document.getElementById('content');
        const h = c.innerHTML;
        if (h.includes('<hr') || h.includes('<h2')) throw new Error('YAML 被误判为分隔线或标题：' + h);
        if (!c.querySelector('pre code.language-yaml')?.textContent.includes('title: Hi')) throw new Error('YAML 未渲染为 yaml 代码块：' + h);
        if (c.querySelector('p')?.textContent !== 'Body') throw new Error('YAML 后的正文丢失：' + h);
    }
    for (const backtickSample of [
        '---\\nnote: |\\n  ```\\n---\\n\\nBody\\n\\n```py\\nx = 1\\n```',
        '---\\nnote: |\\n  ````\\n---\\n\\nBody\\n\\n```py\\nx = 1\\n```'
    ]) {
        DropMD.render(backtickSample, '', 'en');
        const c = document.getElementById('content');
        const yamlCode = c.querySelector('pre code.language-yaml')?.textContent || '';
        const pyCode = c.querySelector('pre code.language-py')?.textContent || '';
        const p = Array.from(c.querySelectorAll('p')).map(el => el.textContent);
        if (!yamlCode.includes('```') || !p.includes('Body') || !pyCode.includes('x = 1')) {
            throw new Error('YAML 内反引号破坏了后续正文：' + c.innerHTML);
        }
        const eh = DropMD.exportBody(backtickSample);
        if (!eh.includes('language-yaml') || !eh.includes('<p>Body</p>') || !eh.includes('language-py')) {
            throw new Error('exportBody 下 YAML 反引号处理失败：' + eh);
        }
    }
    DropMD.render('---\\r\\na: 1\\r\\n...\\r\\n\\r\\nTail', '', 'en');
    if (!document.querySelector('#content pre code.language-yaml')?.textContent.includes('a: 1') ||
        document.querySelector('#content p')?.textContent !== 'Tail') {
        throw new Error('... 结尾的 CRLF YAML 失败：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('---\\r\\n---\\r\\nBody', '', 'en');
    if (!document.querySelector('#content pre code.language-yaml') ||
        document.querySelector('#content p')?.textContent !== 'Body') {
        throw new Error('空 CRLF YAML 失败：' + document.getElementById('content').innerHTML);
    }
    return true
    """,
    // B3：math_inline 不越过 posMax、偶数反斜杠不转义、不跨越行内代码
    """
    // 1. 偶数反斜杠不转义，奇数反斜杠才转义
    DropMD.render('$a\\\\\\\\$', '', 'en');
    if (!document.getElementById('content').innerHTML.includes('katex')) {
        throw new Error('偶数反斜杠未能闭合公式：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('$a\\\\$b$', '', 'en');
    if (!document.getElementById('content').innerHTML.includes('katex') || !document.getElementById('content').textContent.includes('b')) {
        throw new Error('奇数反斜杠被错误闭合：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('$a\\\\\\\\\\\\$b$', '', 'en');
    if (!document.getElementById('content').innerHTML.includes('katex') || !document.getElementById('content').textContent.includes('b')) {
        throw new Error('3 个反斜杠被错误闭合：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('$a\\\\\\\\\\\\\\\\$', '', 'en');
    if (!document.getElementById('content').innerHTML.includes('katex')) {
        throw new Error('4 个反斜杠未能闭合公式：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('\\\\(a\\\\\\\\\\\\)', '', 'en');
    if (!document.getElementById('content').innerHTML.includes('katex')) {
        throw new Error('\\\\(a\\\\\\\\\\\\) 未能闭合公式：' + document.getElementById('content').innerHTML);
    }

    // 2. 不跨越行内代码
    DropMD.render('Costs $5, run `x=$HOME`', '', 'en');
    if (document.getElementById('content').innerHTML.includes('katex') ||
        document.querySelector('#content code')?.textContent !== 'x=$HOME') {
        throw new Error('math_inline 吞掉了行内代码：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('Costs $5, run ``x=`$HOME` ``', '', 'en');
    if (document.getElementById('content').innerHTML.includes('katex') ||
        !(document.querySelector('#content code')?.textContent || '').includes('x=`$HOME`')) {
        throw new Error('math_inline 吞掉了双反引号行内代码：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('Costs $5, run `foo`, and $x^2$', '', 'en');
    if (document.querySelector('#content code')?.textContent !== 'foo' ||
        !document.getElementById('content').innerHTML.includes('katex') ||
        !document.getElementById('content').textContent.includes('$5')) {
        throw new Error('行内代码后的有效公式失败：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('\\\\(a, `x=\\\\)`', '', 'en');
    if (document.getElementById('content').innerHTML.includes('katex') ||
        document.querySelector('#content code')?.textContent !== 'x=\\\\)') {
        throw new Error('\\\\( 吞掉了行内代码：' + document.getElementById('content').innerHTML);
    }

    // 3. 不越过 state.posMax（不破坏链接）
    DropMD.render('[see $a](https://example.com/x$b)', '', 'en');
    if (document.getElementById('content').innerHTML.includes('katex') ||
        document.querySelector('#content a')?.getAttribute('href') !== 'https://example.com/x$b') {
        throw new Error('$ 跨越了链接边界：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('[see \\\\(a](https://example.com/x\\\\))', '', 'en');
    if (document.getElementById('content').innerHTML.includes('katex') ||
        document.querySelector('#content a')?.getAttribute('href') !== 'https://example.com/x)') {
        throw new Error('\\\\( 跨越了链接边界：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('[see $x^2$](https://example.com)', '', 'en');
    if (!document.querySelector('#content a .katex')) {
        throw new Error('链接内有效 $...$ 公式失败：' + document.getElementById('content').innerHTML);
    }
    DropMD.render('[see \\\\(x^2\\\\)](https://example.com)', '', 'en');
    if (!document.querySelector('#content a .katex')) {
        throw new Error('链接内有效 \\\\(...\\\\) 公式失败：' + document.getElementById('content').innerHTML);
    }
    return true
    """,]

final class Runner: NSObject, WKNavigationDelegate {
    private var exportWebView: WKWebView?
    private var exportContinuation: CheckedContinuation<Void, Never>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === exportWebView {
            exportContinuation?.resume()
            exportContinuation = nil
            return
        }
        Task { @MainActor in
            var failures = 0
            for js in calls {
                do {
                    _ = try await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
                    print("ok  ", js)
                } catch {
                    failures += 1
                    print("FAIL", js, (error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)
                }
            }
            failures += await verifyExportHTMLCSP(previewWebView: webView)
            print(failures == 0 ? "全部通过" : "失败 \(failures) 项")
            exit(failures == 0 ? 0 : 1)
        }
    }

    @MainActor
    private func verifyExportHTMLCSP(previewWebView: WKWebView) async -> Int {
        let exportFile = page
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/DropMD/EditorController+Export.swift")
        guard let source = try? String(contentsOf: exportFile, encoding: .utf8) else {
            print("FAIL B1 找不到 EditorController+Export.swift：\(exportFile.path)")
            return 1
        }
        guard source.contains("wrapExportHTML(") else {
            print("FAIL B1 EditorController+Export.swift 缺少 wrapExportHTML 静态方法")
            return 1
        }
        let pattern = #"<meta\s+http-equiv="Content-Security-Policy"\s+content="([^"]+)">"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(match.range(at: 1), in: source) else {
            print("FAIL B1 EditorController+Export.swift 缺少 Content-Security-Policy meta 标签")
            return 1
        }
        let csp = String(source[range])
        let required = ["default-src 'none'", "script-src 'none'", "object-src 'none'", "base-uri 'none'", "style-src 'unsafe-inline'", "font-src data:"]
        for req in required where !csp.contains(req) {
            print("FAIL B1 CSP 缺少指令 \(req)：\(csp)")
            return 1
        }
        guard let imgDirective = csp.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { $0.hasPrefix("img-src ") }),
              imgDirective.contains("data:"), imgDirective.contains("https:"), imgDirective.contains("http:") else {
            print("FAIL B1 CSP img-src 缺少 data:/https:/http:：\(csp)")
            return 1
        }

        do {
            let payload = #"<img src=x onerror="document.body.dataset.xss='1'"><script>document.body.dataset.xss='2'</script><b>keep</b>"#
            let rendered = try await previewWebView.callAsyncJavaScript(
                "return DropMD.exportBody(t)", arguments: ["t": payload], in: nil, contentWorld: .page
            ) as? String ?? ""
            let html = """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(csp)">
            <style>body { color: rgb(1, 2, 3); }</style>
            </head>
            <body>
            \(rendered)
            <img id="data-img" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=">
            </body>
            </html>
            """
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = .nonPersistent()
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), configuration: cfg)
            wv.navigationDelegate = self
            exportWebView = wv
            await withCheckedContinuation { cont in
                exportContinuation = cont
                wv.loadHTMLString(html, baseURL: nil)
            }
            let verifyJS = """
            if (document.body.dataset.xss !== undefined) throw new Error('CSP 未阻止脚本执行：' + document.body.dataset.xss);
            if (getComputedStyle(document.body).color !== 'rgb(1, 2, 3)') throw new Error('内联样式被拦截');
            if (document.querySelector('b')?.textContent !== 'keep') throw new Error('HTML 内容丢失');
            const img = document.getElementById('data-img');
            const w = img.complete ? img.naturalWidth : await new Promise((resolve) => {
                img.addEventListener('load', () => resolve(img.naturalWidth), { once: true });
                img.addEventListener('error', () => resolve(-1), { once: true });
            });
            if (w !== 1) throw new Error('data: 图片加载失败：' + w);
            return true
            """
            _ = try await wv.callAsyncJavaScript(verifyJS, arguments: [:], in: nil, contentWorld: .defaultClient)
            print("ok   B1 导出 HTML CSP 校验通过")
            return 0
        } catch {
            print("FAIL B1 导出 HTML CSP 运行校验失败：", (error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error)
            return 1
        }
    }
}

let app = NSApplication.shared
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
let runner = Runner()
webView.navigationDelegate = runner
webView.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("FAIL 预览页面 30 秒内没有加载完"); exit(1) }
app.run()
