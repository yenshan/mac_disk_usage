import SwiftUI
import AppKit

private func size(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var target = URL(fileURLWithPath: "/System/Volumes/Data")
    @Published var result: ScanResult?
    @Published var route: [DiskNode] = []
    @Published var scanning = false
    @Published var progress = ScanProgress(path: "", files: 0, bytes: 0)
    @Published var error: String?
    @Published var tab = 0
    @Published var search = ""
    @Published var total: Int64 = 0
    @Published var available: Int64 = 0
    @Published var usableCapacity: Int64?
    @Published var volumes: [VolumeInfo] = []
    @Published var showingOverview = true
    private var worker: Task<Void, Never>?
    private var generation = UUID()

    var current: DiskNode? { route.last ?? result?.root }
    var rows: [DiskNode] {
        let nodes = tab == 1 ? (result?.largestFiles ?? []) : (current?.children ?? [])
        return search.isEmpty ? nodes : nodes.filter { $0.path.localizedCaseInsensitiveContains(search) }
    }

    init() { refreshCapacity(); refreshVolumes() }

    func refreshVolumes() { volumes = VolumeInfo.discover() }

    func scanVolume(_ volume: VolumeInfo) {
        if scanning {
            if target == volume.url { showingOverview = false }
            return
        }
        target = volume.url
        tab = 0
        showingOverview = false
        start()
    }

    func refreshCapacity() {
        let volume = VolumeInfo.read(target)
        total = volume.total ?? 0
        available = volume.available ?? 0
        usableCapacity = volume.usable
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "このフォルダを調べる"
        if panel.runModal() == .OK, let url = panel.url {
            target = url
            tab = 0
            showingOverview = false
            refreshCapacity()
            start()
        }
    }

    func start() {
        guard !scanning else { return }
        let token = UUID()
        generation = token
        let url = target
        result = nil
        route = []
        search = ""
        error = nil
        progress = ScanProgress(path: url.path, files: 0, bytes: 0)
        scanning = true
        refreshCapacity()
        worker = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let scanner = DiskScanner { p in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.scanning else { return }
                    self.progress = p
                }
            }
            do {
                let output = try scanner.scan(url)
                await MainActor.run { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.result = output
                    self.scanning = false
                    self.refreshCapacity()
                    self.refreshVolumes()
                }
            } catch {
                let message = error is CancellationError ? nil : error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.scanning = false
                    self.error = message
                }
            }
        }
    }

    func cancel() {
        generation = UUID()
        worker?.cancel()
        scanning = false
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

private let ink = Color(red: 0.12, green: 0.18, blue: 0.24)
private let teal = Color(red: 0.03, green: 0.48, blue: 0.46)

struct MainView: View {
    @StateObject private var model = AppModel()
    @State private var showAccess = false

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 22) {
                if model.showingOverview {
                    overview
                } else {
                    Button { model.showingOverview = true; model.refreshVolumes() } label: {
                        Label("ディスク一覧に戻る", systemImage: "chevron.left")
                    }.buttonStyle(.plain).foregroundStyle(teal)
                    Text(model.target.path).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                    header
                    capacity
                    Picker("表示", selection: $model.tab) {
                        Text("フォルダ別の使用量").tag(0)
                        Text("大きいファイル").tag(1)
                    }.pickerStyle(.segmented).frame(width: 310)
                        .onChange(of: model.tab) { _, _ in model.search = "" }
                    if model.scanning {
                        scanningView
                    } else if let result = model.result {
                        results(result)
                    } else {
                        welcome
                    }
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.white)
        }
        .frame(minWidth: 800, minHeight: 600)
        .foregroundStyle(ink)
        .preferredColorScheme(.light)
        .sheet(isPresented: $showAccess) { accessSheet }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in model.refreshVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in model.refreshVolumes() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 7) {
                Text(model.tab == 0 ? "容量の行き先を、ひと目で。" : "大きいファイルを見つける。")
                    .font(.system(size: 25, weight: .bold))
                Text(model.tab == 0 ? "フォルダを開いて、SSDを使っている場所をたどれます。" : "調査した範囲で、使用量の大きい上位100ファイルを表示します。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.scanning ? model.cancel() : model.start() } label: {
                Label(model.scanning ? "停止" : model.result == nil ? "スキャンを開始" : "再スキャン",
                      systemImage: model.scanning ? "stop.fill" : "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 7)
            }.buttonStyle(.borderedProminent).tint(teal)
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text("ディスク全体の使用量").font(.system(size: 25, weight: .bold))
                    Text("調べたいディスクを選び、スキャンを開始してください。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("フォルダを選択…") { model.choose() }.disabled(model.scanning)
                Button { model.refreshVolumes() } label: { Label("一覧を更新", systemImage: "arrow.clockwise") }
                Menu {
                    Button("フルディスクアクセスの設定") { openPrivacy() }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.volumes) { volume in capacityCard(volume, overview: true) }
                }
            }
            Text("内蔵ディスクと /Volumes にマウントされたボリュームを表示します。現在の空き容量は、すでに空いている領域です。OSの利用可能容量には解放できる領域も含まれます。APFSの空き領域は複数のボリュームで共有される場合があります。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var capacity: some View {
        capacityCard(VolumeInfo(url: model.target,
            name: model.volumes.first(where: { $0.url == model.target })?.name ?? model.target.lastPathComponent,
            isInternal: model.target == VolumeInfo.internalURL,
            total: model.total > 0 ? model.total : nil,
            available: model.total > 0 ? model.available : nil, usable: model.usableCapacity), overview: false)
    }

    private func capacityCard(_ volume: VolumeInfo, overview: Bool) -> some View {
        let total = volume.total ?? 0
        let available = volume.available ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                Label(volume.name, systemImage: volume.isInternal ? "internaldrive" : "externaldrive")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                Text(volume.total == nil || volume.available == nil ? "使用量取得不可" : "使用中 \(size(max(0, total - available)))")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("空き").font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(volume.available == nil ? "—" : size(available))
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                }
                if overview {
                    Button { model.scanVolume(volume) } label: {
                        Label(model.scanning && model.target == volume.url ? "スキャン画面を開く" : "スキャン開始",
                              systemImage: model.scanning && model.target == volume.url ? "hourglass" : "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent).tint(teal)
                    .disabled(model.scanning && model.target != volume.url)
                } else {
                    Button { model.refreshCapacity(); model.refreshVolumes() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).help("容量表示を更新")
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(teal.opacity(0.10))
                    Capsule().fill(teal).frame(width: g.size.width * min(1, max(0, Double(total - available) / Double(max(1, total)))))
                }
            }.frame(height: 5)
            if let usable = volume.usable {
                Text("利用可能容量（OS推定） \(size(usable)) · 現在の空きとの差 \(size(usable - available))")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                Text("利用可能容量（OS推定）は取得できませんでした。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(14).background(Color(red: 0.97, green: 0.98, blue: 0.98))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var welcome: some View {
        VStack(spacing: 17) {
            Image(systemName: "chart.pie").font(.system(size: 48, weight: .light)).foregroundStyle(teal)
            Text("スキャン結果はまだありません").font(.system(size: 20, weight: .semibold))
            Text("ユーザーデータ、アプリ、キャッシュなどの使用量を集計します。\n初回のスキャンには数分かかる場合があります。")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(6)
            Text("すべての場所を調べるには、システム設定で\nDisk Atlasにフルディスクアクセスを許可してください。")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(4)
            Button("フルディスクアクセスの設定を開く") { openPrivacy() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(28)
    }

    private var scanningView: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { ProgressView().controlSize(.small); Text("ディスクを調査しています…").font(.headline) }
            HStack(spacing: 30) {
                Label("\(model.progress.files.formatted()) ファイル", systemImage: "doc")
                Label(size(model.progress.bytes), systemImage: "chart.bar")
            }.font(.system(size: 14, weight: .medium, design: .monospaced))
            Text(model.progress.path).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            Text("スキャン中も操作できます。停止した場合は、もう一度スキャンしてください。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(26).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func results(_ result: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("集計済み \(size(result.root.bytes))").font(.system(size: 14, weight: .semibold))
                Text("\(result.root.fileCount.formatted()) ファイル · \(Int(result.duration))秒")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if result.inaccessibleCount > 0 {
                    Button { showAccess = true } label: {
                        Label("未集計 \(result.inaccessibleCount)件", systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.orange)
                    }.buttonStyle(.plain)
                }
            }
            if model.tab == 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button("調査ルート") { model.route = []; model.search = "" }
                        ForEach(Array(model.route.enumerated()), id: \.element.id) { index, item in
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
                            Button(item.name) { model.route = Array(model.route.prefix(index + 1)); model.search = "" }
                        }
                    }.font(.system(size: 12)).buttonStyle(.plain).foregroundStyle(teal)
                }
            }
            HStack {
                Text(model.tab == 0 ? "フォルダ / ファイル" : "ファイル（上位100件）").font(.caption.bold())
                Spacer()
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("表示中の項目を検索", text: $model.search)
                    .textFieldStyle(.roundedBorder).frame(width: 200)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.rows) { node in row(node) }
                    if model.rows.isEmpty {
                        Text("表示できる項目がありません。アクセス権と検索条件を確認してください。")
                            .font(.caption).foregroundStyle(.secondary).padding(30)
                    }
                }
            }.frame(maxHeight: .infinity)
            Text("実ディスク使用量で集計。各フォルダのファイル表示は上位80件です（合計には全件を含みます）。APFSの共有ブロックやスナップショット、アクセス制限により、ボリュームの使用量とは一致しません。")
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ node: DiskNode) -> some View {
        HStack(spacing: 13) {
            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 23)).foregroundStyle(node.isDirectory ? teal : Color.gray.opacity(0.6))
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 5) {
                Text(node.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if model.tab == 1 {
                    Text(node.path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else {
                    GeometryReader { g in
                        Capsule().fill(teal.opacity(0.65)).frame(width: max(2, g.size.width * min(1, Double(node.bytes) / Double(max(1, model.current?.bytes ?? 1)))))
                    }.frame(height: 4)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(size(node.bytes)).font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 100, alignment: .trailing)
            Button { model.reveal(node.path) } label: { Image(systemName: "arrow.up.forward.square") }
                .buttonStyle(.plain).help("Finderに表示")
            Image(systemName: node.isDirectory && model.tab == 0 ? "chevron.right" : " ")
                .font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 12)
        }
        .padding(.vertical, 13).padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            if node.isDirectory && model.tab == 0 { model.route.append(node); model.search = "" }
        }
        .contextMenu { Button("Finderに表示") { model.reveal(node.path) }; Button("パスをコピー") {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(node.path, forType: .string)
        } }
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    private var accessSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("集計できなかった場所").font(.title2.bold())
            Text("アクセス権がない場所や、調査中に移動・削除された項目です。フルディスクアクセスを許可し、アプリを再起動して再スキャンすると、調査できる範囲が広がります。macOSが保護する一部の場所は引き続き読み取れません。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.result?.inaccessible ?? [], id: \.self) { path in
                        Text(path).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("最大500件まで表示します。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("フルディスクアクセスの設定") { openPrivacy() }
                Spacer()
                Button("閉じる") { showAccess = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 650, height: 450)
    }

    private func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

@main
struct DiskAtlasApp: App {
    init() {
        if CommandLine.arguments.contains("--volumes") {
            for volume in VolumeInfo.discover() {
                print("\(volume.name)\t\(volume.url.path)\t\(volume.total ?? -1) total\t\(volume.available ?? -1) free")
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--self-test") {
            do { try scannerSelfTest(); exit(0) }
            catch { print("FAIL: \(error)"); exit(1) }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--scan"), CommandLine.arguments.count > index + 1 {
            do {
                let result = try DiskScanner().scan(URL(fileURLWithPath: CommandLine.arguments[index + 1]))
                print("\(result.root.path): \(result.root.bytes) bytes, \(result.root.fileCount) files, \(result.inaccessibleCount) inaccessible")
                for node in result.root.children.prefix(20) { print("\(node.bytes)\t\(node.path)") }
                exit(0)
            } catch { print(error.localizedDescription); exit(1) }
        }
    }

    var body: some Scene {
        WindowGroup { MainView() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1000, height: 700)
            .commands { CommandGroup(replacing: .newItem) {} }
    }
}
