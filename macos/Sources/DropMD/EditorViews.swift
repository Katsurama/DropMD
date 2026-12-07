import AppKit
import SwiftUI

#if canImport(Translation)
import Translation
#endif

// MARK: - 双页：原文编辑区

/// 基于 NSTextView（TextKit 1）的 Markdown 源码编辑区，带语法高亮。
struct MarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    let controller: EditorController
    var isActive = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        // 不用非连续排版：滚动时补排版改变高度又触发滚动，会转圈卡死
        layout.allowsNonContiguousLayout = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let tv = SourceTextView(frame: .zero, textContainer: container)
        tv.onFocus = { [weak controller] in MainActor.assumeIsolated { controller?.lastFocusedRich = false } }
        tv.wantsLayer = true
        tv.layerContentsRedrawPolicy = .onSetNeedsDisplay
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.usesFindBar = false   // 查找用 DropMD 自己的查找框（FindBar）
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.textContainerInset = NSSize(width: 16, height: 24)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.typingAttributes = MarkdownHighlighter.baseAttributes
        if #available(macOS 15.2, *) {
            tv.writingToolsBehavior = .complete
            tv.allowedWritingToolsResultOptions = [.plainText]
        }
        tv.string = text
        tv.delegate = context.coordinator

        let scroll = SplitScrollView()
        scroll.wantsLayer = true
        scroll.contentView.wantsLayer = true
        scroll.overlayScrollers = true   // 原文只在双页里显示
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none   // 自动换行，不横向滚动
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = tv
        scroll.contentView.postsBoundsChangedNotifications = true
        let ruler = SourceLineNumberRulerView(scrollView: scroll, textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.didScroll(_:)),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        controller.textView = tv
        if let storage = tv.textStorage { MarkdownHighlighter.highlight(storage) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        scroll.isHidden = !isActive
        guard isActive, let tv = scroll.documentView as? NSTextView else {
            context.coordinator.wasActive = false
            return
        }
        controller.textView = tv
        // 仅当外部修改了文本（单页中的编辑、“恢复到上一版本”）时才整体替换
        // 自己刚写回的那份（同一个字符串，比较很快）不再和整篇原文逐字比较
        if !context.coordinator.isEditing, text != context.coordinator.lastPushed, tv.string != text {
            let sel = tv.selectedRange()
            tv.string = text
            context.coordinator.lastPushed = text
            // 整篇换掉后，左边以前的撤销记录按旧位置改字会把文档改乱（单页重排时也是这样清的）
            if let storage = tv.textStorage { tv.undoManager?.removeAllActions(withTarget: storage) }
            tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
            controller.scheduleHighlight()
            controller.sourceTextReplaced()
        }
        if !context.coordinator.wasActive {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        context.coordinator.wasActive = true
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        // 修复：窗口关闭后仍在接收滚动通知
        NotificationCenter.default.removeObserver(coordinator, name: NSView.boundsDidChangeNotification,
                                                  object: scroll.contentView)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextView
        var isEditing = false
        var wasActive = false
        var lastPushed: String?

        init(_ parent: MarkdownTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            isEditing = true
            let text = tv.string
            lastPushed = text
            parent.text = text
            isEditing = false
            MainActor.assumeIsolated { parent.controller.scheduleHighlight() }
        }

        @objc func didScroll(_ note: Notification) {
            MainActor.assumeIsolated { parent.controller.syncScroll() }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            MainActor.assumeIsolated {
                parent.controller.syncCursor()
                parent.controller.selectionChanged()
            }
        }

        @available(macOS 15.0, *)
        func textView(_ textView: NSTextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
            WritingToolsGuard.ignoredRanges(inSource: textView.string, enclosingRange: enclosingRange)
        }
    }
}

// MARK: - 编辑器窗口

enum EditorMode: String {
    case rich, source
}

struct EditorView: View {
    @Binding var document: MarkdownDocument
    let fileURL: URL?

