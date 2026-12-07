// DropMD 预览：Markdown（markdown-it）+ 数学公式（KaTeX）。
// 由 Swift 通过 evaluateJavaScript 调用 window.DropMD 的方法；本页面不进行任何网络访问。
(function () {
  "use strict";

  // ---------------------------------------------------------------- 数学公式
  // 行内：$...$、\(...\)；块级：$$...$$、\[...\]
  function mathPlugin(md, output) {
    function renderMath(src, display) {
      try {
        return katex.renderToString(src, { displayMode: display, throwOnError: false, output: output, strict: "ignore" });
      } catch (e) {
        return '<span class="math-error">' + md.utils.escapeHtml(src) + "</span>";
      }
    }

    function isWS(c) { return c === 0x20 || c === 0x09 || c === 0x0a; }

    // 统计 idx 之前连续反斜杠数量：奇数个才是转义，偶数个（如 \\$）不转义
    function isEscaped(s, idx, minPos) {
      let bs = 0;
      for (let i = idx - 1; i >= minPos && s.charCodeAt(i) === 0x5c /* \ */; i--) bs++;
      return (bs & 1) === 1;
    }

    // 检查从 from 到 max 之间是否存在同长度的闭合反引号（构成行内代码跨度）
    function hasClosingBackticks(s, from, max, len) {
      let i = from;
      while (i < max) {
        if (s.charCodeAt(i) === 0x60 /* ` */) {
          let j = i + 1;
          while (j < max && s.charCodeAt(j) === 0x60) j++;
          if (j - i === len) return true;
          i = j;
        } else {
          i++;
        }
      }
      return false;
    }

    md.inline.ruler.before("escape", "math_inline", function (state, silent) {   // 要在转义之前，否则 \( 先被当成转义的括号
      if (silent) return false; // 链接标签扫描（parseLinkLabel）时不吞掉 ]，避免跨过链接边界
      const s = state.src, pos = state.pos, max = state.posMax;
      let open, close;
      if (s.charCodeAt(pos) === 0x24 /* $ */) {
        if (pos + 1 >= max || s.charCodeAt(pos + 1) === 0x24) return false; // $$ 交给块级或保持原样
        if (isWS(s.charCodeAt(pos + 1))) return false;
        open = "$"; close = "$";
      } else if (pos + 2 <= max && s.startsWith("\\(", pos)) {
        open = "\\("; close = "\\)";
      } else {
        return false;
      }
      const contentStart = pos + open.length;
      let end = -1;
      for (let i = contentStart; i + close.length <= max; ) {
        if (s.charCodeAt(i) === 0x60 /* ` */ && !isEscaped(s, i, contentStart)) {
          let j = i + 1;
          while (j < max && s.charCodeAt(j) === 0x60) j++;
          if (hasClosingBackticks(s, j, max, j - i)) return false; // 不跨越行内代码
          i = j;
          continue;
        }
        if (s.startsWith(close, i) && !isEscaped(s, i, contentStart)) {
          end = i;
          break;
        }
        i++;
      }
      if (end === -1) return false;
      const content = s.slice(contentStart, end);
      if (!content.trim()) return false;
      if (close === "$") {
        if (isWS(s.charCodeAt(end - 1))) return false;
        const after = end + 1 < max ? s.charCodeAt(end + 1) : 0;
        if (after >= 0x30 && after <= 0x39) return false; // 像 $5 和 $10 这样的金额
      }
      const t = state.push("math_inline", "math", 0);
      t.content = content;
      state.pos = end + close.length;
      return true;
    });

    md.block.ruler.after("blockquote", "math_block", function (state, startLine, endLine, silent) {
      let pos = state.bMarks[startLine] + state.tShift[startLine];
      let max = state.eMarks[startLine];
      const first = state.src.slice(pos, max);
      let open, close;
      if (first.startsWith("$$")) { open = "$$"; close = "$$"; }
      else if (first.startsWith("\\[")) { open = "\\["; close = "\\]"; }
      else return false;
      if (silent) return true;

      let content = "", line = startLine, found = false;
      let rest = first.slice(open.length);
      // 单行：$$ x $$
      const oneLine = rest.indexOf(close);
      if (oneLine !== -1 && rest.trim().length > 0) {
        if (rest.slice(oneLine + close.length).trim()) return false;   // 后面还有文字：不是公式块，否则这些字会丢
        content = rest.slice(0, oneLine);
        found = true;
      } else {
        content = rest ? rest + "\n" : "";
        for (line = startLine + 1; line < endLine; line++) {
          pos = state.bMarks[line] + state.tShift[line];
          max = state.eMarks[line];
          const text = state.src.slice(pos, max);
          const idx = text.indexOf(close);
          if (idx !== -1) {
            if (text.slice(idx + close.length).trim()) return false;
            content += text.slice(0, idx); found = true; break;
          }
          content += text + "\n";
        }
      }
      if (!found) return false;
      const t = state.push("math_block", "math", 0);
      t.block = true;
      t.content = content;
      t.map = [startLine, line + 1];
      state.line = line + 1;
      return true;
    });

    md.renderer.rules.math_inline = function (tokens, idx) { return renderMath(tokens[idx].content, false); };
    md.renderer.rules.math_block = function (tokens, idx) {
      return '<div class="math-block">' + renderMath(tokens[idx].content, true) + "</div>\n";
    };
  }

  // ---------------------------------------------------------------- 任务列表 - [ ] / - [x]
  function taskListPlugin(md) {
    md.core.ruler.after("inline", "task_list", function (state) {
      const tokens = state.tokens;
      for (let i = 2; i < tokens.length; i++) {
        const t = tokens[i];
        if (t.type !== "inline" || tokens[i - 1].type !== "paragraph_open" || tokens[i - 2].type !== "list_item_open") continue;
        const m = /^\[([ xX])\]\s+/.exec(t.content);
        if (!m || !t.children.length || t.children[0].type !== "text") continue;
        t.children[0].content = t.children[0].content.replace(/^\[([ xX])\]\s+/, "");
        const box = new state.Token("html_inline", "", 0);
        box.content = '<input type="checkbox" disabled' + (m[1] !== " " ? " checked" : "") + "> ";
        t.children.unshift(box);
        tokens[i - 2].attrJoin("class", "task-list-item");
        for (let j = i - 3; j >= 0; j--) {
          if (tokens[j].type === "bullet_list_open" || tokens[j].type === "ordered_list_open") {
            if (tokens[j].level === tokens[i - 2].level - 1) { tokens[j].attrJoin("class", "contains-task-list"); break; }
          }
        }
      }
    });
  }

  // ---------------------------------------------------------------- 提示框 > [!NOTE]（GitHub 写法）
  // 界面文字：默认中文，App 每次渲染时传入界面语言的文字（render 的 ui 参数）
  const ui = { NOTE: "注意", TIP: "提示", IMPORTANT: "重要", WARNING: "警告", CAUTION: "小心",
               blockedImage: "在线图片未加载", colon: "：" };
  function calloutPlugin(md) {
    md.core.ruler.after("inline", "callout", function (state) {
      const tokens = state.tokens;
      for (let i = 0; i + 2 < tokens.length; i++) {
        if (tokens[i].type !== "blockquote_open" || tokens[i + 1].type !== "paragraph_open") continue;
        const t = tokens[i + 2];
        const m = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*(\n|$)/i.exec(t.content);
        if (!m) continue;
        const type = m[1].toUpperCase();
        // 去掉开头的 [!NOTE]（可能被拆成几个文字片段）和其后的换行
        let rest = m[1].length + 3;
        while (rest > 0 && t.children.length) {
          const c = t.children[0];
          if (c.type !== "text") break;
          if (c.content.length <= rest) { rest -= c.content.length; t.children.shift(); }
          else { c.content = c.content.slice(rest); rest = 0; }
        }
        while (t.children.length && /^(softbreak|hardbreak)$/.test(t.children[0].type)) t.children.shift();
        const title = new state.Token("html_inline", "", 0);
        const label = ui[type] || type;
        title.content = '<span class="callout-title">' + md.utils.escapeHtml(String(label)) + "</span>";
        t.children.unshift(title);
        tokens[i].attrJoin("class", "callout callout-" + type.toLowerCase());
      }
    });
  }

  // ---------------------------------------------------------------- 在线图片：为保护隐私不加载
  function blockRemoteImages(md) {
    const image = md.renderer.rules.image;
    md.renderer.rules.image = function (tokens, idx, options, env, self) {
      const src = tokens[idx].attrGet("src") || "";
      if (/^(https?:)?\/\//i.test(src)) {
        const alt = md.utils.escapeHtml(tokens[idx].content || "");
        return '<span class="blocked-image" title="' + md.utils.escapeHtml(src) + '">' + md.utils.escapeHtml(ui.blockedImage) +
          (alt ? md.utils.escapeHtml(ui.colon) + alt : "") + "</span>";
      }
      return image(tokens, idx, options, env, self);
    };
  }

  // ---------------------------------------------------------------- 中文粗体
  // 标准规则按英文“词旁有空格”判断，**“重点”**内容、**结论（重要）**以及 这种 AI 常写的中文粗体会失效。
  // 标记外侧是中日韩文字时当作空格看；其余与 markdown-it 原来的 scanDelims 相同。
  function cjkEmphasisPlugin(md) {
    const u = md.utils;
    function isCJK(c) {
      return (c >= 0x2e80 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7af) || (c >= 0xf900 && c <= 0xfaff) ||
        (c >= 0xff00 && c <= 0xffef) || (c >= 0x20000 && c <= 0x3ffff);
    }
    function isPunct(c) { return u.isMdAsciiPunct(c) || u.isPunctCharCode(c); }
    md.inline.State.prototype.scanDelims = function (start, canSplitWord) {
      const src = this.src, max = this.posMax, marker = src.charCodeAt(start);
      let last = 0x20;
      if (start > 0) {
        last = src.charCodeAt(start - 1);
        if (last >= 0xdc00 && last <= 0xdfff && start > 1) last = src.codePointAt(start - 2);
      }
      let pos = start;
      while (pos < max && src.charCodeAt(pos) === marker) pos++;
      const next = pos < max ? src.codePointAt(pos) : 0x20;
      const lastP = isPunct(last), nextP = isPunct(next);
      const lastWS = u.isWhiteSpace(last), nextWS = u.isWhiteSpace(next);
      const left = !nextWS && (!nextP || lastWS || isCJK(last) || lastP);
      const right = !lastWS && (!lastP || nextWS || isCJK(next) || nextP);
      return {
        can_open: left && (canSplitWord || !right || lastP),
        can_close: right && (canSplitWord || !left || nextP),
        length: pos - start,
      };
    };
  }

  function makeRenderer(mathOutput, blockRemote) {
    const md = window.markdownit({ html: true, linkify: true, typographer: false });
    // 开源插件：==高亮==（markdown-it-mark）、脚注 [^1]（markdown-it-footnote）
    if (window.markdownitMark) md.use(window.markdownitMark);
    if (window.markdownitFootnote) md.use(window.markdownitFootnote);
    md.use(function (m) { mathPlugin(m, mathOutput); });
    md.use(cjkEmphasisPlugin);
    md.use(taskListPlugin);
    md.use(calloutPlugin);
    if (blockRemote) md.use(blockRemoteImages);
    return md;
  }

  const previewMD = makeRenderer("htmlAndMathml", true);
  // 导出 HTML 用 MathML，无需字体文件，浏览器可直接显示；在线图片保留（是否加载由打开它的浏览器决定）
  const exportMD = makeRenderer("mathml", false);

  // 文件开头的 YAML 信息（--- … ---，Obsidian、Hugo 等用）：显示为代码块，不当成分隔线和标题。
  // 支持可选 UTF-8 BOM 与 CRLF，围栏长度大于 YAML 内最长反引号串；只换掉开头、结尾两行，行数不变，同步滚动不受影响
  function frontMatter(text) {
    const m = /^\uFEFF?---[ \t]*(\r?\n)([\s\S]*?\r?\n)?(?:---|\.\.\.)[ \t]*(\r?\n|$)/.exec(text);
    if (!m) return text;
    const body = m[2] || "";
    let maxTicks = 2;
    const runs = body.match(/`+/g);
    if (runs) {
      for (let i = 0; i < runs.length; i++) {
        if (runs[i].length > maxTicks) maxTicks = runs[i].length;
      }
    }
    const fence = "`".repeat(maxTicks + 1);
    return fence + "yaml" + m[1] + body + fence + m[3] + text.slice(m[0].length);
  }

  function setBase(baseHref) {
    let base = document.querySelector("base");
    if (!baseHref) { if (base) base.remove(); return; }
    if (!base) { base = document.createElement("base"); document.head.prepend(base); }
    base.href = baseHref;
  }

  window.DropMD = {
    /** 渲染 Markdown。baseHref 为文档所在文件夹的 file:// 地址（以 / 结尾），用于相对路径图片；lang 为文档语言；
        uiText 为界面语言的文字（键同 ui） */
    render: function (text, baseHref, lang, uiText) {
      setBase(baseHref);
      if (uiText) Object.assign(ui, uiText);
      // 文档语言决定汉字字形，见 preview.css
      if (lang) document.documentElement.lang = lang;
      function isRemoteUrl(u) {
        return /^(https?:)?\/\//i.test((u || "").trim());
      }
      function hasRemoteSrcset(s) {
        return (s || "").split(",").some(function (entry) {
          const url = entry.trim().split(/\s+/)[0] || "";
          return isRemoteUrl(url);
        });
      }
      function replaceBlockedImage(img, labelSrc) {
        const span = doc.createElement("span");
        span.className = "blocked-image";
        span.title = labelSrc;
        const alt = img.getAttribute("alt") || "";
        span.textContent = ui.blockedImage + (alt ? ui.colon + alt : "");
        img.replaceWith(span);
      }
      // 使用独立 DOM 解析后替换原始 HTML <img> / <source> 的远程地址，避免挂载到页面时提前触发网络请求
      const doc = new DOMParser().parseFromString(previewMD.render(frontMatter(text || "")), "text/html");
      // <base> 指向文档目录，脚注等页内锚点仍须指向预览页面本身。
      doc.querySelectorAll('a[href^="#"]').forEach(function (link) {
        link.href = new URL(link.getAttribute("href"), window.location.href).href;
      });
      doc.querySelectorAll("source[srcset]").forEach(function (source) {
        if (hasRemoteSrcset(source.getAttribute("srcset"))) {
          source.remove();
        }
      });
      doc.querySelectorAll("img").forEach(function (img) {
        const src = (img.getAttribute("src") || "").trim();
        const srcset = (img.getAttribute("srcset") || "").trim();
        if (isRemoteUrl(src)) {
          replaceBlockedImage(img, src);
        } else if (hasRemoteSrcset(srcset)) {
          if (!src) {
            replaceBlockedImage(img, srcset);
          } else {
            img.removeAttribute("srcset");
          }
        }
      });
      document.getElementById("content").replaceChildren(...doc.body.childNodes);
      return true;
    },

    /** 导出为独立 HTML 文件的正文；uiText 同 render（提示框标题等） */
    exportBody: function (text, uiText) {
      if (uiText) Object.assign(ui, uiText);
      return exportMD.render(frontMatter(text || ""));
    }
  };
})();
