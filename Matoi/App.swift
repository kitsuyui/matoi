// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import UpdateSources

private let menuCountKey = "showMenuCount"

@main
struct MatoiApp: App {
    @StateObject private var model = Inventory()
    @AppStorage(menuCountKey) private var showMenuCount = true
    @State private var focusRequest = 0
    @NSApplicationDelegateAdaptor(Lifecycle.self) private var delegate

    var body: some Scene {
        Window("Matoi", id: "main") {
            Dashboard(model: model, showMenuCount: $showMenuCount, focusRequest: focusRequest)
        }
        .defaultSize(width: 820, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .textEditing) {
                Button(tr("Find an app", "アプリを検索")) { focusRequest += 1 }.keyboardShortcut("f")
            }
        }

        let count = MenuCount(rows: model.rows, busy: model.busy, lastCheck: model.lastCheck)
        MenuBarExtra(isInserted: $showMenuCount) {
            UpdateMenu(model: model, count: count)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.up.circle")
                Text(verbatim: count.badge).monospacedDigit()
            }
            .accessibilityLabel("Matoi · \(Group.updates.title) \(count.badge)")
        }
    }
}

final class Lifecycle: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(UserDefaults.standard.object(forKey: menuCountKey) as? Bool ?? true)
    }
}

private struct CheckPicker: View {
    @Binding var selection: CheckSchedule

    var body: some View {
        Picker(tr("Schedule", "自動確認"), selection: $selection) {
            ForEach(CheckSchedule.allCases, id: \.self) { schedule in
                Text(schedule.title).tag(schedule)
            }
        }
        .pickerStyle(.menu)
    }
}

private struct UpdateMenu: View {
    @ObservedObject var model: Inventory
    let count: MenuCount
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if model.busy {
            Text(tr("Checking…", "確認中…"))
        } else if let date = model.lastCheck {
            Text(tr("Last checked  ", "最終確認  ") + date.formatted(date: .abbreviated, time: .shortened))
            Text("\(Group.updates.title) \(count.badge)   ·   \(Group.unknown.title) \(count.unverified)")
        } else {
            Text(tr("Not checked", "未確認"))
        }
        if let next = model.nextCheck {
            Text(tr("Next check  ", "次回確認  ") + next.formatted(date: .abbreviated, time: .shortened))
        }
        Divider()
        let showUpdates = !model.busy && model.lastCheck != nil && count.updates > 0
        Button(showUpdates ? tr("Show updates", "更新ありを表示") : tr("Open Matoi", "Matoi を開く")) {
            model.search = ""
            model.group = showUpdates ? .updates : .all
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        if model.busy {
            Button(tr("Stop", "中止")) { model.stop() }
        } else {
            Button(tr("Check for updates", "更新を確認")) {
                model.group = .all
                model.refresh()
            }
        }
        CheckPicker(selection: $model.schedule)
        Divider()
        Button(tr("Quit Matoi", "Matoi を終了")) { NSApp.terminate(nil) }
    }
}

