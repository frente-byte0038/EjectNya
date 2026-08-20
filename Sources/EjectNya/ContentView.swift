import AppKit
import SwiftUI
#if canImport(EjectNyaCore)
import EjectNyaCore
#endif

@MainActor final class DriveModel: ObservableObject {
    enum SearchStatus {
        case idle, waiting, searching, cancelling
    }

    @Published var volumes: [ExternalVolume] = []
    @Published var selectedID: String?
    @Published var holders: [VolumeProcess] = []
    @Published var message = ""
    @Published var loading = false
    @Published var searchText = ""
    @Published var includeHidden = false
    @Published var includePackageContents = false
    @Published var searchHits: [VolumeSearchService.Hit] = []
    @Published var selectedHitID: String?
    @Published var searchNote = ""
    @Published var searchStatus: SearchStatus = .idle
    private var inspectedID: String?
    private var termAttempted: [Int32: ProcessIdentity] = [:]
    private var searchSession = VolumeSearchSession()
    private var debounceTask: Task<Void, Never>?
    private var searchGeneration = 0

    var selected: ExternalVolume? { volumes.first { $0.id == selectedID } }
    var siblingVolumes: [ExternalVolume] {
        guard let selected else { return [] }
        return volumes.filter { $0.physicalDiskID == selected.physicalDiskID }
    }
    var canUnmount: Bool { selectedID == inspectedID && holders.isEmpty }

    func canForce(_ holder: VolumeProcess) -> Bool {
        guard let identity = termAttempted[holder.pid] else { return false }
        return identity.matches(holder)
    }

