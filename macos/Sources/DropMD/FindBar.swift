import AppKit
import SwiftUI

/// 文中查找：在当前编辑区里找词，全部匹配浅黄高亮、当前那处深一些，可在各处之间跳。
/// 高亮是排版层的临时颜色，不写进文字，也不进撤销
@MainActor
final class FindModel: ObservableObject {
    @Published var visible = false
    @Published var query = "" { didSet { if query != oldValue { search(jump: true) } } }
    @Published private(set) var count = 0
    @Published private(set) var current = 0
    /// 每次按 ⌘F 加一：查找框据此把焦点放回输入框、选中已有的字
    @Published private(set) var focusRequest = 0

    /// 当前要查的编辑区（单页，或双页里光标所在的一边）
    var target: () -> NSTextView? = { nil }
    private weak var highlighted: NSTextView?
    private var matches: [NSRange] = []
    /// shortcut: 匹配超过这么多处只高亮前面这些，长文档里搜一个字不卡；不够用时再提高
    static let maxMatches = 5000

    func show() {
        if !visible { visible = true }
        focusRequest += 1
        search(jump: false)
    }

    func close() {
        visible = false
        clearHighlights()
        matches = []
        count = 0
    }

    /// 用选中的文字查找（⌘E）
    func useSelection() {
        guard let tv = target() else { return }
        let sel = tv.selectedRange()
        guard sel.length > 0 else { return }
        if !visible { visible = true }
        let text = (tv.string as NSString).substring(with: sel)
        if query == text { search(jump: true) } else { query = text }   // 词和上次一样时 query 没变，不会自动重新找
        focusRequest += 1
    }

    func next() { step(1) }
    func previous() { step(-1) }

    /// 文字改了、或换了编辑区：按现在的内容重新找，停在原来那处附近，不跳走
    func refresh() {
        guard visible, target()?.hasMarkedText() != true else { return }   // 输入法还没确认：等确认后再找，别动正在输入的字
        search(jump: false)
    }

    private func step(_ delta: Int) {
        if !visible { show() }
        // 每次都按现在的文字重新找：改过字、换了一边以后，记下的位置可能已经不对（越界会崩溃）。
        // 从光标处（上次选中的那处）开始数，再往前或往后一处
        search(jump: false)
        guard !matches.isEmpty, let tv = target() else { return }
        // 下一处：光标后面第一处（选中的正是某处时跳过它）；上一处：光标前面最后一处
        let sel = tv.selectedRange()
        current = delta > 0 ? matches.firstIndex { $0.location > sel.location || ($0.location == sel.location && sel.length == 0) } ?? 0
                            : matches.lastIndex { $0.location < sel.location } ?? matches.count - 1
        reveal()
    }

    private func search(jump: Bool) {
        guard visible else { return }
        clearHighlights()
        matches = []
        guard let tv = target(), !query.isEmpty else { count = 0; current = 0; return }
        let ns = tv.string as NSString
        var range = NSRange(location: 0, length: ns.length)
        while range.length > 0, matches.count < Self.maxMatches {
            let r = ns.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: range)
            guard r.location != NSNotFound, r.length > 0 else { break }
            matches.append(r)
            range = NSRange(location: NSMaxRange(r), length: ns.length - NSMaxRange(r))
        }
        count = matches.count
        // 从光标处往后找第一处（Safari、备忘录一样）
        let caret = tv.selectedRange().location
        current = matches.firstIndex { $0.location >= caret } ?? 0
        if jump, let first = matches.firstIndex(where: { NSMaxRange($0) > caret }) { current = first }
        if !matches.isEmpty, jump { reveal() } else { paint(tv) }
    }

    private func reveal() {
        guard let tv = target(), current < matches.count, NSMaxRange(matches[current]) <= (tv.string as NSString).length else { return }
        paint(tv)
        let r = matches[current]
        tv.setSelectedRange(r)
        tv.scrollRangeToVisible(r)
        tv.showFindIndicator(for: r)
    }

    private func paint(_ tv: NSTextView) {
        guard let lm = tv.layoutManager else { return }
        clearHighlights()
        let all = NSColor.findHighlightColor.withAlphaComponent(0.35)
        for (i, r) in matches.enumerated() where NSMaxRange(r) <= (tv.string as NSString).length {
            lm.addTemporaryAttribute(.backgroundColor, value: i == current ? NSColor.findHighlightColor : all, forCharacterRange: r)
        }
        highlighted = tv
    }

    private func clearHighlights() {
        defer { highlighted = nil }
        guard let tv = highlighted, let lm = tv.layoutManager else { return }
        // 整篇清（改字后底色会跟着字挪，记下的位置不准），只留输入法正在输入的那段（它也用临时底色）
        let length = (tv.string as NSString).length
        let raw = tv.hasMarkedText() ? tv.markedRange() : NSRange(location: NSNotFound, length: 0)
        let marked = raw.location != NSNotFound && NSMaxRange(raw) <= length ? raw : NSRange(location: length, length: 0)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: marked.location))
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: NSMaxRange(marked), length: length - NSMaxRange(marked)))
    }
}