    @StateObject private var editor = EditorController()
    @AppStorage("editorMode") private var storedMode: EditorMode = .rich
    @AppStorage("showInspector") private var storedShowInspector = false
    /// 正在看历史版本：这个窗口临时用单页、收起面板，不改存下的设置（别的窗口不跟着变）
    @State private var inVersionBrowser = false
    private var mode: EditorMode {
        get { inVersionBrowser ? .rich : storedMode }
        nonmutating set { if !inVersionBrowser { storedMode = newValue } }   // 看历史版本时不改存下的设置
    }
    private var showInspector: Bool {
        get { inVersionBrowser ? false : storedShowInspector }
        nonmutating set { if !inVersionBrowser { storedShowInspector = newValue } }
    }
    @AppStorage("inspectorPane") private var inspectorPaneRaw = ""
    @AppStorage("inspectorWidth") private var inspectorWidth: Double = 280
    /// 双页时左边原文占的比例：每次打开都从正中开始，拖动中间的分隔线调整
    @State private var splitFraction = 0.5
    /// 双页在窗口打开后于后台预先加载，第一次切换也不卡
    @State private var sourceLoaded = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var activePane: InspectorPane {
        guard showInspector else { return .none }
        let parsed = InspectorPane(rawValue: inspectorPaneRaw) ?? .format
        if parsed == .none { return .format }
        if parsed == .summary, !SiriAIManager.isLanguageModelAvailable { return .format }
        return parsed
    }

    private func togglePane(_ pane: InspectorPane) {
        if activePane == pane {
            showInspector = false
        } else {
            inspectorPaneRaw = pane.rawValue
            showInspector = true
        }
    }