    func refresh() {
        loading = true
        Task {
            defer { loading = false }
            do {
                await cancelSearchAndWait()
                volumes = try await Task.detached { try SystemServices.volumes() }.value
                selectedID = volumes.contains { $0.id == selectedID } ? selectedID : volumes.first?.id
                await inspect()
                if volumes.isEmpty {
                    message = "取り外し可能な外部ローカルボリュームは検出されませんでした。"
                    clearSearchHits()
                }
                scheduleSearch()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func select(_ id: String?) {
        selectedID = id
        holders = []
        inspectedID = nil
        Task {
            await cancelSearchAndWait()
            clearSearchHits()
            await inspect()
            scheduleSearch()
        }
    }

    func inspect() async {
        guard let selected else {
            holders = []
            inspectedID = nil
            return
        }
        do {
            holders = try await Task.detached { try SystemServices.holders(for: selected) }.value
            inspectedID = selected.id
            pruneTermAttempts()
            message = holders.isEmpty ? "利用プロセスはありません。安全にアンマウントできます。" : ""
        } catch {
            holders = []
            inspectedID = nil
            message = "利用プロセスを検査できません: \(error.localizedDescription)"
        }
    }

    func stop(_ holder: VolumeProcess, force: Bool) {
        if force, !canForce(holder) {
            message = "PID \(holder.pid) は再検査の結果、対象が変わったため強制終了できません。通常終了からやり直してください。"
            return
        }
        if !force {
            termAttempted[holder.pid] = ProcessIdentity(holder)
        }
        loading = true
        Task {
            defer { loading = false }
            do {
                try SystemServices.terminate(holder, force: force)
                await inspect()
                if holders.contains(where: { $0.pid == holder.pid }) {
                    try await Task.sleep(for: .milliseconds(300))
                    await inspect()
                }
                if canUnmount {
                    message = "PID \(holder.pid) を\(force ? "強制終了" : "通常終了")しました。安全にアンマウントできます。"
                } else {
                    message = "PID \(holder.pid) を\(force ? "強制終了" : "通常終了")後に再検査しました。"
                }
            } catch {
                message = "PID \(holder.pid) を終了できません: \(error.localizedDescription)"
            }
        }
    }

    func unmount() {
        guard !loading, let selected else { return }
        loading = true
        Task {
            defer { loading = false }
            let volume = selected
            await cancelSearchAndWait()
            guard selectedID == volume.id else { return }
            await inspect()
            guard canUnmount else {
                message = holders.isEmpty
                    ? "アンマウントできません。再検査してください。"
                    : "利用プロセスがあるためアンマウントできません。"
                return
            }
            do {
                let name = volume.name
                try SystemServices.unmount(volume)
                volumes.removeAll { $0.id == volume.id }
                termAttempted = [:]
                searchText = ""
                clearSearchHits()
                selectedID = volumes.first?.id
                await inspect()
                message = "\(name) を安全にアンマウントしました。"
            } catch {
                message = "アンマウントできません: \(error.localizedDescription)"
            }
        }
    }

    func ejectPhysicalDisk() {
        guard !loading, let selected else { return }
        let diskID = selected.physicalDiskID
        let diskName = selected.physicalDiskName
        let targets = volumes.filter { $0.physicalDiskID == diskID }
        guard !targets.isEmpty else { return }
        loading = true
        Task {
            defer { loading = false }
            await cancelSearchAndWait()
            let tm = await Task.detached { SystemServices.timeMachineActivity() }.value
            if VolumeEjectSafetyClassifier.timeMachineBlocksEject(tm, volumeMountPaths: targets.map(\.mountPath)) {
                await inspect()
                switch tm {
                case .backingUp:
                    message = "Time Machine がこのディスクを使用しているため取り外しませんでした。"
                default:
                    message = "利用状況を確認できないため、このディスクは取り外しませんでした。"
                }
                return
            }
            let holdersOnDisk: [VolumeProcess]
            do {
                holdersOnDisk = try await collectHolders(for: targets)
            } catch {
                await inspect()
                message = "利用状況を確認できないため、このディスクは取り外しませんでした。"
                return
            }
            let safety = VolumeEjectSafetyClassifier.classify(processNames: holdersOnDisk.map(\.name))
            guard VolumeEjectSafetyClassifier.shouldAttemptEject(safety) else {
                await inspect()
                message = inUseMessage(for: holdersOnDisk)
                return
            }
            do {
                try SystemServices.ejectPhysicalDisk(diskID)
                volumes.removeAll { $0.physicalDiskID == diskID }
                termAttempted = [:]
                searchText = ""
                clearSearchHits()
                selectedID = volumes.first?.id
                await inspect()
                let names = targets.map(\.name).joined(separator: "、")
                message = "\(diskName)（\(names)）を取り外しました。"
            } catch {
                await inspect()
                if safety == .releasable {
                    message = spotlightBusyEjectFailedMessage(for: holdersOnDisk, error: error)
                } else {
                    message = "取り外しできません: \(error.localizedDescription)"
                }
            }
        }
    }

    func scheduleSearch() {
        debounceTask?.cancel()
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selected != nil, !term.isEmpty else {
            debounceTask = nil
            Task {
                await cancelSearchAndWait()
                clearSearchHits()
            }
            return
        }
        if searchStatus == .idle { searchStatus = .waiting }
        debounceTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(300))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await startSearch()
        }
    }

    func revealInFinder() {
        guard let hit = searchHits.first(where: { $0.id == selectedHitID }) else { return }
        guard FileManager.default.fileExists(atPath: hit.path) else {
            searchNote = "ファイルが見つかりません。再検索してください。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)])
    }

    private func startSearch() async {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let selected, !term.isEmpty else {
            await cancelSearchAndWait()
            clearSearchHits()
            return
        }
        searchStatus = .searching
        searchNote = "検索中…"
        searchGeneration += 1
        let generation = searchGeneration
        let volumeID = selected.id
        let query = VolumeSearchService.Query(
            rootPath: selected.mountPath,
            term: term,
            includeHidden: includeHidden,
            includePackageContents: includePackageContents
        )
        let result = await searchSession.run(query) { [weak self] snapshot in
            Task { @MainActor in
                self?.applySearchProgress(snapshot, generation: generation, volumeID: volumeID)
            }
        }
        guard generation == searchGeneration, selectedID == volumeID else { return }
        switch result {
        case .success(let snapshot):
            applySearchSnapshot(snapshot)
        case .failure(let error):
            searchStatus = .idle
            if error is CancellationError { return }
            searchHits = []
            selectedHitID = nil
            searchNote = "検索できません: \(error.localizedDescription)"
        }
    }

    private func applySearchProgress(_ snapshot: VolumeSearchService.Snapshot, generation: Int, volumeID: String) {
        guard generation == searchGeneration, selectedID == volumeID else { return }
        if snapshot.rootMissing {
            searchHits = []
            selectedHitID = nil
            return
        }
        searchHits = snapshot.hits
        if snapshot.reachedLimit {
            searchNote = searchSummary(snapshot)
        } else if snapshot.hits.isEmpty {
            searchNote = "検索中…"
        } else {
            searchNote = "\(snapshot.hits.count)件（走査中…）"
        }
    }

    private func applySearchSnapshot(_ snapshot: VolumeSearchService.Snapshot) {
        searchStatus = .idle
        if snapshot.rootMissing {
            searchHits = []
            selectedHitID = nil
            searchNote = "ドライブが切断されたため検索を終了しました。"
            return
        }
        searchHits = snapshot.hits
        if selectedHitID.map({ id in !snapshot.hits.contains { $0.id == id } }) == true {
            selectedHitID = nil
        }
        searchNote = searchSummary(snapshot)
    }

    private func searchSummary(_ snapshot: VolumeSearchService.Snapshot) -> String {
        var parts: [String] = []
        if snapshot.reachedLimit {
            parts.append("表示上限の\(VolumeSearchService.resultLimit)件に達しました。検索条件を絞ってください。")
        } else if snapshot.hits.isEmpty {
            parts.append("一致するファイルはありません。")
        } else {
            parts.append("\(snapshot.hits.count)件見つかりました。")
        }
        if snapshot.skippedUnreadable > 0 {
            parts.append("読み取れないフォルダーを\(snapshot.skippedUnreadable)件スキップしました。")
        }
        return parts.joined(separator: " ")
    }

    private func cancelSearchAndWait() async {
        debounceTask?.cancel()
        debounceTask = nil
        if searchStatus == .searching || searchStatus == .waiting {
            searchStatus = .cancelling
        }
        searchGeneration += 1
        await searchSession.cancelAndWait()
        searchStatus = .idle
    }

    private func clearSearchHits() {
        searchHits = []
        selectedHitID = nil
        searchNote = ""
        searchStatus = .idle
    }

    private func collectHolders(for volumes: [ExternalVolume]) async throws -> [VolumeProcess] {
        var collected: [VolumeProcess] = []
        var seen = Set<Int32>()
        for volume in volumes {
            let found = try await Task.detached { try SystemServices.holders(for: volume) }.value
            for holder in found where seen.insert(holder.pid).inserted {
                collected.append(holder)
            }
        }
        return collected
    }

    private func inUseMessage(for holders: [VolumeProcess]) -> String {
        let prefix = "このディスクは現在使用中のため取り外しませんでした。"
        let names = Array(Set(holders.map(\.name).filter { !$0.isEmpty && $0 != "不明" })).sorted()
        guard let first = names.first else { return prefix }
        if names.count == 1 {
            return prefix + "\(first) がこのボリュームを使用しています。"
        }
        return prefix + "\(names.joined(separator: "、")) がこのボリュームを使用しています。"
    }

    private func spotlightBusyEjectFailedMessage(for holders: [VolumeProcess], error: Error) -> String {
        let names = Array(Set(holders.map(\.name).filter { VolumeEjectSafetyClassifier.isReleasable(processName: $0) })).sorted()
        let detail = error.localizedDescription
        if names.isEmpty {
            return "Spotlight がこのディスクを使用しています。取り外しできません: \(detail)"
        }
        return "Spotlight がこのディスクを使用しています（\(names.joined(separator: "、"))）。取り外しできません: \(detail)"
    }

    private func pruneTermAttempts() {
        let live = Dictionary(uniqueKeysWithValues: holders.map { ($0.pid, $0) })
        termAttempted = termAttempted.filter { pid, identity in
            guard let holder = live[pid] else { return false }
            return identity.matches(holder)
        }
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    static var copyright: String {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
            ?? "Copyright © 2026 Hideaki Miyakawa. All rights reserved."
    }

    static var termsText: String {
        if let url = Bundle.main.url(forResource: "利用条件", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return """
        EjectNya 利用条件（日本語バイナリ配布）

        著作権者: Hideaki Miyakawa
        Copyright © 2026 Hideaki Miyakawa. All rights reserved.

        1. 本ソフトウェアは無償で利用できます。
        2. 公式配布ページからの入手に限定し、改変・再配布・販売・転載を禁止します。
        3. 無保証です。
        4. データ消失・処理停止・その他の損害について責任を負いません。
        5. 強制終了やアンマウントは利用者の判断と責任で実行してください。
        """
    }
}

struct ContentView: View {
    private enum Sheet: String, Identifiable {
        case safety, about, terms
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var model = DriveModel()
    @State private var pending: (VolumeProcess, Bool)?
    @State private var sheet: Sheet?

    private var palette: AppPalette { .make(colorScheme) }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    CatSilhouette()
                        .fill(palette.heading)
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                    Text("EjectNya").font(.title2.bold()).foregroundStyle(palette.heading)
                    Spacer()
                    Button("安全について") { sheet = .safety }
                    Button("再読み込み") { model.refresh() }.disabled(model.loading)
                }

                if model.volumes.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "externaldrive").font(.largeTitle).foregroundStyle(palette.heading)
                        Text("外部ボリュームなし").font(.headline).foregroundStyle(palette.heading)
                        Text("USB ストレージ、SD カードなどを接続して再読み込みしてください。")
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: 360)
                } else if let volume = model.selected {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("外部ボリューム", selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
                            ForEach(model.volumes) { Text($0.name).tag(Optional($0.id)) }
                        }
                        GroupBox("ボリューム情報") {
                            LabeledContent("名前", value: volume.name)
                            LabeledContent("マウントパス", value: volume.mountPath)
                            LabeledContent("容量", value: volume.formattedCapacity)
                            LabeledContent("ファイルシステム", value: volume.fileSystem)
                        }
                        .labeledContentStyle(AppGroupedLabeledContentStyle())
                        GroupBox("このディスク") {
                            LabeledContent("名前", value: volume.physicalDiskName)
                            LabeledContent("識別子", value: volume.physicalDiskID)
                            LabeledContent("対象ボリューム", value: model.siblingVolumes.map(\.name).joined(separator: "、"))
                        }
                        .labeledContentStyle(AppGroupedLabeledContentStyle())
                        HStack {
                            Spacer()
                            Button("安全にアンマウント") { model.unmount() }
                                .buttonStyle(AppProminentButtonStyle())
                                .disabled(!model.canUnmount || model.loading)
                        }
                        .padding(.top, 4)
                    }
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 360)

