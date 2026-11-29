import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 支持把 App 直接拖到程序坞图标 / 用「打开方式」打开
    func application(_ application: NSApplication, open urls: [URL]) {
        let apps = urls.filter { $0.pathExtension.lowercased() == "app" }
        guard !apps.isEmpty else { return }
        DispatchQueue.main.async {
            DuplicatorViewModel.shared.start(apps)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

struct DuplicatorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("四叶草 App 双开器") {
            ContentView()
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

@main
enum EntryPoint {
    static func main() {
        let args = CommandLine.arguments
        // 命令行模式：便于自动化测试与批量生成
        if let flagIndex = args.firstIndex(of: "--duplicate") {
            runCLI(args: args, pathIndex: flagIndex + 1)
        } else {
            DuplicatorApp.main()
        }
    }

    private static func runCLI(args: [String], pathIndex: Int) {
        guard pathIndex < args.count else {
            FileHandle.standardError.write("用法: AppDuplicator --duplicate /path/to/App.app\n".data(using: .utf8)!)
            exit(2)
        }
        let path = (args[pathIndex] as NSString).expandingTildeInPath
        do {
            let result = try AppDuplicator.shared.duplicate(appURL: URL(fileURLWithPath: path))
            print("OK \(result.appName)")
            print(result.url.path)
        } catch {
            FileHandle.standardError.write(("FAIL \(error.localizedDescription)\n").data(using: .utf8)!)
            exit(1)
        }
    }
}
