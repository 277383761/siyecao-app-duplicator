import AppKit

// 通用启动器：读取本 App 的 Info.plist 配置，启动原 App 的一个新实例
// 用于 QQ 这类改动签名后会自校验崩溃的应用（不改动原 App）

let info = Bundle.main.infoDictionary ?? [:]

func fail(_ message: String) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "无法启动"
    alert.informativeText = message
    alert.addButton(withTitle: "好")
    alert.runModal()
    exit(1)
}

guard let userDataDir = info["SiyecaoUserDataDir"] as? String, !userDataDir.isEmpty else {
    fail("启动器配置缺少数据目录。请重新生成副本。")
}

var targetURL: URL?
if let path = info["SiyecaoTargetPath"] as? String {
    let candidate = URL(fileURLWithPath: path)
    if FileManager.default.fileExists(atPath: candidate.path) {
        targetURL = candidate
    }
}
if targetURL == nil, let bundleID = info["SiyecaoTargetBundleID"] as? String {
    targetURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
}
guard let appURL = targetURL else {
    fail("找不到原 App，可能已被移动或删除。请重新生成副本。")
}

try? FileManager.default.createDirectory(atPath: userDataDir, withIntermediateDirectories: true)

// 已有同一数据目录的实例在运行：直接切到该窗口，避免重复堆出新的 App
if let existingPID = existingInstancePID(appPath: appURL.path, userDataDir: userDataDir) {
    if let running = NSRunningApplication(processIdentifier: existingPID) {
        running.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }
    exit(0)
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
process.arguments = ["-n", appURL.path, "--args", "--user-data-dir=\(userDataDir)"]

do {
    try process.run()
    process.waitUntilExit()
} catch {
    fail("启动失败：\(error.localizedDescription)")
}

exit(process.terminationStatus == 0 ? 0 : 1)

/// 查找使用同一数据目录、且属于目标 App 主可执行文件进程
func existingInstancePID(appPath: String, userDataDir: String) -> pid_t? {
    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    pgrep.arguments = ["-f", "--user-data-dir=\(userDataDir)"]
    let pipe = Pipe()
    pgrep.standardOutput = pipe
    pgrep.standardError = FileHandle.nullDevice
    guard (try? pgrep.run()) != nil else { return nil }
    pgrep.waitUntilExit()

    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let executablePrefix = appPath + "/Contents/MacOS/"

    for line in output.split(separator: "\n") {
        guard let pidValue = Int32(line.trimmingCharacters(in: .whitespaces)) else { continue }
        let pid: pid_t = pidValue

        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-p", "\(pid)", "-o", "command="]
        let commandPipe = Pipe()
        ps.standardOutput = commandPipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { continue }
        ps.waitUntilExit()

        let command = String(data: commandPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if command.contains(executablePrefix) {
            return pid
        }
    }
    return nil
}