    var body: some View {
        // “格式”面板不用系统的 .inspector：它会让工具栏中间的按钮只按编辑区居中，打开面板时偏左
        VStack(spacing: 0) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    editorColumn
                    if activePane != .none {
                        Rectangle()
                            .fill(Color(nsColor: RichStyle.lineColor))
                            .frame(width: 1)
                            .ignoresSafeArea(.container, edges: .top)
                            .overlay(SplitHandle(
                                onDrag: { x in
                                    let right = geo.frame(in: .global).maxX
                                    inspectorWidth = clampedInspectorWidth(right - x, totalWidth: geo.size.width)
                                },
                                onDoubleClick: { inspectorWidth = 280 }
                            ).frame(width: 9))
                            .zIndex(1)
                        FormatInspector(pane: activePane, editor: editor, selection: editor.selection)
                            .frame(width: clampedInspectorWidth(inspectorWidth, totalWidth: geo.size.width))
                    }
                }
            }
            statusBar
        }
        // 最小宽度留得小一些：打开“格式”面板时从编辑区分出空间，窗口不变大
        .frame(minWidth: 420, minHeight: 360)
        .onAppear {
            editor.fileURL = fileURL
            editor.isRichMode = mode == .rich
            editor.textChanged(document.text)
        }
        .task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            // 长文档不预先加载双页的原文（排版加高亮会卡一下），切到双页时再加载
            if document.text.utf16.count < 300_000 { sourceLoaded = true }
        }
        .onDisappear {
            editor.cancelDocumentSummary()
            editor.cancelDocumentQA()
            editor.cancelDocumentTranslation()
            editor.cancelMetadataWork()
            editor.closeImagePlayground()
        }
        .onChange(of: document.text) { _, newValue in editor.textChanged(newValue) }
        .onChange(of: fileURL) { _, newValue in
            editor.fileURL = newValue
        }
        .onChange(of: mode) { _, newValue in
            editor.isRichMode = newValue == .rich
            if newValue == .source { editor.textChanged(document.text) }
        }
        .focusedSceneObject(editor)
        .focusedSceneValue(\.editorModeSwitch, { newValue in modeBinding.wrappedValue = newValue })
        .focusedSceneValue(\.inspectorToggle, { pane in togglePane(pane) })
        .toolbar { toolbarContent }
        .hidesToolbarTitle()
        .onReceive(NotificationCenter.default.publisher(for: .showUpdates)) { _ in SettingsPage.open(.updates, openSettings) }
        .background(WindowSizeKeeper { entering in
            if entering, mode != .rich { editor.flushPendingEdits() }
            inVersionBrowser = entering
        })
        .modifier(EditorAIFeaturesModifier(editor: editor))
    }

    private var editorColumn: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                // 双页：左边原文，右边就是单页编辑区（同一个，两边都能改、实时同步）
                if sourceLoaded || mode == .source {
                    MarkdownTextView(text: $document.text, controller: editor, isActive: mode == .source)
                        .frame(width: mode == .source ? sourceWidth(geo.size.width) : 0)
                        .frame(maxHeight: .infinity)
                        .opacity(mode == .source ? 1 : 0)
                        .allowsHitTesting(mode == .source)
                    if mode == .source {
                        Rectangle()
                            .fill(Color(nsColor: RichStyle.lineColor))
                            .frame(width: 1)
                            // 线只有 1 点宽，能拖的范围左右各加宽 4 点
                            .overlay(SplitHandle(
                                onDrag: { x in
                                    let left = geo.frame(in: .global).minX
                                    splitFraction = clampedFraction((x - left) / max(geo.size.width, 1), width: geo.size.width)
                                },
                                onDoubleClick: { splitFraction = 0.5 }
                            ).frame(width: 9))
                            .zIndex(1)
                    }
                }
                // 单页延伸到工具栏下方（与 Pages 相同），不留一条分隔带
                RichTextEditor(text: $document.text, baseURL: fileURL?.deletingLastPathComponent(), controller: editor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .overlay(alignment: .topTrailing) { FindBarHost(model: editor.finder) }
    }

    /// 两边最窄各留 240 点；窗口太窄时各占一半
    private func clampedFraction(_ f: Double, width: Double) -> Double {
        let minF = 240 / width
        guard minF < 0.5 else { return 0.5 }
        return min(max(f, minF), 1 - minF)
    }

    private func sourceWidth(_ width: Double) -> Double {
        (width * clampedFraction(splitFraction, width: width)).rounded()
    }

    /// 右侧面板宽度范围：最窄 240，最宽 520 且保证编辑区至少留 320 点
    private func clampedInspectorWidth(_ w: Double, totalWidth: Double) -> Double {
        let maxW = max(240.0, min(520.0, totalWidth - 320.0))
        return min(max(w.rounded(), 240.0), maxW)
    }

    /// 切换视图前，先把单页中尚未写回的修改写回文档
    private var modeBinding: Binding<EditorMode> {
        Binding(get: { mode }, set: { newValue in
            if mode == .rich { editor.flushPendingEdits() }
            sourceLoaded = true
            mode = newValue
        })
    }

    private var statusBar: some View {
        // 只显示文件名和字数；鼠标停在文件名上显示完整路径
        HStack(spacing: 10) {
            Text(fileURL?.lastPathComponent ?? String(localized: "尚未保存"))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(fileURL?.path ?? "")
            languageMenu
            if editor.isExtractingImageText {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("正在提取图片中的文字…")
                }
            }
            Spacer()
            StatusStatsView(editor: editor, selection: editor.selection)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// 文档语言：决定汉字用中文、日文还是韩文的写法
    private var languageMenu: some View {
        Menu {
            Picker("语言", selection: $editor.language) {
                ForEach(DocLanguage.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(editor.language.title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("文档语言：决定汉字用中文、日文还是韩文的写法")
    }

    // MARK: 工具栏（系统标准按钮，适配 Liquid Glass）

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("显示方式", selection: modeBinding) {
                Label("单页", systemImage: "doc.richtext").tag(EditorMode.rich)
                Label("双页", systemImage: "rectangle.split.2x1").tag(EditorMode.source)
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
            .fixedSize()
            .help("显示方式")
        }
        // 中间：段落样式 | 文字样式 + 列表 | 插入 | 写作工具（独立胶囊，遵循 Liquid Glass 分组规范）
        ToolbarItem(placement: .principal) {
            ParagraphStyleMenu(editor: editor, selection: editor.selection)
        }
        ToolbarItem(placement: .principal) {
            HStack(spacing: 0) {
                ToolbarFormatGroup(editor: editor, selection: editor.selection)
                ToolbarListMenu(editor: editor, selection: editor.selection)
            }
        }
        ToolbarItem(placement: .principal) {
            HStack(spacing: 0) {
                toolbarGroup([.table, .image, .link])
                insertMoreMenu
            }
        }
        if SiriAIManager.isWritingToolsAvailable {
            ToolbarItem(placement: .principal) {
                Button { editor.perform(.writingTools) } label: {
                    Label("写作工具", systemImage: "apple.writing.tools")
                }
                .help("写作工具")
                .accessibilityLabel("写作工具")
            }
        }
        // 查找单独一个按钮，不和文件操作放在一组：在正文右上角浮出查找框（和 ⌘F 一样）
        ToolbarItem(placement: .primaryAction) {
            Button { editor.finder.show() } label: { Label("查找", systemImage: "magnifyingglass") }
                .help("查找")
                .accessibilityLabel("查找")
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { openWindow(id: "converter") } label: { Label("转换文件", systemImage: "arrow.down.doc") }
                .help("转换文件")
                .accessibilityLabel("转换文件")
            Menu {
                Button(EditorAction.exportPDF.title) { editor.perform(.exportPDF) }
                Button(EditorAction.exportWord.title) { editor.perform(.exportWord) }
                Button(EditorAction.exportHTML.title) { editor.perform(.exportHTML) }
            } label: {
                // 不用“方框加向上箭头”：那是系统“分享”的图标，放在这里会被当成分享
                Label("导出", systemImage: "doc.badge.arrow.up")
            }
            .help("导出")
            .accessibilityLabel("导出")
            // 苹果的分享面板（隔空投送、邮件、信息…）：分享这个 .md 文件；新文档还没存过、没有文件时不能分享
            Button { editor.share() } label: { Label("分享", systemImage: "square.and.arrow.up") }
                .disabled(fileURL == nil)
                .help("分享")
                .accessibilityLabel("分享")
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: Binding(get: { activePane == .format }, set: { _ in togglePane(.format) })) {
                Label("格式", systemImage: "paintbrush")
            }
            .help("格式")
            .accessibilityLabel("格式")
            Toggle(isOn: Binding(get: { activePane == .outline }, set: { _ in togglePane(.outline) })) {
                Label("目录", systemImage: "list.bullet.indent")
            }
            .help("目录")
            .accessibilityLabel("目录")
            if SiriAIManager.isLanguageModelAvailable {
                Toggle(isOn: Binding(get: { activePane == .summary }, set: { _ in togglePane(.summary) })) {
                    Label { Text(verbatim: "Apple Intelligence") } icon: { Image(systemName: "sparkles") }
                }
                .help(Text(verbatim: "Apple Intelligence"))
                .accessibilityLabel(Text(verbatim: "Apple Intelligence"))
            }
        }
    }

    /// 工具栏中的一组按钮（显示为一个整体）
    private func toolbarGroup(_ actions: [EditorAction]) -> some View {
        ControlGroup {
            ForEach(actions) { action in
                if action == .image {
                    imageMenu
                } else {
                    Button { editor.perform(action) } label: { Label(action.title, systemImage: action.symbol) }
                        .help(action.title)
                        .accessibilityLabel(action.title)
                }
            }
        }
        .controlGroupStyle(.navigation)
    }

    /// 图片按钮：本机图片、在线图片、生成图像
    private var imageMenu: some View {
        Menu {
            Button("此设备上的图片…") { editor.perform(.image) }
            Button(EditorAction.webImage.menuTitle) { editor.perform(.webImage) }
            if SiriAIManager.isImagePlaygroundAvailable {
                Button(EditorAction.imagePlayground.menuTitle) { editor.perform(.imagePlayground) }
            }
        } label: {
            Label(EditorAction.image.title, systemImage: EditorAction.image.symbol)
        }
        .menuIndicator(.visible)
        .help(EditorAction.image.title)
        .accessibilityLabel(EditorAction.image.title)
    }

    /// “+”菜单：工具栏上没有的插入命令，分组与菜单栏“插入”相同
    private var insertMoreMenu: some View {
        Menu {
            ForEach(Array(EditorAction.insertGroups.enumerated()), id: \.offset) { i, group in
                let rest = group.filter { ![.image, .webImage, .table, .link].contains($0) }
                if !rest.isEmpty {
                    Divider()
                    if group.contains(.details) {
                        Menu("提示框") {
                            ForEach(MDCallout.allCases, id: \.self) { c in Button(c.title) { editor.callout(c) } }
                        }
                        Menu("代码块") {
                            Button("纯文本") { editor.codeBlock() }
                            Divider()
                            ForEach(codeLanguages, id: \.self) { lang in Button(lang) { editor.codeBlock(lang) } }
                        }
                    }
                    ForEach(rest) { action in Button(action.menuTitle) { editor.perform(action) } }
                }
            }
        } label: {
            Label("插入", systemImage: "plus")
        }
        .help("插入")
        .accessibilityLabel("插入")
    }
}

/// 单独观察选区字数，避免光标移动时重绘整个编辑器窗口
private struct StatusStatsView: View {
    @ObservedObject var editor: EditorController
    @ObservedObject var selection: SelectionModel

    var body: some View {
        Group {
            if selection.selectedChars > 0 {
                Text("已选 \(selection.selectedChars) 字 · \(editor.stats)")
            } else {
                Text(editor.stats)
            }
        }
        .monospacedDigit()
    }
}

/// 工具栏粗体 / 斜体 / 下划线按钮组，随光标状态显示按下高亮
private struct ToolbarFormatGroup: View {
    let editor: EditorController
    @ObservedObject var selection: SelectionModel

    var body: some View {
        ControlGroup {
            ForEach([EditorAction.bold, .italic, .underline]) { action in
                Toggle(isOn: Binding(
                    get: { selection.richFocused && selection.state.active.contains(action) },
                    set: { _ in editor.perform(action) }
                )) {
                    Label(action.title, systemImage: action.symbol)
                }
                .help(action.title)
                .accessibilityLabel(action.title)
            }
        }
        .controlGroupStyle(.navigation)
    }
}

/// 工具栏列表菜单（项目符号 / 编号 / 待办），图标随当前段落列表类型切换
private struct ToolbarListMenu: View {
    let editor: EditorController
    @ObservedObject var selection: SelectionModel

    private var currentIcon: String {
        guard selection.richFocused else { return EditorAction.bullet.symbol }
        switch selection.state.kind {
        case .ordered: return EditorAction.numbered.symbol
        case .task: return EditorAction.task.symbol
        default: return EditorAction.bullet.symbol
        }
    }

    private func isCurrent(_ action: EditorAction) -> Bool {
        guard selection.richFocused else { return false }
        switch (action, selection.state.kind) {
        case (.bullet, .bullet), (.numbered, .ordered), (.task, .task): return true
        default: return false
        }
    }

    var body: some View {
        Menu {
            ForEach([EditorAction.bullet, .numbered, .task]) { action in
                Toggle(isOn: Binding(get: { isCurrent(action) }, set: { _ in editor.perform(action) })) {
                    Label(action.title, systemImage: action.symbol)
                }
            }
        } label: {
            Label("列表", systemImage: currentIcon)
        }
        .help("列表")
        .accessibilityLabel("列表")
    }
}

private extension View {
    /// 工具栏中不显示文件名（文件名在底部状态栏），中间的按钮才能在窗口正中
    @ViewBuilder
    func hidesToolbarTitle() -> some View {
        if #available(macOS 26.0, *) {
            toolbar(removing: .title)   // 背景交给系统（滚动边缘效果）
        } else if #available(macOS 15.0, *) {
            toolbar(removing: .title)
                // macOS 15 没有滚动边缘效果，工具栏用系统的半透明背景，内容滚到下面时模糊显示
                .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        } else {
            self
        }
    }
}

