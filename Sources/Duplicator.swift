import Foundation

/// 一个新生成的副本
struct DuplicateResult: Identifiable {
    let id = UUID()
    let appName: String
    let url: URL
    let bundleIdentifier: String
}

enum DuplicatorError: LocalizedError {
    case notAnApp(String)
    case invalidBundle(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .notAnApp(let name):
            return "「\(name)」不是有效的 .app 应用程序。"
        case .invalidBundle(let name):
            return "无法读取「\(name)」的 Info.plist，可能不是标准的 macOS 应用。"
        case .commandFailed(let message):
            return message
        }
    }
}

/// 复制 App、修改 Bundle ID / 显示名称、重新做 ad-hoc 签名
final class AppDuplicator {
    static let shared = AppDuplicator()

    private let fm = FileManager.default

    /// 副本统一放在「应用程序/四叶草多开」；/Applications 不可写时退回 ~/Applications/四叶草多开
    var outputDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["SYCDC_OUTPUT"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let root = fm.isWritableFile(atPath: systemApplications.path)
            ? systemApplications
            : fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        return root.appendingPathComponent("四叶草多开", isDirectory: true)
    }

    func duplicate(appURL: URL, progress: ((String) -> Void)? = nil) throws -> DuplicateResult {
        let source = appURL.standardizedFileURL
        guard source.pathExtension.lowercased() == "app" else {
            throw DuplicatorError.notAnApp(source.lastPathComponent)
        }

        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DuplicatorError.notAnApp(source.lastPathComponent)
        }