struct Dashboard: View {
    @ObservedObject var model: Inventory
    @Binding var showMenuCount: Bool
    let focusRequest: Int
    @State private var showInfo = false
    @State private var showSources = false
    @State private var launchFailed = false
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            controls
            Divider()
            results
            Divider()
            footer
        }
        .frame(minWidth: 710, minHeight: 420)
        .sheet(isPresented: $showSources) {
            if let status = model.catalog {
                CatalogSheet(model: model, status: status)
            }
        }
        .alert(tr("Couldn’t open this app", "アプリを開けませんでした"), isPresented: $launchFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(tr("It may have moved or changed. Refresh the list or open it in Finder.",
                    "アプリが移動または変更された可能性があります。一覧を更新するか、Finder で確認してください。"))
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 52, height: 52).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("App updates", "アプリの更新")).font(.title2.bold())
                if model.busy {
                    Text(tr("Checking…", "確認中…") + "  \(model.checked) / \(model.candidates)")
                        .monospacedDigit().foregroundStyle(.secondary)
                } else if let date = model.lastCheck {
                    Text(tr("Last checked  ", "最終確認  ") + date.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                } else {
                    Text(tr("Check for updates, then update in each app.", "更新の確認後、各アプリで更新できます。"))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.busy {
                ProgressView().controlSize(.small)
                Button(tr("Stop", "中止")) { model.stop() }.keyboardShortcut(.cancelAction)
            } else {
                Button {
                    model.group = .all
                    model.refresh()
                } label: {
                    Label(tr("Check for updates", "更新を確認"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut("r")
            }
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 12)
    }

    private var controls: some View {
        HStack {
            Picker(tr("Show", "絞り込み"), selection: $model.group) {
                ForEach(Group.allCases, id: \.self) { filter in
                    Text("\(filter.title)  \(model.count(filter))").tag(filter)
                }
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 364)
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("Find an app", "アプリを検索"), text: $model.search)
                    .textFieldStyle(.plain).focused($searching)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(tr("Clear", "消去"))
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5).frame(width: 195)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(searching ? Color.accentColor : .clear))
            .onChange(of: focusRequest) { _ in searching = true }
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
    }

    private var results: some View {
        let items = model.filtered(model.group, search: model.search)
        return List(items) { row in
            AppLine(row: row) {
                Task {
                    do {
                        // No URL or command supplied by a publisher is ever opened.
                        let config = NSWorkspace.OpenConfiguration()
                        if let page = row.storePage {
                            let store = URL(fileURLWithPath: "/System/Applications/App Store.app")
                            _ = try await NSWorkspace.shared.open([page], withApplicationAt: store, configuration: config)
                        } else if row.stillPresent() {
                            _ = try await NSWorkspace.shared.openApplication(at: row.url, configuration: config)
                        } else {
                            launchFailed = true
                        }
                    } catch { launchFailed = true }
                }
            }
            .listRowInsets(EdgeInsets(top: 7, leading: 20, bottom: 7, trailing: 20))
        }
        .listStyle(.plain)
        .overlay {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: model.search.isEmpty ? "square.stack" : "magnifyingglass")
                        .font(.largeTitle).foregroundStyle(.secondary)
                    Text(emptyMessage).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var emptyMessage: String {
        if model.busy { return tr("Checking…", "確認中…") }
        if !model.search.isEmpty { return tr("No matching apps", "該当するアプリがありません") }
        if model.rows.isEmpty { return tr("No apps found", "アプリが見つかりません") }
        if model.lastCheck == nil { return tr("Run a check to see results", "「更新を確認」を押してください") }
        return model.group == .updates ? tr("No confirmed updates", "確認できた更新はありません") :
            tr("No unverified apps", "未確認のアプリはありません")
    }

    private var footer: some View {
        HStack(spacing: 10) {
            CheckPicker(selection: $model.schedule)
                .fixedSize()
                .help(tr("Automatic checks run only while Matoi is running. See Scan & privacy for details.",
                         "Matoi の実行中だけ自動確認します。通信先は「検出と通信の詳細」で確認できます。"))
            Toggle(tr("Menu bar count", "メニューバーに件数を表示"), isOn: $showMenuCount)
                .toggleStyle(.checkbox)
                .help(tr("Keep Matoi open when you close the window. Quit with ⌘Q.",
                         "ウインドウを閉じても Matoi を実行します。終了するには ⌘Q を押します。"))
            Spacer()
            if !model.unreadableRoots.isEmpty {
                let warning = tr("Some folders unavailable", "一部のフォルダにアクセスできません")
                Label(warning, systemImage: "exclamationmark.triangle")
                    .labelStyle(.iconOnly).foregroundStyle(.orange).help(warning)
            }
            if let status = model.catalog, status.state == .fallback || status.state == .unavailable {
                let warning = status.state == .fallback
                    ? tr("Catalog fallback", "前の対応表を使用中") : tr("Catalog unavailable", "対応表が無効です")
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize().help(warning)
            }
            if model.catalog?.review != nil {
                Button(tr("Review sources", "更新元の変更")) { showSources = true }
                    .disabled(model.busy)
            }
            Button { showInfo.toggle() } label: {
                Label(tr("Scan & privacy", "検出と通信の詳細"), systemImage: "hand.raised")
            }
            .popover(isPresented: $showInfo) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("How checks work", "更新確認の仕組み")).font(.headline)
                    Text(tr("Reads /Applications and ~/Applications. Links, unreadable items and deeply nested folders may be skipped.",
                            "/Applications と ~/Applications を読み取ります。リンクや読み取れない項目、深い階層はスキップする場合があります。"))
                    if !model.unreadableRoots.isEmpty {
                        Text(tr("Unavailable  ", "読み取り不可  ") + model.unreadableRoots.joined(separator: ", "))
                            .foregroundStyle(.orange)
                    }
                    Text(tr("Scan notices  ", "検出時の注意事項  ") + String(model.skipped))
                        .foregroundStyle(.secondary)
                    if let status = model.catalog, let serial = status.serial {
                        Text(tr("Source catalog #\(serial) · \(status.count) rules",
                                "対応表 #\(serial)・\(status.count) 件")).font(.headline)
                        Button(tr("Sources and evidence…", "更新元と根拠を表示…")) {
                            showInfo = false
                            showSources = true
                        }
                        if status.state == .fallback {
                            Text(tr("Refresh failed. Using the last valid rules.",
                                    "取得または検証に失敗したため、有効な対応表を使用中です。"))
                        }
                    } else if model.catalog != nil {
                        Text(tr("No valid catalog. Affected apps are unverified.",
                                "有効な対応表がありません。該当するアプリは未確認です。"))
                    }
                    Text(tr("Checks use Apple for store IDs, GitHub for the source catalog and selected releases, Homebrew for its full index, and publisher feeds. Matoi never installs updates.",
                            "ストア版の識別子を Apple に送り、GitHub の対応表と一部のリリース、Homebrew の全件索引、各社のフィードを確認します。インストールは行いません。"))
                    Text(tr("A version match does not verify a download. Use the app or App Store to update.",
                            "バージョンの比較だけでは配布物の安全性は保証できません。更新は各アプリか App Store で行ってください。"))
                }
                .fixedSize(horizontal: false, vertical: true).frame(width: 310).padding(18)
                .textSelection(.enabled)
            }
        }
        .font(.callout).padding(.horizontal, 20).padding(.vertical, 11)
    }
}

