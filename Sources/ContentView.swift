import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 已生成的一个副本
struct CloneItem: Identifiable {
    let id: String
    let url: URL
    let name: String
    let baseName: String
    let indexLabel: String
    let bundleIdentifier: String
    let isLauncher: Bool
    let userDataDir: String?
}

/// 界面交互状态（不使用 @State，兼容命令行工具链编译）
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var hoveredID: String?
    @Published var pendingDelete: CloneItem?
    private init() {}
}

final class DuplicatorViewModel: ObservableObject {
    static let shared = DuplicatorViewModel()

    @Published var isBusy = false
    @Published var statusText = ""
    @Published var clones: [CloneItem] = []
    @Published var runningIDs: Set<String> = []
    @Published var errorMessage: String?
    @Published var isTargeted = false
    @Published var query = ""

    private var timer: Timer?

    private init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refreshRunning()
        }
    }

    var outputPath: String {
        AppDuplicator.shared.outputDirectory.path
    }

    // MARK: - 拖入 / 生成

    func handleDrop(providers: [NSItemProvider]) {
        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [URL] = []

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                var resolved: URL?
                if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolved = url
                }
                if let url = resolved {
                    lock.lock()
                    collected.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            var seen = Set<String>()
            let appURLs = collected
                .map { $0.standardizedFileURL }
                .filter { $0.pathExtension.lowercased() == "app" }
                .filter { seen.insert($0.path).inserted }

            guard !appURLs.isEmpty else {
                self.errorMessage = "请拖入 .app 应用程序（例如微信、QQ）。"
                return
            }
            self.start(appURLs)
        }
    }

    func chooseApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = "生成副本"
        if panel.runModal() == .OK {
            start(panel.urls)
        }
    }

    func start(_ urls: [URL]) {
        guard !isBusy else { return }

        isBusy = true
        errorMessage = nil
        statusText = "正在准备…"

        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?

            for url in urls {
                do {
                    _ = try AppDuplicator.shared.duplicate(appURL: url) { name in
                        DispatchQueue.main.async {
                            self.statusText = "正在生成 \(name)…"
                        }
                    }
                } catch {
                    failure = error.localizedDescription
                    break
                }
            }

            DispatchQueue.main.async {
                self.isBusy = false
                self.statusText = ""
                self.refresh()
                if let failure {
                    self.errorMessage = failure
                }
            }
        }
    }

    // MARK: - 副本列表

    func refresh() {
        migrateLegacyClones()

        var items: [CloneItem] = []
        var seenPaths = Set<String>()
        var seenDirectories = Set<String>()

        let homeApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)

        let directories = [
            AppDuplicator.shared.outputDirectory,
            systemApplications,
            homeApplications
        ].filter { seenDirectories.insert($0.path).inserted }

        for directory in directories {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { continue }

            for url in entries where url.pathExtension.lowercased() == "app" {
                guard seenPaths.insert(url.path).inserted else { continue }
                guard let info = Self.infoPlist(of: url),
                      let identifier = info["CFBundleIdentifier"] as? String,
                      identifier.range(of: "\\.syc[0-9]+$", options: .regularExpression) != nil else {
                    continue
                }

                let displayName = (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let (baseName, indexLabel) = Self.splitName(displayName)

                items.append(CloneItem(
                    id: url.path,
                    url: url,
                    name: displayName,
                    baseName: baseName,
                    indexLabel: indexLabel,
                    bundleIdentifier: identifier,
                    isLauncher: info["SiyecaoTargetBundleID"] != nil,
                    userDataDir: info["SiyecaoUserDataDir"] as? String
                ))
            }
        }

        clones = items.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        refreshRunning()
    }

    /// 把旧版本散落在 /Applications、~/Applications 根目录的副本收进统一文件夹
    private func migrateLegacyClones() {
        let target = AppDuplicator.shared.outputDirectory
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        let homeApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        let systemApplications = URL(fileURLWithPath: "/Applications", isDirectory: true)

        for source in [systemApplications, homeApplications] where source.path != target.path {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: source,
                includingPropertiesForKeys: nil
            ) else { continue }

            for url in entries where url.pathExtension.lowercased() == "app" && Self.isOurClone(url) {
                let destination = target.appendingPathComponent(url.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
                try? FileManager.default.moveItem(at: url, to: destination)
            }
        }
    }

    private static func isOurClone(_ url: URL) -> Bool {
        guard let info = infoPlist(of: url),
              let identifier = info["CFBundleIdentifier"] as? String else { return false }
        return identifier.range(of: "\\.syc[0-9]+$", options: .regularExpression) != nil
    }

    func refreshRunning() {
        let snapshot = clones
        let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })

        DispatchQueue.global(qos: .utility).async {
            let processList = Self.processCommandList()
            let running = Set(snapshot.filter { clone in
                if clone.isLauncher, let directory = clone.userDataDir, !directory.isEmpty {
                    return processList.contains("--user-data-dir=\(directory)")
                }
                return runningBundleIDs.contains(clone.bundleIdentifier)
            }.map { $0.id })

            DispatchQueue.main.async {
                self.runningIDs = running
            }
        }
    }

    // MARK: - 操作

    func open(_ item: CloneItem) {
        NSWorkspace.shared.open(item.url)
    }

    func reveal(_ item: CloneItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func delete(_ item: CloneItem) {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            refresh()
        } catch {
            errorMessage = "无法删除「\(item.name)」：\(error.localizedDescription)"
        }
    }

    func revealOutputDirectory() {
        let directory = AppDuplicator.shared.outputDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    // MARK: - 工具

    private static func infoPlist(of appURL: URL) -> [String: Any]? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private static func splitName(_ name: String) -> (String, String) {
        guard let range = name.range(of: "\\d{2,}$", options: .regularExpression) else {
            return (name, "")
        }
        let base = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? name : base, String(name[range]))
    }

    private static func processCommandList() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - 界面

