import AppKit
import Foundation

/// 版本号比较（语义化版本：1.2.0 > 1.2.0-beta.2 > 1.2.0-beta.1 > 1.1.1）
struct AppVersion: Comparable, CustomStringConvertible {
    let numbers: [Int]
    let prerelease: [String]   // 例如 ["beta", "1"]；正式版为空
    let description: String

    init?(_ text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        guard !s.isEmpty else { return nil }
        let parts = s.split(separator: "-", maxSplits: 1).map(String.init)
        let nums = parts[0].split(separator: ".").map { Int($0) }
        guard !nums.isEmpty, nums.allSatisfy({ $0 != nil }) else { return nil }
        numbers = nums.compactMap { $0 }
        prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        description = s
    }


    static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.numbers.count, b.numbers.count)
        for i in 0..<n {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        // 数字相同时：测试版 < 正式版
        if a.prerelease.isEmpty != b.prerelease.isEmpty { return !a.prerelease.isEmpty }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            if let xi = Int(x), let yi = Int(y) { return xi < yi }
            if (Int(x) != nil) != (Int(y) != nil) { return Int(x) != nil }   // 数字标识小于文字标识
            return x < y
        }
        return a.prerelease.count < b.prerelease.count
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// GitHub Releases 中的一个版本
/// 更新说明只留界面语言那一段。说明里中文在前，其他语言各以一行 **English** / **日本語** / **繁體中文** 开头；
/// “## 版本”和“---”各语言共用。要的语言没有就退回：繁体 → 中文，日文 → 英文 → 中文。
func releaseNotes(_ body: String, language: String) -> String {
    let markers = ["**English**": "en", "**日本語**": "ja", "**繁體中文**": "zh-Hant"]
    let normalized = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var section = "zh"
    var lines: [(section: String?, text: String)] = []   // section 为 nil：共用的行
    for line in normalized.components(separatedBy: "\n") {
        let t = line.trimmingCharacters(in: .whitespaces)
        if let s = markers[t] { section = s; continue }
        if t.hasPrefix("## ") || t == "---" { section = "zh"; lines.append((nil, line)); continue }
        lines.append((t.isEmpty ? nil : section, line))
    }
    let wanted = language == "zh-Hant" ? ["zh-Hant", "zh"] : language == "ja" ? ["ja", "en", "zh"]
        : language == "zh" ? ["zh"] : ["en", "zh"]
    let has = Set(lines.compactMap(\.section))
    let pick = wanted.first { has.contains($0) } ?? "zh"
    return lines.filter { $0.section == nil || $0.section == pick }.map(\.text).joined(separator: "\n")
        .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// 更新窗口里说明的一行：标题、列表项（level 是缩进层级）、普通文字、空行
enum ReleaseNoteLine: Equatable {
    case heading(String)
    case bullet(level: Int, text: String)
    case text(String)
    case blank
}

/// 把更新说明拆成一行一行（标题 ## 、列表 - * + ），列表项单独排版，折行时和上一行的字对齐
func releaseNoteLines(_ notes: String) -> [ReleaseNoteLine] {
    let normalized = notes.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return normalized.components(separatedBy: "\n").map { line in
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return .blank }
        if let r = t.range(of: "^#{1,6} +", options: .regularExpression) {
            return .heading(t[r.upperBound...].trimmingCharacters(in: .whitespaces))
        }
        if let r = line.range(of: "^ *[-*+] +", options: .regularExpression) {
            return .bullet(level: line.prefix { $0 == " " }.count / 2, text: String(line[r.upperBound...]))
        }
        return .text(line)
    }
}

struct ReleaseInfo: Decodable, Identifiable {
    struct Asset: Decodable {
        let name: String
        let url: URL   // 走 api.github.com 下载：github.com 的下载地址偶尔对小文件一直返回 504
    }

    let tagName: String
    let body: String?
    let prerelease: Bool
    let draft: Bool
    let htmlUrl: URL
    let assets: [Asset]

    var id: String { tagName }
    var version: AppVersion? { AppVersion(tagName) }
    /// 测试版：GitHub 上标了“预发布”，或版本号带 -beta 等后缀（发布时漏标也不会推给只要正式版的人）
    var isBeta: Bool { prerelease || !(version?.prerelease.isEmpty ?? true) }