private struct CatalogSheet: View {
    @ObservedObject var model: Inventory
    // Freeze the displayed revision while a scheduled check runs.
    @State var status: CatalogSelection
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Sources and evidence", "更新元と根拠")).font(.title2.bold())
            if let review = status.review {
                Text(tr("Proposed changes in #\(review.serial). Check each source before accepting. No changes are applied until you accept.",
                        "対応表 #\(review.serial) の変更案です。各更新元を確認してください。承認するまで反映されません。"))
            } else {
                Text(tr("These exceptions supplement the app's own update information.",
                        "アプリ自身の更新情報などで確認できない場合の対応表です。"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let review = status.review {
                        ForEach(review.changes) { change in
                            Text(verbatim: change.id).bold()
                            if let old = change.before { entry(old, tr("Current", "現在")) }
                            if let new = change.after { entry(new, tr("Proposed", "変更後")) }
                            else { Text(tr("Remove this rule", "この項目を削除")).foregroundStyle(.orange) }
                            Divider()
                        }
                    } else {
                        ForEach(status.rules) { rule in
                            Text(verbatim: rule.id).bold()
                            entry(rule, tr("Source", "更新元"))
                            Divider()
                        }
                    }
                }
                .textSelection(.enabled)
            }
            HStack {
                if failed { Text(tr("Please check again.", "もう一度更新を確認してください。")).foregroundStyle(.orange) }
                Spacer()
                Button(status.review == nil ? tr("Close", "閉じる") : tr("Later", "後で")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let review = status.review {
                    Button(tr("Accept changes", "変更を承認")) {
                        saving = true
                        Task {
                            do {
                                try await model.approve(review)
                                dismiss()
                            } catch {
                                saving = false
                                failed = true
                            }
                        }
                    }
                    .disabled(saving || model.busy || model.catalog?.review?.id != review.id)
                }
            }
        }
        .frame(width: 540, height: 420).padding(20)
    }

    private func entry(_ rule: CatalogRule, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title + " · " + rule.kind + " · " + rule.value)
            Text(verbatim: tr("Evidence  ", "根拠  ") + rule.evidence).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AppLine: View {
    let row: Row
    let action: () -> Void
    @State private var icon: NSImage?

    private var tint: Color {
        switch row.group {
        case .updates: .accentColor
        case .all: .green
        case .unknown: row.outcome == nil ? .secondary : .orange
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
            } else {
                Image(systemName: "app").font(.title).frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.name).font(.body.weight(.medium)).truncationMode(.middle)
                Text(verbatim: row.source).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
            }
            .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading).help(row.id)
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: row.version).foregroundStyle(.secondary)
                if let next = row.nextVersion {
                    Text(verbatim: "→ " + next).fontWeight(.semibold).foregroundStyle(tint)
                }
            }
            .monospacedDigit().frame(width: 148, alignment: .trailing)
            .help([row.version, row.nextVersion].compactMap { $0 }.joined(separator: " → "))
            Text(row.status).font(.callout.weight(.medium)).foregroundStyle(tint)
                .frame(width: 126, alignment: .trailing).help(row.status)
            Button(action: action) {
                Text(row.storePage == nil ? tr("Open", "開く") : "App Store").frame(width: 72)
            }
            .buttonStyle(.bordered).disabled(!row.readable)
            .help(row.storePage == nil ? row.id : tr("Open in App Store", "App Store で表示"))
        }
        .lineLimit(1)
        .onAppear { icon = NSWorkspace.shared.icon(forFile: row.id) }
        .contextMenu {
            Button(tr("Show in Finder", "Finder で表示")) {
                NSWorkspace.shared.activateFileViewerSelecting([row.url])
            }
        }
    }
}