struct ContentView: View {
    @ObservedObject private var vm = DuplicatorViewModel.shared
    @ObservedObject private var ui = UIState.shared

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    private var visibleClones: [CloneItem] {
        guard !vm.query.isEmpty else { return vm.clones }
        return vm.clones.filter {
            $0.name.localizedCaseInsensitiveContains(vm.query)
                || $0.baseName.localizedCaseInsensitiveContains(vm.query)
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            background
            VStack(spacing: 0) {
                header
                content
            }
            .padding(.top, 12)
            dropArea
        }
        .frame(minWidth: 920, minHeight: 640)
        .frame(idealWidth: 1080, idealHeight: 720)
        .preferredColorScheme(.dark)
        .onAppear {
            vm.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            vm.refresh()
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $vm.isTargeted) { providers in
            vm.handleDrop(providers: providers)
            return true
        }
        .alert(
            "操作失败",
            isPresented: Binding(
                get: { vm.errorMessage != nil },
                set: { if !$0 { vm.errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .confirmationDialog(
            "删除副本？",
            isPresented: Binding(
                get: { ui.pendingDelete != nil },
                set: { if !$0 { ui.pendingDelete = nil } }
            ),
            presenting: ui.pendingDelete
        ) { item in
            Button("移到废纸篓", role: .destructive) {
                vm.delete(item)
                ui.pendingDelete = nil
            }
            Button("取消", role: .cancel) { ui.pendingDelete = nil }
        } message: { item in
            Text("将删除「\(item.name)」，原 App 不受影响。")
        }
    }

    // MARK: - 背景

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.07, blue: 0.11),
                    Color(red: 0.10, green: 0.09, blue: 0.16),
                    Color(red: 0.05, green: 0.05, blue: 0.08)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(Color(red: 0.23, green: 0.42, blue: 1.0).opacity(0.30))
                .frame(width: 520, height: 520)
                .blur(radius: 120)
                .offset(x: -380, y: -240)

            Circle()
                .fill(Color(red: 0.79, green: 0.29, blue: 1.0).opacity(0.22))
                .frame(width: 440, height: 440)
                .blur(radius: 120)
                .offset(x: 420, y: -200)

            Circle()
                .fill(Color(red: 0.12, green: 0.83, blue: 0.69).opacity(0.18))
                .frame(width: 480, height: 480)
                .blur(radius: 130)
                .offset(x: 380, y: 360)
        }
        .ignoresSafeArea()
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text("四叶草双开器")
                    .font(.system(size: 15, weight: .bold))
                Text("v\(version) · 副本存放在「应用程序/四叶草多开」")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                Circle()
                    .fill(Color(red: 0.48, green: 0.84, blue: 0.49))
                    .frame(width: 6, height: 6)
                Text("\(vm.runningIDs.count) 个运行中 · \(vm.clones.count) 个副本")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(Color.white.opacity(0.05))
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))