        let sourceInfoPlist = source.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: sourceInfoPlist),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let originalIdentifier = plist["CFBundleIdentifier"] as? String,
              !originalIdentifier.isEmpty else {
            throw DuplicatorError.invalidBundle(source.lastPathComponent)
        }

        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let baseName = Self.displayBaseName(for: source)
        let (newName, index) = nextAvailableName(base: baseName)
        progress?(newName)

        let destination = outputDirectory.appendingPathComponent(newName + ".app")
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }

        // 腾讯系 Electron 应用（QQ、CodeBuddy 等）启动时会校验签名 Team ID，
        // 改动签名后会被自身终止。改为生成启动器：不改原 App，用独立 user-data-dir 启动新实例。
        if requiresLauncher(identifier: originalIdentifier, appURL: source) {
            return try makeLauncherCopy(
                source: source,
                sourceInfo: plist,
                originalIdentifier: originalIdentifier,
                baseName: baseName,
                newName: newName,
                index: index,
                destination: destination
            )
        }

        // ditto 会保留符号链接、权限和资源分支，比 cp -R 更适合复制 .app
        try run("/usr/bin/ditto", [source.path, destination.path])

        // 清掉隔离属性等扩展属性，避免 Gatekeeper 弹窗
        _ = try? run("/usr/bin/xattr", ["-cr", destination.path])

        let destinationInfoPlist = destination.appendingPathComponent("Contents/Info.plist")
        let newIdentifier = Self.makeIdentifier(from: originalIdentifier, index: index)
        try setPlistValue(at: destinationInfoPlist, key: "CFBundleIdentifier", value: newIdentifier)
        try setPlistValue(at: destinationInfoPlist, key: "CFBundleName", value: newName)
        try setPlistValue(at: destinationInfoPlist, key: "CFBundleDisplayName", value: newName)
        updateLocalizedDisplayNames(in: destination, name: newName)

        do {
            // 只做 ad-hoc 签名并重新密封资源；不保留原签名权限，避免 Team ID 校验失败
            try run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", destination.path])
            try run("/usr/bin/codesign", ["--verify", "--deep", destination.path])
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }

        return DuplicateResult(appName: newName, url: destination, bundleIdentifier: newIdentifier)
    }

    // MARK: - 启动器模式（自校验的腾讯 Electron 应用）

    /// 腾讯系 Electron 应用的 Team ID，改动签名后会触发自身校验并崩溃
    private static let tencentTeamIdentifier = "FN2V63AD2J"

    private func requiresLauncher(identifier: String, appURL: URL) -> Bool {
        if identifier == "com.tencent.qq" || identifier.hasPrefix("com.tencent.qq.") {
            return true
        }
        return isElectronApp(appURL) && teamIdentifier(of: appURL) == Self.tencentTeamIdentifier
    }

    private func isElectronApp(_ appURL: URL) -> Bool {
        let frameworks = appURL.appendingPathComponent("Contents/Frameworks")
        let markers = [
            "Electron Framework.framework",
            "QQNT.framework",
            "CodeBuddy CN Helper.app"
        ]
        return markers.contains { fm.fileExists(atPath: frameworks.appendingPathComponent($0).path) }
    }

    private func teamIdentifier(of appURL: URL) -> String? {
        guard let output = try? run("/usr/bin/codesign", ["-dv", "--verbose=2", appURL.path]) else {
            return nil
        }
        for line in output.split(separator: "\n") where line.hasPrefix("TeamIdentifier=") {
            let value = line.replacingOccurrences(of: "TeamIdentifier=", with: "")
            return value.isEmpty || value == "not set" ? nil : value
        }
        return nil
    }

    private func isSandboxed(_ appURL: URL) -> Bool {
        guard let output = try? run("/usr/bin/codesign", ["-d", "--entitlements", ":-", appURL.path]) else {
            return false
        }
        return output.contains("com.apple.security.app-sandbox")
    }

    private func makeLauncherCopy(
        source: URL,
        sourceInfo: [String: Any],
        originalIdentifier: String,
        baseName: String,
        newName: String,
        index: Int,
        destination: URL
    ) throws -> DuplicateResult {
        let contents = destination.appendingPathComponent("Contents")
        let macos = contents.appendingPathComponent("MacOS")
        let resources = contents.appendingPathComponent("Resources")
        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)

        guard let bundledLauncher = Bundle.main.url(forResource: "Launcher", withExtension: nil) else {
            throw DuplicatorError.commandFailed("应用内缺少启动器组件，请重新编译双开器。")
        }
        let launcherExecutable = macos.appendingPathComponent("Launcher")
        try fm.copyItem(at: bundledLauncher, to: launcherExecutable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherExecutable.path)

        let newIdentifier = Self.makeIdentifier(from: originalIdentifier, index: index)

        var info: [String: Any] = [
            "CFBundleExecutable": "Launcher",
            "CFBundleIdentifier": newIdentifier,
            "CFBundleName": newName,
            "CFBundleDisplayName": newName,
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleShortVersionString": sourceInfo["CFBundleShortVersionString"] as? String ?? "1.0",
            "CFBundleVersion": sourceInfo["CFBundleVersion"] as? String ?? "1",
            "LSMinimumSystemVersion": "12.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
            "SiyecaoTargetBundleID": originalIdentifier,
            "SiyecaoTargetPath": source.path,
            "SiyecaoUserDataDir": launcherUserDataDirectory(
                baseName: baseName,
                identifier: originalIdentifier,
                sandboxed: isSandboxed(source),
                index: index
            ).path
        ]

        // 沿用原 App 图标
        var iconCandidates: [String] = []
        if let iconFile = sourceInfo["CFBundleIconFile"] as? String, !iconFile.isEmpty {
            iconCandidates.append(iconFile.hasSuffix(".icns") ? iconFile : iconFile + ".icns")
        }
        iconCandidates.append(contentsOf: ["icon.icns", "AppIcon.icns"])

        let sourceResources = source.appendingPathComponent("Contents/Resources")
        for iconName in iconCandidates {
            let sourceIcon = sourceResources.appendingPathComponent(iconName)
            guard fm.fileExists(atPath: sourceIcon.path) else { continue }
            try? fm.copyItem(at: sourceIcon, to: resources.appendingPathComponent("AppIcon.icns"))
            info["CFBundleIconFile"] = "AppIcon"
            break
        }

        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        try Data("APPL????".utf8).write(to: contents.appendingPathComponent("PkgInfo"))

        do {
            try run("/usr/bin/xattr", ["-cr", destination.path])
            try run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", destination.path])
            try run("/usr/bin/codesign", ["--verify", "--deep", destination.path])
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }

        return DuplicateResult(appName: newName, url: destination, bundleIdentifier: newIdentifier)
    }

    /// 新实例使用独立数据目录；沙盒应用必须放在自己的容器内才有写权限
    private func launcherUserDataDirectory(baseName: String, identifier: String, sandboxed: Bool, index: Int) -> URL {
        let folder = String(format: "%@.syc%02d", baseName.replacingOccurrences(of: "/", with: "-"), index)
        if sandboxed {
            return fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Containers/\(identifier)/Data/Library/Application Support", isDirectory: true)
                .appendingPathComponent(folder, isDirectory: true)
        }
        return fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
    }

    // MARK: - 命名

    /// 取 App 的显示名称，优先本地化名称，例如 WeChat.app -> 微信
    static func displayBaseName(for appURL: URL) -> String {
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let infoPlist = (try? Data(contentsOf: infoPlistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]

        var name = localizedDisplayName(in: appURL) ?? ""
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = (infoPlist["CFBundleDisplayName"] as? String) ?? ""
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = FileManager.default.displayName(atPath: appURL.path)
            if name.lowercased().hasSuffix(".app") {
                name = String(name.dropLast(4))
            }
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = (infoPlist["CFBundleName"] as? String) ?? appURL.deletingPathExtension().lastPathComponent
        }

        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = CharacterSet(charactersIn: "/:")
        name = String(name.unicodeScalars.map { invalid.contains($0) ? "-" : Character($0) })
        return name
    }

    /// 按系统首选语言查找 InfoPlist.strings 中的本地化显示名称
    private static func localizedDisplayName(in appURL: URL) -> String? {
        let resources = appURL.appendingPathComponent("Contents/Resources")
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: resources.path) else {
            return nil
        }
        let lprojNames = entries.filter { $0.hasSuffix(".lproj") }

        for language in Locale.preferredLanguages {
            for candidate in languageCandidates(for: language) {
                guard let dir = lprojNames.first(where: {
                    $0.caseInsensitiveCompare(candidate + ".lproj") == .orderedSame
                }) else { continue }

                let strings = resources.appendingPathComponent(dir).appendingPathComponent("InfoPlist.strings")
                guard let data = try? Data(contentsOf: strings),
                      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                    continue
                }
                for key in ["CFBundleDisplayName", "CFBundleName"] {
                    if let value = dict[key] as? String,
                       !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return value
                    }
                }
            }
        }
        return nil
    }

    /// zh-Hans-CN -> [zh-Hans-CN, zh-Hans, zh]
    private static func languageCandidates(for language: String) -> [String] {
        var parts = language.split(separator: "-").map(String.init)
        var candidates: [String] = []
        while !parts.isEmpty {
            candidates.append(parts.joined(separator: "-"))
            parts.removeLast()
        }
        return candidates
    }

    /// 生成 微信01、微信02 … 的编号名称
    private func nextAvailableName(base: String) -> (String, Int) {
        var maxIndex = 0
        if let entries = try? fm.contentsOfDirectory(atPath: outputDirectory.path) {
            for entry in entries where entry.hasSuffix(".app") {
                let stem = String(entry.dropLast(4))
                guard stem.hasPrefix(base) else { continue }
                let suffix = stem.dropFirst(base.count)
                if suffix.count >= 2, suffix.allSatisfy({ $0.isNumber }), let number = Int(suffix) {
                    maxIndex = max(maxIndex, number)
                }
            }
        }

        var index = maxIndex + 1
        while true {
            let name = String(format: "%@%02d", base, index)
            let candidate = outputDirectory.appendingPathComponent(name + ".app")
            if !fm.fileExists(atPath: candidate.path) {
                return (name, index)
            }
            index += 1
        }
    }

    /// 原 Bundle ID 加上 .sycNN 后缀，保证系统里是独立应用
    static func makeIdentifier(from original: String, index: Int) -> String {
        var base = original
        if let range = base.range(of: "\\.syc[0-9]+$", options: .regularExpression) {
            base.removeSubrange(range)
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
        let sanitized = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        return (sanitized.isEmpty ? "com.siyecao.app" : sanitized) + String(format: ".syc%02d", index)
    }

    // MARK: - Info.plist

    private func setPlistValue(at plist: URL, key: String, value: String) throws {
        do {
            try run("/usr/libexec/PlistBuddy", ["-c", "Set :\(key) \(value)", plist.path])
        } catch {
            try run("/usr/libexec/PlistBuddy", ["-c", "Add :\(key) string \(value)", plist.path])
        }
    }

    /// 同步修改各语言资源里的显示名，保证程序坞、菜单栏显示 微信01 而不是 微信
    private func updateLocalizedDisplayNames(in appURL: URL, name: String) {
        let resources = appURL.appendingPathComponent("Contents/Resources")
        guard let entries = try? fm.contentsOfDirectory(atPath: resources.path) else { return }

        for entry in entries where entry.hasSuffix(".lproj") {
            let strings = resources.appendingPathComponent(entry).appendingPathComponent("InfoPlist.strings")
            guard fm.fileExists(atPath: strings.path) else { continue }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                guard (try? run("/usr/libexec/PlistBuddy", ["-c", "Print :\(key)", strings.path])) != nil else {
                    continue
                }
                try? setPlistValue(at: strings, key: key, value: name)
            }
        }
    }

    // MARK: - 命令

    @discardableResult
    private func run(_ launchPath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            throw DuplicatorError.commandFailed("无法执行 \(launchPath)：\(error.localizedDescription)")
        }

        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard process.terminationStatus == 0 else {
            throw DuplicatorError.commandFailed(
                "\(URL(fileURLWithPath: launchPath).lastPathComponent) 执行失败：\(output.isEmpty ? "退出码 \(process.terminationStatus)" : output)"
            )
        }
        return output
    }
}
