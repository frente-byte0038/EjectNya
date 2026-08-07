import AppKit
import SwiftUI

@MainActor final class DriveModel: ObservableObject {
    @Published var volumes: [ExternalVolume] = []
    @Published var selectedID: String?
    @Published var holders: [VolumeProcess] = []
    @Published var message = ""
    @Published var loading = false
    private var inspectedID: String?
    private var termAttempted: [Int32: ProcessIdentity] = [:]

    var selected: ExternalVolume? { volumes.first { $0.id == selectedID } }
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
                volumes = try await Task.detached { try SystemServices.volumes() }.value
                selectedID = volumes.contains { $0.id == selectedID } ? selectedID : volumes.first?.id
                await inspect()
                if volumes.isEmpty {
                    message = "取り外し可能な外部ローカルボリュームは検出されませんでした。"
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func select(_ id: String?) {
        selectedID = id
        holders = []
        inspectedID = nil
        Task { await inspect() }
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
        guard let selected, canUnmount else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let name = selected.name
                try SystemServices.unmount(selected)
                volumes.removeAll { $0.id == selected.id }
                termAttempted = [:]
                selectedID = volumes.first?.id
                await inspect()
                message = "\(name) を安全にアンマウントしました。"
            } catch {
                message = "アンマウントできません: \(error.localizedDescription)"
            }
        }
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

    @StateObject private var model = DriveModel()
    @State private var pending: (VolumeProcess, Bool)?
    @State private var sheet: Sheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("EjectNya").font(.title2.bold())
                Spacer()
                Button("安全について") { sheet = .safety }
                Button("再読み込み") { model.refresh() }.disabled(model.loading)
            }

            if model.volumes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "externaldrive").font(.largeTitle)
                    Text("外部ボリュームなし").font(.headline)
                    Text("USB ストレージ、SD カードなどを接続して再読み込みしてください。")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Picker("外部ボリューム", selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
                    ForEach(model.volumes) { Text($0.name).tag(Optional($0.id)) }
                }
                if let volume = model.selected {
                    GroupBox("ボリューム情報") {
                        LabeledContent("名前", value: volume.name)
                        LabeledContent("マウントパス", value: volume.mountPath)
                        LabeledContent("容量", value: volume.formattedCapacity)
                        LabeledContent("ファイルシステム", value: volume.fileSystem)
                    }
                    GroupBox("利用プロセス (\(model.holders.count))") {
                        if model.holders.isEmpty {
                            Text("利用者ゼロを確認済みです。")
                        } else {
                            List(model.holders) { holder in
                                VStack(alignment: .leading) {
                                    Text("\(holder.name) (PID \(holder.pid))").font(.headline)
                                    Text("ユーザー: \(holder.user)　保持理由: \(holder.reasonText)")
                                    Text(holder.command).font(.caption.monospaced())
                                    HStack {
                                        Button("通常終了") { pending = (holder, false) }
                                        Button("強制終了") { pending = (holder, true) }
                                            .tint(.red)
                                            .disabled(!model.canForce(holder))
                                    }
                                }
                            }
                            .frame(minHeight: 170)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("安全にアンマウント") { model.unmount() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.canUnmount || model.loading)
                    }
                }
            }

            if !model.message.isEmpty {
                Text(model.message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 480)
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
                     ? "\(pending.0.name) (PID \(pending.0.pid)) を強制終了します。未保存データの消失や処理の中断が起きる可能性があり、実行は利用者の責任です。"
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

struct SafetySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("安全について").font(.title2.bold())
            Text("EjectNya は、外部ボリュームを使っているプロセスを確認し、利用者の判断で終了・アンマウントするためのツールです。")
            GroupBox("注意事項") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("・一括で全プロセスを終了する機能はありません。")
                    Text("・通常終了のあとに同じプロセスが残った場合だけ、強制終了を選べます。")
                    Text("・強制終了やアンマウントは、未保存データの消失や処理停止の原因になります。実行は利用者の責任です。")
                    Text("・管理者権限への昇格は行いません。別ユーザーや保護されたプロセスは終了できない場合があります。")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("フルディスクアクセス") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("利用プロセスの情報が不足する場合は、システム設定で EjectNya にフルディスクアクセスを許可してください。")
                    Text("システム設定 → プライバシーとセキュリティ → フルディスクアクセス")
                        .foregroundStyle(.secondary)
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
    }
}

struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    var openTerms: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("EjectNya について").font(.title2.bold())
            LabeledContent("バージョン", value: "\(AppInfo.version) (\(AppInfo.build))")
            LabeledContent("著作権", value: AppInfo.copyright)
            Text("外部ドライブを安全に取り出すためのプロセス確認ツールです。")
                .foregroundStyle(.secondary)
            Text("再配布は禁止です。公式配布ページからの入手に限定します。")
                .foregroundStyle(.secondary)
            HStack {
                Button("利用条件を表示") { openTerms() }
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

struct TermsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("利用条件").font(.title2.bold())
            ScrollView {
                Text(AppInfo.termsText)
                    .font(.body.monospaced())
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
    }
}