            searchField

            Button {
                vm.revealOutputDirectory()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("打开副本文件夹（应用程序/四叶草多开）")

            Button {
                vm.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("刷新副本列表")
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 12)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("搜索副本", text: $vm.query)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !vm.query.isEmpty {
                Button {
                    vm.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 190, height: 30)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
    }

    // MARK: - 主体

    @ViewBuilder
    private var content: some View {
        if vm.clones.isEmpty {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("我的副本")
                        .font(.system(size: 19, weight: .bold))
                    Text("点图标直接启动，悬停可打开、定位或删除")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 28)

                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 110, maximum: 130), spacing: 14)],
                        spacing: 20
                    ) {
                        ForEach(visibleClones) { item in
                            tile(item)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 120)
                }

                if visibleClones.isEmpty {
                    Text("没有匹配「\(vm.query)」的副本")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, -60)
                }
            }
            .padding(.top, 4)
        }
    }

    private func tile(_ item: CloneItem) -> some View {
        let isHovered = ui.hoveredID == item.id
        let isRunning = vm.runningIDs.contains(item.id)

        return ZStack(alignment: .top) {
            // 单击图标或名称直接启动
            Button {
                vm.open(item)
            } label: {
                VStack(spacing: 7) {
                    ZStack(alignment: .topTrailing) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                            .resizable()
                            .frame(width: 74, height: 74)
                            .shadow(color: .black.opacity(0.35), radius: 10, y: 5)

                        if !item.indexLabel.isEmpty {
                            Text(item.indexLabel)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(
                                    Capsule().fill(isRunning
                                        ? Color(red: 0.13, green: 0.63, blue: 0.42)
                                        : Color.white.opacity(0.16))
                                )
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                                .offset(x: 6, y: -6)
                        }

                        if isRunning {
                            Circle()
                                .fill(Color.white.opacity(0.9))
                                .frame(width: 5, height: 5)
                                .offset(x: -4, y: 80)
                        }
                    }
                    .frame(height: 82)

                    Text(item.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(item.baseName)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(width: 112)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isHovered ? Color.white.opacity(0.07) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isHovered ? Color.white.opacity(0.12) : Color.clear, lineWidth: 1)
            )
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            ui.hoveredID = hovering ? item.id : (ui.hoveredID == item.id ? nil : ui.hoveredID)
        }
        .contextMenu {
            Button("打开") { vm.open(item) }
            Button("在访达中显示") { vm.reveal(item) }
            Divider()
            Button("删除副本", role: .destructive) { ui.pendingDelete = item }
        }
        .help(item.url.path)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(0.18),
                        style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                    )
                    .frame(width: 128, height: 128)
                    .background(
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .fill(Color.white.opacity(0.03))
                    )
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 40, weight: .ultraLight))
                            .foregroundStyle(Color.white.opacity(0.35))
                    )

                VStack(spacing: 5) {
                    Text("把任意 App 拖到这里")
                        .font(.system(size: 15, weight: .semibold))
                    Text("松开后自动生成「名称01」副本，统一存放在「应用程序/四叶草多开」")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Button("选择 App…") {
                    vm.chooseApps()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
            }
            Spacer()
            Spacer().frame(height: 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 拖动区

    @ViewBuilder
    private var dropArea: some View {
        if vm.isTargeted {
            VStack(spacing: 5) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Color(red: 0.48, green: 0.84, blue: 0.49))
                Text("松开鼠标，生成新副本")
                    .font(.system(size: 13, weight: .semibold))
                Text("拖入的 App 会与已有多开并排展示")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        Color(red: 0.48, green: 0.84, blue: 0.49).opacity(0.7),
                        style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                    )
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
            Button {
                vm.chooseApps()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.10)))
                    if vm.isBusy {
                        ProgressView()
                            .controlSize(.small)
                        Text(vm.statusText.isEmpty ? "正在生成…" : vm.statusText)
                            .font(.system(size: 11.5))
                    } else {
                        Text("把 App 拖到这里生成副本")
                            .font(.system(size: 11.5))
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(
                    Capsule().fill(Color.black.opacity(0.45))
                )
                .overlay(
                    Capsule().strokeBorder(
                        Color.white.opacity(0.18),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
                )
            }
            .buttonStyle(.plain)
            .padding(.bottom, 18)
            .animation(.easeOut(duration: 0.15), value: vm.isTargeted)
        }
    }
}