/// 菜单栏“显示 → 单页 / 双页”用来切换当前窗口的显示方式
struct EditorModeSwitchKey: FocusedValueKey {
    typealias Value = (EditorMode) -> Void
}

/// 菜单栏“显示 → 显示/隐藏右侧面板”
struct InspectorToggleKey: FocusedValueKey {
    typealias Value = (InspectorPane) -> Void
}

extension FocusedValues {
    var editorModeSwitch: ((EditorMode) -> Void)? {
        get { self[EditorModeSwitchKey.self] }
        set { self[EditorModeSwitchKey.self] = newValue }
    }

    var inspectorToggle: ((InspectorPane) -> Void)? {
        get { self[InspectorToggleKey.self] }
        set { self[InspectorToggleKey.self] = newValue }
    }
}

/// 文档窗口用你最后一次拉好的大小打开（第一次用 980 × 660）。
/// 系统重新打开上次的窗口时会沿用当时的大小（比如铺满屏幕），这里统一改回记住的大小，只用调一次。
/// 同时监听系统“历史版本”浏览界面进入与退出，自动切为单页并收起右侧面板。
struct WindowSizeKeeper: NSViewRepresentable {
    static let key = "editorWindowSize"
    var onVersionBrowserChange: ((Bool) -> Void)?

