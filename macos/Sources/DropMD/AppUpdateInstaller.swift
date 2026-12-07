import Foundation

/// 安装新版本：从 .zip 安装包中取出新 App，等旧 App 退出后替换并重新打开。
/// 只依赖 Foundation，可单独测试（tools/test_update.sh）。
enum AppUpdateInstaller {
    enum InstallError: Error {
        case badPackage      // 包里没有 App，或标识、版本不对
        case extractFailed   // 解压、复制失败（如磁盘满了）
    }

    /// 从 .zip 安装包解压出 .app 复制到 staged（访达里不会出现任何东西），检查是同一个 App 且版本正确。
    static func stage(package: URL, to staged: URL, bundleID: String?, version: String?) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("DropMD-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try? fm.removeItem(at: staged)
        try run("/usr/bin/ditto", ["-x", "-k", package.path, work.path])
        do { try copyApp(from: work, to: staged) } catch {
            try? fm.removeItem(at: staged)   // 复制到一半失败（如磁盘满）：不留下半个 App
            throw error
        }
        let info = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))
        let id = info?["CFBundleIdentifier"] as? String
        let v = info?["CFBundleShortVersionString"] as? String
        guard id != nil, id == bundleID, version == nil || v == version else {
            try? fm.removeItem(at: staged)
            throw InstallError.badPackage
        }
    }

    private static func copyApp(from dir: URL, to staged: URL) throws {
        let items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        guard let source = items.first(where: { $0.pathExtension == "app" }) else { throw InstallError.badPackage }
        try run("/usr/bin/ditto", [source.path, staged.path])
    }

    /// 启动一个后台脚本：等进程 pid 退出后，用 staged 替换 app，再重新打开。
    /// 2 分钟内没退出（如用户取消了退出）就放弃这次更新：删掉 staged，不替换。
    /// 替换失败时恢复旧版本。
    @discardableResult
    static func replaceAfterExit(pid: Int32, app: URL, staged: URL, relaunch: Bool) throws -> Process {
        let script = """
        pid="$1"; app="$2"; new="$3"; relaunch="$4"; n=0
        while kill -0 "$pid" 2>/dev/null; do
          if [ "$n" -ge 240 ]; then rm -rf "$new"; exit 0; fi
          sleep 0.5; n=$((n+1))
        done
        [ -d "$new" ] || exit 0
        rm -rf "$app.old"
        if mv "$app" "$app.old" && mv "$new" "$app"; then
          rm -rf "$app.old"
          if [ "$relaunch" = 1 ]; then open "$app"; fi
        else
          [ -d "$app" ] || mv "$app.old" "$app"
          rm -rf "$new"
        fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", String(pid), app.path, staged.path, relaunch ? "1" : "0"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return p
    }

    private static func run(_ path: String, _ args: [String]) throws {
        guard Engine.runCommand(path, args) else { throw InstallError.extractFailed }
    }
}