                    GroupBox("利用プロセス (\(model.holders.count))") {
                        VStack(alignment: .leading, spacing: 8) {
                            if model.holders.isEmpty {
                                Text("利用者ゼロを確認済みです。")
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
                                    .padding(8)
                                    .appInsetWell(palette)
                            } else {
                                List(model.holders) { holder in
                                    VStack(alignment: .leading) {
                                        Text("\(holder.name) (PID \(holder.pid))")
                                            .font(.headline)
                                            .foregroundStyle(palette.heading)
                                        Text("ユーザー: \(holder.user)　保持理由: \(holder.reasonText)")
                                            .foregroundStyle(palette.primaryText)
                                        Text(holder.command)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(palette.secondaryText)
                                        HStack {
                                            Button("通常終了") { pending = (holder, false) }
                                            Button("強制終了") { pending = (holder, true) }
                                                .tint(.red)
                                                .disabled(!model.canForce(holder))
                                        }
                                    }
                                    .listRowBackground(palette.insetBackground)
                                }
                                .frame(minHeight: 180)
                                .scrollContentBackground(.hidden)
                                .appInsetWell(palette)
                            }
                            HStack {
                                Spacer()
                                Button("一括解除") { model.ejectPhysicalDisk() }
                                    .disabled(model.loading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                }

                GroupBox("検索") {
                    TextField(
                        "",
                        text: $model.searchText,
                        prompt: Text("ファイル名・フォルダー名（拡張子含む）")
                            .foregroundColor(palette.placeholder)
                    )
                    .textFieldStyle(.roundedBorder)
                    .foregroundStyle(palette.primaryText)
                    .accessibilityLabel("ファイル名・フォルダー名（拡張子含む）")
                    .onChange(of: model.searchText) { _ in model.scheduleSearch() }
                    HStack {
                        Toggle("隠しファイルを含める", isOn: $model.includeHidden)
                            .toggleStyle(.checkbox)
                            .onChange(of: model.includeHidden) { _ in model.scheduleSearch() }
                        Toggle("パッケージ内部を含める", isOn: $model.includePackageContents)
                            .toggleStyle(.checkbox)
                            .onChange(of: model.includePackageContents) { _ in model.scheduleSearch() }
                        Spacer()
                        Button("Finderで表示") { model.revealInFinder() }
                            .disabled(model.selectedHitID == nil)
                    }
                    if model.searchHits.isEmpty {
                        Text(model.searchStatus == .searching || model.searchStatus == .waiting ? "検索中…" : "検索結果はありません。")
                            .foregroundStyle(palette.secondaryText)
                            .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
                            .padding(8)
                            .appInsetWell(palette)
                    } else {
                        List(selection: $model.selectedHitID) {
                            ForEach(model.searchHits) { hit in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: hit.isDirectory ? "folder" : "doc")
                                        .foregroundStyle(palette.secondaryText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.name)
                                            .foregroundStyle(palette.primaryText)
                                        Text(hit.path)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryText)
                                            .lineLimit(1)
                                    }
                                }
                                .tag(Optional(hit.id))
                                .listRowBackground(
                                    model.selectedHitID == hit.id ? palette.selection : palette.insetBackground
                                )
                            }
                        }
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 180)
                        .appInsetWell(palette)
                    }
                    if !model.searchNote.isEmpty {
                        Text(model.searchNote)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !model.message.isEmpty {
                Text(model.message)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            }
            .padding(20)
            .frame(minWidth: 920, maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 920, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
        .appThemedChrome(palette)
        .overlay { if model.loading { ProgressView() } }
        .task { model.refresh() }
        .confirmationDialog(
            pending?.1 == true ? "強制終了の確認" : "通常終了の確認",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
        ) {
            if let pending {
                Button(pending.1 ? "強制終了する" : "通常終了する", role: .destructive) {
                    model.stop(pending.0, force: pending.1)
                    self.pending = nil
                }
            }
        } message: {
            if let pending {
                Text(pending.1
                     ? "\(pending.0.name) (PID \(pending.0.pid)) を強制終了します。未保存データの消失や処理の中断が起きる可能性があり、内容を確認したうえでご自身の判断で実行してください。"
                     : "\(pending.0.name) (PID \(pending.0.pid)) に通常終了を要求します。未保存データや開発中処理に影響する可能性があります。")
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .safety: SafetySheet()
            case .about: AboutSheet { sheet = .terms }
            case .terms: TermsSheet()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ejectNyaShowAbout)) { _ in sheet = .about }
        .onReceive(NotificationCenter.default.publisher(for: .ejectNyaShowSafety)) { _ in sheet = .safety }
        .onReceive(NotificationCenter.default.publisher(for: .ejectNyaShowTerms)) { _ in sheet = .terms }
    }
}