    func makeNSView(context: Context) -> Probe {
        let p = Probe()
        p.onVersionBrowserChange = onVersionBrowserChange
        return p
    }
    func updateNSView(_ view: Probe, context: Context) {
        view.onVersionBrowserChange = onVersionBrowserChange
        if let window = view.window {
            DispatchQueue.main.async {
                WindowSizeKeeper.applyToolbarToolTips(to: window)
            }
        }
    }

    final class Probe: NSView {
        var onVersionBrowserChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?
        private var versionEnterObserver: NSObjectProtocol?
        private var versionExitObserver: NSObjectProtocol?
        private weak var observedWindow: NSWindow?
        private var sizeApplied = false   // 只在第一次放进窗口时改大小，合并标签页后不再改

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return removeObservers() }
            if NSDocumentController.shared.document(for: window)?.isInViewingMode == true {
                DispatchQueue.main.async { [weak self] in self?.onVersionBrowserChange?(true) }
            }
            DispatchQueue.main.async { WindowSizeKeeper.applyToolbarToolTips(to: window) }
            // 标签页合并、拖出成新窗口后要改看新窗口
            guard window !== observedWindow else { return }
            removeObservers()
            observedWindow = window
            // 等系统恢复完窗口位置再改大小；全屏的窗口不动
            if !sizeApplied {
                sizeApplied = true
                DispatchQueue.main.async { if !window.styleMask.contains(.fullScreen) { WindowSizeKeeper.apply(to: window) } }
            }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { note in
                guard let w = note.object as? NSWindow else { return }
                UserDefaults.standard.set(NSStringFromSize(w.frame.size), forKey: WindowSizeKeeper.key)
            }
            versionEnterObserver = NotificationCenter.default.addObserver(forName: NSWindow.willEnterVersionBrowserNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onVersionBrowserChange?(true) }
            }
            versionExitObserver = NotificationCenter.default.addObserver(forName: NSWindow.didExitVersionBrowserNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onVersionBrowserChange?(false) }
            }
        }

        private func removeObservers() {
            for o in [observer, versionEnterObserver, versionExitObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(o) }
            observer = nil
            versionEnterObserver = nil
            versionExitObserver = nil
            observedWindow = nil
        }

        deinit {
            for o in [observer, versionEnterObserver, versionExitObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(o) }
        }
    }

    @MainActor
    static func applyToolbarToolTips(to window: NSWindow) {
        guard let toolbar = window.toolbar else { return }

        func shortLabel(of view: NSView) -> String? {
            if let label = view.accessibilityLabel(), !label.isEmpty { return label }
            if let title = view.accessibilityTitle(), !title.isEmpty { return title }
            if let btn = view as? NSButton, !btn.title.isEmpty { return btn.title }
            return nil
        }

        func applyViewTree(_ view: NSView) {
            if let seg = view as? NSSegmentedControl {
                for i in 0..<seg.segmentCount {
                    if (seg.toolTip(forSegment: i) ?? "").isEmpty,
                       let segLabel = seg.label(forSegment: i), !segLabel.isEmpty {
                        seg.setToolTip(segLabel, forSegment: i)
                    }
                }
            } else if view is NSControl {
                if let label = shortLabel(of: view) {
                    view.toolTip = label
                }
            }
            for sub in view.subviews {
                applyViewTree(sub)
            }
        }

        func applyItem(_ item: NSToolbarItem) {
            if let group = item as? NSToolbarItemGroup {
                for sub in group.subitems { applyItem(sub) }
            }
            if !item.label.isEmpty {
                item.toolTip = item.label
            }
            if let view = item.view {
                applyViewTree(view)
                if (view.toolTip ?? "").isEmpty, !item.label.isEmpty {
                    view.toolTip = item.label
                }
            }
        }

        for item in toolbar.items {
            applyItem(item)
        }
    }

    @MainActor static func apply(to window: NSWindow) {
        let saved = UserDefaults.standard.string(forKey: key).map(NSSizeFromString)
        var size = saved.flatMap { $0.width >= 400 && $0.height >= 300 ? $0 : nil } ?? NSSize(width: 980, height: 660)
        guard let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        size.width = min(size.width, screen.width)
        size.height = min(size.height, screen.height)
        guard abs(window.frame.width - size.width) > 1 || abs(window.frame.height - size.height) > 1 else { return }
        // 左上角不动，放不下时挪回屏幕里
        var frame = NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
        window.setFrame(frame, display: true)
    }
}

