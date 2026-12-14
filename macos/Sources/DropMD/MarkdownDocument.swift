import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Markdown 文本（.md / .markdown），在 Info.plist 中声明
    static let markdownText = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

/// Markdown 文档。读取时自动识别 UTF-8 / UTF-16 / GB18030 / Shift-JIS 等编码；保存时用回原来的编码，
/// 编码判断错了（显示成乱码）时，只要没改内容，文件也不会变。原编码写不下新打的字时才存成 UTF-8。
struct MarkdownDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.markdownText, .plainText] }
    static var writableContentTypes: [UTType] { [.markdownText] }

    var text: String
    private var encoding: String.Encoding = .utf8
    private var bom = Data()   // 文件开头的 BOM，文字里不带，保存时写回

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try self.init(data: data)
    }

    /// 识别不出编码时不打开：打开就是乱码，一保存原内容就没了
    init(data: Data) throws {
        guard let found = Self.detect(data) else {
            // 不用 CocoaError：系统会换成自己的文字（“指定一种文本编码”），而 App 没有这个选项
            throw NSError(domain: "io.github.dropmd.document", code: 1, userInfo: [
                NSLocalizedFailureReasonErrorKey: String(localized: "无法识别这个文件的文字编码，所以没有打开。文件没有任何改动。"),
            ])
        }
        (text, encoding, bom) = found
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data())
    }

    func data() -> Data {
        text.data(using: encoding).map { bom + $0 } ?? Data(text.utf8)
    }

    /// 不经文档窗口直接改写文件：替身写到它指向的文件；用系统替换保留访达标签、权限等属性
    static func write(_ data: Data, over url: URL) throws {
        let fm = FileManager.default
        let target = url.resolvingSymlinksInPath()
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: dir) }
        let temp = dir.appendingPathComponent(target.lastPathComponent)
        try data.write(to: temp)
        _ = try fm.replaceItemAt(target, withItemAt: temp)
    }

    /// 快速查看用：只是看一眼，识别不出也尽量显示
    static func decode(_ data: Data) -> String {
        detect(data)?.text ?? String(decoding: data, as: UTF8.self)
    }

    /// 向已有文本末尾追加一段内容，沿用原文件换行符（CRLF/LF），并按标量数末尾换行以免把 \r\n 算错
    static func appending(_ addition: String, to existing: String) -> String {
        guard !addition.isEmpty else { return existing }
        if existing.isEmpty { return addition + "\n" }
        let nl = existing.contains("\r\n") ? "\r\n" : "\n"
        let scalars = existing.unicodeScalars
        var i = scalars.endIndex
        var trailing = 0
        while trailing < 2, i > scalars.startIndex {
            let prev = scalars.index(before: i)
            if scalars[prev] == "\n" {
                trailing += 1
                i = prev
                if i > scalars.startIndex {
                    let cr = scalars.index(before: i)
                    if scalars[cr] == "\r" { i = cr }
                }
            } else {
                break
            }
        }
        let separator = String(repeating: nl, count: 2 - trailing)
        return existing + separator + addition + nl
    }

    /// 绝大部分是正常的 UTF-8，只坏了几个字节：系统会猜成别的编码，整篇都成乱码，改了再存就真坏了
    private static func looksLikeDamagedUTF8(_ data: Data) -> Bool {
        let b = [UInt8](data)
        var valid = 0, invalid = 0, i = 0
        while i < b.count {
            let n = b[i] < 0x80 ? 0 : b[i] >= 0xC2 && b[i] <= 0xDF ? 1 : b[i] >= 0xE0 && b[i] <= 0xEF ? 2 : b[i] >= 0xF0 && b[i] <= 0xF4 ? 3 : -1
            if n == 0 { i += 1; continue }
            if n > 0, i + n < b.count, b[(i + 1)...(i + n)].allSatisfy({ $0 & 0xC0 == 0x80 }) {
                valid += 1
                i += n + 1
            } else {
                invalid += 1
                i += 1
            }
        }
        return valid > 0 && valid >= invalid * 4
    }

    /// 没有 BOM 的 UTF-16：允许“一”(U+4E00) / “　”(U+3000) 等字符在对侧产生少量 0 字节，排除 NUL 码元与控制字符
    private static func utf16WithoutBOM(_ data: Data) -> String.Encoding? {
        guard data.count >= 2, data.count % 2 == 0 else { return nil }
        let bytes = [UInt8](data)
        var oddZeros = 0, evenZeros = 0
        var leValid = true, beValid = true
        var leWhitespace = 0, beWhitespace = 0
        func isTextByte(_ b: UInt8) -> Bool {
            b == 9 || b == 10 || b == 13 || (0x20...0x7E).contains(b) || b >= 0xA0
        }
        func isWhitespaceByte(_ b: UInt8) -> Bool {
            b == 9 || b == 10 || b == 13 || b == 0x20
        }
        for i in stride(from: 0, to: bytes.count, by: 2) {
            let b0 = bytes[i], b1 = bytes[i + 1]
            if b0 == 0 && b1 == 0 { return nil }
            if b1 == 0 {
                oddZeros += 1
                if !isTextByte(b0) { leValid = false }
                if isWhitespaceByte(b0) { leWhitespace += 1 }
            } else if b0 == 0 {
                evenZeros += 1
                if !isTextByte(b1) { beValid = false }
                if isWhitespaceByte(b1) { beWhitespace += 1 }
            }
        }
        let totalZeros = oddZeros + evenZeros
        guard totalZeros * 8 >= data.count else { return nil }
        let leWins = leValid && (
            (leWhitespace > 0 && beWhitespace == 0) ||
            (leWhitespace >= beWhitespace && oddZeros >= max(1, evenZeros * 2))
        )
        let beWins = beValid && (
            (beWhitespace > 0 && leWhitespace == 0) ||
            (beWhitespace >= leWhitespace && evenZeros >= max(1, oddZeros * 2))
        )
        if leWins && !beWins { return .utf16LittleEndian }
        if beWins && !leWins { return .utf16BigEndian }
        return nil
    }

    /// UTF-16 的纯 ASCII 同时是合法的 UTF-8，只有严格交替的 NUL 与 ASCII 文本才优先判为 UTF-16。
    private static func utf16ASCIIWithoutBOM(_ data: Data) -> String.Encoding? {
        guard data.count >= 2, data.count % 2 == 0 else { return nil }
        let nullOffset = data.first == 0 ? 0 : 1
        guard data[data.startIndex + nullOffset] == 0,
              data.enumerated().allSatisfy({ offset, byte in
                  offset % 2 == nullOffset ? byte == 0 : (0x20...0x7E).contains(byte) || byte == 9 || byte == 10 || byte == 13
              }) else { return nil }
        return nullOffset == 0 ? .utf16BigEndian : .utf16LittleEndian
    }

    private static func detect(_ data: Data) -> (text: String, encoding: String.Encoding, bom: Data)? {
        // UTF-32 小端的 BOM（FF FE 00 00）开头和 UTF-16 小端（FF FE）一样，要先认
        for (mark, encoding) in [([0xEF, 0xBB, 0xBF], String.Encoding.utf8), ([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian),
                                 ([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian), ([0xFF, 0xFE], .utf16LittleEndian),
                                 ([0xFE, 0xFF], .utf16BigEndian)] as [([UInt8], String.Encoding)] {
            if data.starts(with: mark), let s = String(data: Data(data.dropFirst(mark.count)), encoding: encoding) {
                return (s, encoding, Data(mark))
            }
        }
        if let encoding = utf16ASCIIWithoutBOM(data), let s = String(data: data, encoding: encoding) { return (s, encoding, Data()) }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8, Data()) }
        if looksLikeDamagedUTF8(data) { return nil }
        if let encoding = utf16WithoutBOM(data), let s = String(data: data, encoding: encoding) { return (s, encoding, Data()) }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        var converted: NSString?
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: [String.Encoding.utf16.rawValue, gb18030.rawValue,
                                         String.Encoding.shiftJIS.rawValue, String.Encoding.japaneseEUC.rawValue],
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: nil
        )
        guard found != 0, let s = converted as String? else { return nil }
        return (s, String.Encoding(rawValue: found), Data())
    }
}