extension Notification.Name {
    static let ejectNyaShowAbout = Notification.Name("ejectNyaShowAbout")
    static let ejectNyaShowSafety = Notification.Name("ejectNyaShowSafety")
    static let ejectNyaShowTerms = Notification.Name("ejectNyaShowTerms")
}

struct CatSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.addEllipse(in: CGRect(x: w * 0.14, y: h * 0.30, width: w * 0.72, height: h * 0.64))
        path.move(to: CGPoint(x: w * 0.20, y: h * 0.42))
        path.addLine(to: CGPoint(x: w * 0.24, y: h * 0.04))
        path.addLine(to: CGPoint(x: w * 0.46, y: h * 0.34))
        path.closeSubpath()
        path.move(to: CGPoint(x: w * 0.80, y: h * 0.42))
        path.addLine(to: CGPoint(x: w * 0.76, y: h * 0.04))
        path.addLine(to: CGPoint(x: w * 0.54, y: h * 0.34))
        path.closeSubpath()
        return path
    }
}

struct SafetySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppPalette { .make(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("安全について").font(.title2.bold()).foregroundStyle(palette.heading)
            Text("EjectNya は、外部ボリュームを使っているプロセスを確認し、利用者の判断で終了・アンマウントするためのツールです。")
                .foregroundStyle(palette.primaryText)
            GroupBox("注意事項") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("・一括で全プロセスを終了する機能はありません。")
                    Text("・「一括解除」は、表示中の物理ディスクに属するボリュームだけを対象にします。使用中や確認できない場合は取り外しません。")
                    Text("・通常終了のあとに同じプロセスが残った場合だけ、強制終了を選べます。")
                    Text("・強制終了やアンマウントは、未保存データの消失や処理停止の原因になります。内容を確認したうえで、ご自身の判断で実行してください。")
                    Text("・管理者権限への昇格は行いません。別ユーザーや保護されたプロセスは終了できない場合があります。")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("フルディスクアクセス") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("利用プロセスの情報が不足する場合は、システム設定で EjectNya にフルディスクアクセスを許可してください。")
                    Text("システム設定 → プライバシーとセキュリティ → フルディスクアクセス")
                        .foregroundStyle(palette.secondaryText)
                    Button("フルディスクアクセスの設定を開く") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .appThemedChrome(palette)
    }
}

struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    var openTerms: () -> Void
    private var palette: AppPalette { .make(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("EjectNya について").font(.title2.bold()).foregroundStyle(palette.heading)
            LabeledContent("バージョン", value: "\(AppInfo.version) (\(AppInfo.build))")
            LabeledContent("著作権", value: AppInfo.copyright)
            Text("外部ドライブを安全に取り出すためのプロセス確認ツールです。")
                .foregroundStyle(palette.secondaryText)
            Text("再配布は禁止です。公式配布ページからの入手に限定します。")
                .foregroundStyle(palette.secondaryText)
            HStack {
                Button("利用条件を表示") { openTerms() }
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .appThemedChrome(palette)
    }
}

struct TermsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppPalette { .make(colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("利用条件").font(.title2.bold()).foregroundStyle(palette.heading)
            ScrollView {
                Text(AppInfo.termsText)
                    .font(.body.monospaced())
                    .foregroundStyle(palette.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 420)
        .appThemedChrome(palette)
    }
}