/// 双页中间分隔线上能拖的一条：鼠标移上去变成左右箭头，拖动报告鼠标在窗口里的横坐标，双击恢复一半一半
struct SplitHandle: NSViewRepresentable {
    var onDrag: (Double) -> Void
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {
        view.onDrag = onDrag
        view.onDoubleClick = onDoubleClick
    }

    final class HandleView: NSView {
        var onDrag: ((Double) -> Void)?
        var onDoubleClick: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        required init?(coder: NSCoder) { fatalError() }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func hitTest(_ point: NSPoint) -> NSView? {
            frame.contains(point) ? self : nil
        }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { onDoubleClick?() }
        }
        override func mouseDragged(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
            onDrag?(event.locationInWindow.x)
        }
    }
}

/// 挂载系统原生翻译气泡与整篇文档翻译任务（用 #available 兼容旧版 macOS）
private struct EditorAIFeaturesModifier: ViewModifier {
    @ObservedObject var editor: EditorController

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .translationPresentation(
                    isPresented: $editor.translationPresented,
                    text: editor.translationSourceText
                ) { translated in
                    editor.applyTranslationReplacement(translated)
                }
                .modifier(DocumentTranslationModifier(editor: editor))
        } else if #available(macOS 14.4, *) {
            content
                .translationPresentation(
                    isPresented: $editor.translationPresented,
                    text: editor.translationSourceText
                ) { translated in
                    editor.applyTranslationReplacement(translated)
                }
        } else {
            content
        }
    }
}