    /// 可以提示的最新版本：去掉草稿和看不懂的版本号；不要测试版时去掉测试版
    static func newest(_ releases: [ReleaseInfo], includeBeta: Bool) -> ReleaseInfo? {
        releases.filter { !$0.draft && $0.version != nil && (includeBeta || !$0.isBeta) }
            .max { $0.version! < $1.version! }
    }
    var dmg: Asset? { assets.first { $0.name.lowercased().hasSuffix(".dmg") } }
    /// App 内更新用的 zip（解压即可，不用挂载磁盘）；旧版本的发布没有
    var zip: Asset? { assets.first { $0.name.lowercased().hasSuffix(".zip") } }
    func checksum(for asset: Asset) -> Asset? {
        assets.first { $0.name == asset.name + ".sha256" }
    }
}

/// 软件更新：查询 GitHub Releases 上的新版本，下载安装包并校验。
/// 只有用户开启“自动检查”或手动点击“检查更新”时才会联网，不发送任何文件或个人信息。
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case downloading
        case installing          // 正在解开安装包、准备新版本
        case readyToRestart      // 新版本已放好，重启后生效
        case downloaded(URL, String)  // 无法自动替换时：已打开安装包，由用户拖到“应用程序”；附原因
        case failed(String)
    }

    @Published var state: State = .idle
    @Published var latest: ReleaseInfo?
    @Published var progress: Double = 0
    @Published var lastChecked: Date?

    nonisolated static let autoCheckKey = "autoCheckUpdates"

    /// 未保存自动检查设置且配置了更新来源时，启动时需要先弹窗询问
    nonisolated static func shouldAskAutoCheck(storedValue: Any?, hasRepository: Bool = true) -> Bool {
        hasRepository && storedValue == nil
    }

    private let defaults = UserDefaults.standard
    @Published var autoCheck: Bool { didSet { defaults.set(autoCheck, forKey: Self.autoCheckKey) } }
    @Published var includeBeta: Bool {
        didSet {
            defaults.set(includeBeta, forKey: "includeBetaUpdates")
            // 已经检查过（页面上有结果）时按新设置马上重查，否则还显示改之前的结果；没检查过不联网
            guard includeBeta != oldValue else { return }
            switch state {
            case .upToDate, .available, .failed: Task { await check() }
            default: break
            }
        }
    }

    private var downloadTask: Task<Void, Never>?
    private var replaceProcess: Process?

    /// 发布安装包的 GitHub 仓库（Info.plist 中的 DropMDUpdateRepository，格式 owner/repo）
    static var repository: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "DropMDUpdateRepository") as? String
        guard let value, value.split(separator: "/").count == 2 else { return nil }
        return value
    }

    static var currentVersionText: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0"
    }

    static var currentVersion: AppVersion? { AppVersion(currentVersionText) }

    private init() {
        // 没设置过时默认启动时检查更新（只读 GitHub 上的版本列表，不下载、不安装）
        autoCheck = defaults.object(forKey: Self.autoCheckKey) as? Bool ?? true
        // 默认只提示正式版（新版本先发测试版、再发正式版），装着测试版也一样；用户在更新窗口里勾选后才提示测试版
        includeBeta = defaults.bool(forKey: "includeBetaUpdates")
        lastChecked = defaults.object(forKey: "lastUpdateCheck") as? Date
    }

    // MARK: - 启动时

    /// App 启动时调用：首次启动询问是否自动检查；已开启时每次启动都检查
    func launchCheck() {
        cleanUpOldFiles()
        guard Self.repository != nil else { return }
        if Self.shouldAskAutoCheck(storedValue: defaults.object(forKey: Self.autoCheckKey),
                                   hasRepository: Self.repository != nil) {
            let a = NSAlert()
            a.messageText = String(localized: "是否自动检查更新？")
            a.informativeText = String(localized: "DropMD 将在每次启动时向 GitHub 查询是否有新版本，不会发送文件或个人信息。此设置可随时在“设置”中更改。")
            a.addButton(withTitle: String(localized: "自动检查"))
            a.addButton(withTitle: String(localized: "不检查"))
            autoCheck = a.runModal() == .alertFirstButtonReturn
        }
        guard autoCheck else { return }
        Task {
            await check()
            if state == .available, let latest {
                notifyAvailable(latest)
            }
        }
    }

    private func notifyAvailable(_ release: ReleaseInfo) {
        let a = NSAlert()
        a.messageText = String(localized: "DropMD 有新版本：\(release.version?.description ?? release.tagName)")
        a.informativeText = String(localized: "当前版本：\(Self.currentVersionText)")
        a.addButton(withTitle: String(localized: "查看"))
        a.addButton(withTitle: String(localized: "以后再说"))
        if a.runModal() == .alertFirstButtonReturn {
            NotificationCenter.default.post(name: .showUpdates, object: nil)
        }
    }

    // MARK: - 检查

    func check() async {
        guard let repo = Self.repository else {
            state = .failed(String(localized: "此版本没有配置更新来源。"))
            return
        }
        guard state != .checking && state != .downloading && state != .installing && state != .readyToRestart else { return }
        state = .checking
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=100")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            authorize(&request)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard http.statusCode == 200 else {
                throw UpdateError.http(http.statusCode)
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let releases = try decoder.decode([ReleaseInfo].self, from: data)
            let newest = ReleaseInfo.newest(releases, includeBeta: includeBeta)
            lastChecked = Date()
            defaults.set(lastChecked, forKey: "lastUpdateCheck")
            latest = newest
            if let newest, let v = newest.version, let current = Self.currentVersion, current < v {
                state = .available
            } else {
                state = .upToDate
            }
        } catch {
            state = .failed(Self.describe(error))
        }
    }

    // MARK: - 下载

    /// 下载安装包，校验 SHA-256 后准备好新版本，用户点击“重新启动”后替换。
    /// App 所在位置不能写入时（如没有权限），改为打开安装包，由用户拖到“应用程序”。
    func downloadLatest() {
        guard state != .downloading && state != .installing && state != .readyToRestart else { return }
        // 能自动替换时下载 zip；只能手动安装（或发布里没有 zip）时下载 dmg
        let staged = latest?.zip != nil ? Self.stagingURL : nil
        guard let release = latest, let package = (staged != nil ? release.zip : nil) ?? release.dmg else {
            if let url = latest?.htmlUrl { NSWorkspace.shared.open(url) }
            return
        }
        state = .downloading
        progress = 0
        downloadTask = Task {
            do {
                // 没有校验文件就不装：宁可不更新，也不装没核对过的安装包。
                // 先取校验文件（很小）：取不到就不用白下几百 MB 的安装包
                guard let checksum = release.checksum(for: package) else { throw UpdateError.checksum }
                let expected = try await fetchChecksum(checksum)
                let file = try await download(package)
                let actual = try await Task.detached { try ModelDownloader.sha256(of: file) }.value
                guard expected == actual else {
                    try? FileManager.default.removeItem(at: file)
                    throw UpdateError.checksum
                }
                try Task.checkCancellation()
                var reason = String(localized: "DropMD 所在的位置不能写入，无法自动替换。")
                if let staged {
                    state = .installing
                    stopReplaceScript()   // 旧的替换脚本还在等：别让它拿到复制了一半的新版本，或超时时删掉它
                    let expected = release.version?.description
                    do {
                        try await Task.detached {
                            try AppUpdateInstaller.stage(package: file, to: staged, bundleID: Bundle.main.bundleIdentifier, version: expected)
                        }.value
                        try? FileManager.default.removeItem(at: file)
                        state = .readyToRestart
                        return
                    } catch AppUpdateInstaller.InstallError.badPackage {
                        // 安装包里的标识或版本不对：不是这个 App 的正确版本，不交给用户安装
                        try? FileManager.default.removeItem(at: file)
                        state = .failed(String(localized: "安装包里的版本或标识与预期不符，无法自动替换。"))
                        return
                    } catch {
                        // 其他原因（如磁盘满了、解压失败）自动准备失败时退回手动安装，并告诉用户原因
                        reason = error is AppUpdateInstaller.InstallError
                            ? String(localized: "安装包解压失败，无法自动替换。")
                            : String(localized: "无法自动替换：\(error.localizedDescription)")
                    }
                }
                let target = try moveToDownloads(file, name: package.name)
                state = .downloaded(target, reason)
                NSWorkspace.shared.open(target)
            } catch {
                // 取消下载时系统抛的是 URLError.cancelled，不是 CancellationError
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    state = .available
                } else {
                    state = .failed(Self.describe(error))
                }
            }
        }
    }

    // MARK: - 替换并重启

    /// 正在运行的 App
    private static var appURL: URL { Bundle.main.bundleURL }

    /// 新版本先放在 App 旁边（同一磁盘，替换时只需改名）；不能写入时返回 nil
    private static var stagingURL: URL? {
        let app = appURL
        let dir = app.deletingLastPathComponent()
        // 从“下载”等位置直接打开时，系统会把 App 放在临时的只读位置，不能替换
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: dir.path),
              FileManager.default.isWritableFile(atPath: app.path) else { return nil }
        return dir.appendingPathComponent(".DropMD-update.app")
    }

    /// 退出 DropMD，用新版本替换旧版本后重新打开。
    /// 有未保存的文档时，系统会先询问是否保存；用户取消退出则不替换。
    func restartToUpdate() {
        guard let staged = Self.stagingURL, FileManager.default.fileExists(atPath: staged.path) else {
            state = .failed(String(localized: "新版本文件不见了，请重新下载。"))
            return
        }
        // 替换脚本同时只能有一个：取消退出后再点“重新启动”，先停掉上一个再重新拉起（上一个可能快到 2 分钟要放弃了）。
        // 本 App 还没退出时它只在等待，停掉不会留下半换的 App
        stopReplaceScript()
        do {
            replaceProcess = try AppUpdateInstaller.replaceAfterExit(pid: ProcessInfo.processInfo.processIdentifier,
                                                                     app: Self.appURL, staged: staged, relaunch: true)
        } catch {
            state = .failed(String(localized: "无法启动更新：\(error.localizedDescription)"))
            return
        }
        NSApp.terminate(nil)
    }

    private func stopReplaceScript() {
        if let p = replaceProcess, p.isRunning { p.terminate(); p.waitUntilExit() }
        replaceProcess = nil
    }

    /// 只清理更新器的暂存内容；放到「下载」让用户手动安装的文件不再清理。
    func cleanUpOldFiles() {
        let fm = FileManager.default
        if let staged = Self.stagingURL { try? fm.removeItem(at: staged) }
        let temp = fm.temporaryDirectory
        for item in (try? fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent.hasPrefix("DropMD-update-") || item.lastPathComponent.contains("-DropMD-macOS-") {
            try? fm.removeItem(at: item)
        }
    }

    private func moveToDownloads(_ file: URL, name: String) throws -> URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let target = uniqueURL(downloads.appendingPathComponent(name))
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
    }

    private func download(_ asset: ReleaseInfo.Asset) async throws -> URL {
        let capture = TaskCapture()
        // 定时读取下载进度（下载本身由系统在后台进行，不占用主线程）
        let ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let t = capture.task { self?.progress = t.progress.fractionCompleted }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { ticker.cancel() }
        let (temp, response) = try await URLSession.shared.download(for: assetRequest(asset), delegate: capture)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temp)
            throw UpdateError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(asset.name)")
        try FileManager.default.moveItem(at: temp, to: target)
        progress = 1
        return target
    }

    /// 给发往 GitHub 的请求加上版本信息（GitHub 要求有 User-Agent）
    private func authorize(_ request: inout URLRequest) {
        request.setValue("DropMD/\(Self.currentVersionText)", forHTTPHeaderField: "User-Agent")
    }

    private func assetRequest(_ asset: ReleaseInfo.Asset) -> URLRequest {
        var request = URLRequest(url: asset.url)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        authorize(&request)
        return request
    }

    private func fetchChecksum(_ asset: ReleaseInfo.Asset) async throws -> String {
        let (data, response) = try await URLSession.shared.data(for: assetRequest(asset))
        // 服务器出错时返回的是一页错误说明，不是校验值：按服务器错误报，不说“安装包校验失败”
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let text = String(decoding: data, as: UTF8.self)
        guard let hex = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init),
              hex.count == 64 else { throw UpdateError.checksum }
        return hex.lowercased()
    }

    private func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    // MARK: - 错误

    enum UpdateError: Error {
        case http(Int)
        case checksum
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? UpdateError {
            switch e {
            case .http(403), .http(429): return String(localized: "GitHub 暂时拒绝了访问，请稍后再试。")
            case .http(404): return String(localized: "找不到发布页面。")
            case .http(let code): return String(localized: "服务器返回错误（\(code)）。")
            case .checksum: return String(localized: "安装包校验失败，请重新下载。")
            }
        }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet: return String(localized: "没有连接到互联网。")
            case .timedOut: return String(localized: "连接超时。")
            case .cannotFindHost, .dnsLookupFailed: return String(localized: "无法解析服务器地址。")
            case .cannotConnectToHost: return String(localized: "无法连接到服务器。")
            default: return e.localizedDescription
            }
        }
        if error is DecodingError { return String(localized: "无法读取版本信息。") }
        return error.localizedDescription
    }
}

/// 取得 URLSession 创建的下载任务，用来读取进度
private final class TaskCapture: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    var task: URLSessionTask?

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        self.task = task
    }
}

extension Notification.Name {
    static let showUpdates = Notification.Name("DropMD.showUpdates")
}