/// 正文右上角浮出的查找框：输入框、匹配计数、上一个、下一个、关闭；样式与工具栏的按钮组一致
struct FindBar: View {
    @ObservedObject var model: FindModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("查找", text: $model.query)
                .textFieldStyle(.plain)
                .frame(width: 180)
                .focused($fieldFocused)
                // 用 onSubmit 而不是拦回车：日语、中文输入法用回车选字确认时不会触发，确认完再按回车才跳到下一个
                .onSubmit {
                    NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? model.previous() : model.next()
                    fieldFocused = true
                }
                .onExitCommand { model.close() }
            if !model.query.isEmpty {
                Text(model.count == 0 ? String(localized: "无结果") : "\(model.current + 1)/\(model.count)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            HandButton(symbol: "chevron.up", label: String(localized: "查找上一个"), enabled: model.count > 0) { model.previous() }
                .frame(width: 20, height: 20)
            HandButton(symbol: "chevron.down", label: String(localized: "查找下一个"), enabled: model.count > 0) { model.next() }
                .frame(width: 20, height: 20)
            HandButton(symbol: "xmark", label: String(localized: "关闭"), enabled: true) { model.close() }
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .findBarBackground()
        .onAppear { fieldFocused = true }
        .onChange(of: model.focusRequest) { _, _ in fieldFocused = true }
    }
}

private extension View {
    @ViewBuilder
    func findBarBackground() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        #else
        self.background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        #endif
    }
}

/// 查找框只在打开时出现，离工具栏和右边留出一点距离
struct FindBarHost: View {
    @ObservedObject var model: FindModel
    var body: some View {
        if model.visible {
            FindBar(model: model)
                .padding(.top, 10)
                .padding(.trailing, 16)
        }
    }
}



/// 查找框里的小图标按钮。用 AppKit 按钮并登记手形指针区域：查找框浮在编辑区上，
/// SwiftUI 按钮盖不过下面编辑区的 I 形指针区域，鼠标移上去不变手形
private struct HandButton: NSViewRepresentable {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> HandCursorButton {
        let b = HandCursorButton()
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.target = context.coordinator
        b.action = #selector(Coordinator.fire)
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    func updateNSView(_ b: HandCursorButton, context: Context) {
        context.coordinator.action = action
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        b.contentTintColor = enabled ? .secondaryLabelColor : .tertiaryLabelColor
        b.toolTip = label
        b.setAccessibilityLabel(label)
        b.isEnabled = enabled
        b.window?.invalidateCursorRects(for: b)
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func fire() { action() }
    }
}

final class HandCursorButton: NSButton {
    /// 窗口里现有的这类按钮：下面的编辑区据此判断鼠标是不是停在按钮上
    private static let live = NSHashTable<HandCursorButton>.weakObjects()

    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.live.add(self) } else { Self.live.remove(self) }
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    /// 按钮自己的指针跟踪区域：窗口重置指针时会先问到这里
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        if isEnabled { NSCursor.pointingHand.set() } else { super.cursorUpdate(with: event) }
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled { NSCursor.pointingHand.set() }
    }

    /// 点了之后编辑区跳到下一处、重新排版，窗口会把指针重置成箭头：按下时、松开后、界面刷新后都设回手形
    override func mouseDown(with event: NSEvent) {
        NSCursor.pointingHand.set()
        super.mouseDown(with: event)
        for delay in [0.0, 0.05, 0.15, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.claimIfHovered() }
        }
    }

    private func claimIfHovered() {
        guard let window, isEnabled else { return }
        if bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { NSCursor.pointingHand.set() }
    }

    /// 鼠标在某个可点的按钮上：设成手形并返回 true（编辑区在 mouseMoved、cursorUpdate 开头调用，别再设回 I 形）
    static func claimPointer(_ event: NSEvent) -> Bool {
        for b in live.allObjects where b.isEnabled && !b.isHiddenOrHasHiddenAncestor && b.window === event.window {
            if b.bounds.contains(b.convert(event.locationInWindow, from: nil)) {
                NSCursor.pointingHand.set()
                return true
            }
        }
        return false
    }
}