@available(macOS 15.0, *)
private struct DocumentTranslationModifier: ViewModifier {
    @ObservedObject var editor: EditorController
    @State private var config: TranslationSession.Configuration?
    @State private var activeRequestID: UUID?

    func body(content: Content) -> some View {
        content
            .onChange(of: editor.documentTranslationRequest) { _, req in
                guard let req else { return }
                activeRequestID = req.id
                let target = Locale.Language(identifier: req.targetLanguage)
                if config == nil {
                    config = TranslationSession.Configuration(source: nil, target: target)
                } else {
                    config?.target = target
                    config?.invalidate()
                }
            }
            .translationTask(config) { session in
                guard let req = editor.documentTranslationRequest, req.id == activeRequestID else { return }
                do {
                    var map: [String: String] = [:]
                    let batchSize = 40
                    var idx = 0
                    while idx < req.segments.count {
                        let end = min(idx + batchSize, req.segments.count)
                        let batch = req.segments[idx..<end].map {
                            TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id)
                        }
                        let responses = try await session.translations(from: batch)
                        for res in responses {
                            if let id = res.clientIdentifier {
                                map[id] = res.targetText
                            }
                        }
                        idx = end
                    }
                    let translated = MarkdownTranslator.applyTranslations(map, to: req.sourceMarkdown)
                    await MainActor.run {
                        editor.finishDocumentTranslation(translated, id: req.id)
                    }
                } catch {
                    await MainActor.run {
                        editor.failDocumentTranslation(error, id: req.id)
                    }
                }
            }
    }
}
