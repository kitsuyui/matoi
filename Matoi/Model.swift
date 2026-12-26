// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Combine
import Foundation
import UpdateSources

private let japanese = Bundle.main.preferredLocalizations.first == "ja"
func tr(_ english: String, _ japaneseText: String) -> String {
    japanese ? japaneseText : english
}

// Treat remote versions and local metadata as labels, never as links or commands.
func label(_ value: String) -> String {
    String(String.UnicodeScalarView(value.unicodeScalars.prefix(96).filter {
        !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
            && $0.properties.generalCategory != .format
    }))
}

enum Group: Int, CaseIterable {
    case all, updates, unknown

    var title: String {
        switch self {
        case .all: tr("All", "すべて")
        case .updates: tr("Updates", "更新あり")
        case .unknown: tr("Unverified", "未確認")
        }
    }
}

struct Row: Identifiable, Sendable {
    let local: LocalApplicationObservation
    let app: InstalledApp
    var outcome: AppCheckOutcome?

    init(_ local: LocalApplicationObservation) {
        self.local = local
        let vendor = local.vendorMetadata
        app = InstalledApp(name: local.displayName, path: local.path, bundleID: local.claimedBundleIdentifier,
            shortVersion: local.claimedShortVersion, build: local.claimedBuild,
            sparkleFeed: vendor.sparkleFeedURL, sparkleFeedRejected: vendor.sparkleDisposition == .malformed,
            electronConfig: vendor.electronConfigBytes,
            isAppStore: FileManager.default.fileExists(atPath: local.path + "/Contents/_MASReceipt"),
            isWrappedIOSApp: local.isWrappedIOSApp, sparklePublicEDKey: vendor.sparklePublicEDKey,
            isBackgroundOnly: vendor.backgroundOnly)
    }

    var id: String { local.path }
    var url: URL { URL(fileURLWithPath: id, isDirectory: true) }
    var name: String { label(url.deletingPathExtension().lastPathComponent) }
    var version: String { label(app.shortVersion ?? app.build ?? "—") }
    var readable: Bool {
        local.metadataDisposition != .refused && app.bundleID != nil && (app.shortVersion ?? app.build) != nil
    }
    var storePage: URL? {
        guard app.isAppStore else { return nil }
        return outcome?.appStoreURL ?? AppStoreLinks.updatesPageURL
    }

    // Check the identity again just before handing a user-selected local application to macOS.
    func stillPresent() -> Bool {
        guard readable, url.pathExtension.lowercased() == "app" else { return false }
        let fd = open(id, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        let identity = local.physicalIdentity
        return fstat(fd, &info) == 0 && UInt64(UInt32(bitPattern: info.st_dev)) == identity.device
            && info.st_ino == identity.inode && info.st_ctimespec.tv_sec == identity.changeSeconds
            && info.st_ctimespec.tv_nsec == identity.changeNanoseconds
    }

    var group: Group {
        guard let outcome, !outcome.lowConfidence, outcome.edSignatureBlock == nil else { return .unknown }
        switch outcome.result {
        case .updateAvailable: return .updates
        case .upToDate: return .all
        case .refused, .noSource: return .unknown
        }
    }

    var nextVersion: String? {
        guard case .updateAvailable(let offer) = outcome?.result else { return nil }
        if offer.displayVersion == app.shortVersion, let build = offer.buildVersion {
            return label(offer.displayVersion + " (" + build + ")")
        }
        return label(offer.displayVersion)
    }

    var source: String {
        switch outcome?.source {
        case .sparkle(let feed): "Sparkle · " + label(feed.host ?? "")
        case .electron(let feed): "Electron · " + label(feed.host ?? "")
        case .homebrewCask(let token): "Homebrew · " + label(token)
        case .appStore: "App Store"
        case .github(let repository): "GitHub · " + label(repository)
        case nil: app.isAppStore ? "App Store" : label(app.bundleID ?? "")
        }
    }

    var status: String {
        guard readable else { return tr("Missing metadata", "情報不足") }
        guard let outcome else { return tr("Not checked", "未確認") }
        if outcome.lowConfidence { return tr("Possible match", "候補・要確認") }
        if outcome.edSignatureBlock != nil { return tr("Check signature", "署名情報に問題") }
        switch outcome.result {
        case .updateAvailable:
            return outcome.majorUpgrade == nil ? tr("Update", "更新あり") : tr("Major update", "メジャー更新")
        case .upToDate: return tr("Up to date", "最新")
        case .noSource:
            if outcome.noSourceReason == .updatedElsewhere { return tr("Managed separately", "別途管理") }
            if app.isAppStore, outcome.appStoreTrackID != nil { return tr("Successor available", "後継あり") }
            return app.isAppStore ? tr("Not listed", "掲載なし") : tr("No source", "更新元なし")
        case .refused(let reason):
            switch reason {
            case .network, .offline: return tr("Network error", "通信エラー")
            case .insecureFeed, .insecureDownload, .insecureRedirect: return tr("Blocked", "接続を拒否")
            case .noCompatibleItem: return tr("No compatible release", "対応版なし")
            case .tooLarge: return tr("Feed too large", "サイズ超過")
            default: return tr("Check failed", "確認できません")
            }
        }
    }
}

// Count the full inventory, independent of the window's filter and search.
struct MenuCount {
    let badge: String
    let unverified: Int
    let updates: Int

    init(rows: [Row], busy: Bool, lastCheck: Date?) {
        unverified = rows.filter { $0.group == .unknown }.count
        updates = rows.filter { $0.group == .updates }.count
        if busy {
            badge = "…"
        } else if lastCheck == nil || unverified == rows.count {
            badge = "–"
        } else {
            badge = String(updates)
        }
    }
}

enum CheckSchedule: Int, CaseIterable {
    case manual = 0, launch = -1, hourly = 1, sixHours = 6, twelveHours = 12, daily = 24

    static let key = "checkScheduleHours"

    static func load(from defaults: UserDefaults) -> Self {
        // Preserve the launch-only preference of earlier versions.
        guard defaults.object(forKey: key) != nil else {
            return defaults.bool(forKey: "checkAtLaunch") ? .launch : .manual
        }
        return Self(rawValue: defaults.integer(forKey: key)) ?? .manual
    }

    var interval: TimeInterval? { rawValue > 0 ? TimeInterval(rawValue * 3600) : nil }

    var title: String {
        switch self {
        case .manual: tr("Manual", "手動のみ")
        case .launch: tr("On launch only", "起動時のみ")
        case .hourly: tr("On launch and hourly", "起動時と1時間ごと")
        default: tr("On launch and every \(rawValue) hours", "起動時と\(rawValue)時間ごと")
        }
    }
}

@MainActor
final class Inventory: ObservableObject {
    @Published private(set) var rows: [Row] = []
    private enum Trigger { case launch, periodic, manual }
    @Published private var active: Trigger?
    var busy: Bool { active != nil }
    @Published private(set) var nextCheck: Date?
    @Published var schedule: CheckSchedule {
        didSet {
            guard schedule != oldValue else { return }
            defaults.set(schedule.rawValue, forKey: CheckSchedule.key)
            if (active == .launch && schedule == .manual) ||
                (active == .periodic && schedule.interval == nil) {
                stop()
            } else if !busy, lastCheck == nil, oldValue.interval == nil, schedule.interval != nil {
                begin(.periodic)
            } else {
                scheduleNext()
            }
        }
    }
    @Published private(set) var lastCheck: Date?
    @Published private(set) var skipped = 0
    @Published private(set) var unreadableRoots = [String]()
    @Published var group = Group.all
    @Published var search = ""
    private let defaults: UserDefaults
    private let scanner: LocalApplicationInventory
    @Published private(set) var catalog: CatalogSelection?
    private let makeChecker: (@MainActor () -> UpdateChecker)?
    private let wait: @MainActor (Duration) async throws -> Void
    private var task: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, scanner: LocalApplicationInventory = LocalApplicationInventory(),
         makeChecker: (@MainActor () -> UpdateChecker)? = nil,
         wait: @escaping @MainActor (Duration) async throws -> Void = {
             try await Task.sleep(for: $0, tolerance: .seconds(30), clock: .continuous)
         }) {
        self.defaults = defaults
        self.scanner = scanner
        self.makeChecker = makeChecker
        self.wait = wait
        schedule = CheckSchedule.load(from: defaults)
        begin(.launch)
    }

    deinit { timer?.cancel() }

    private func liveChecker() async -> UpdateChecker {
        let fetcher = URLSessionFetcher()
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let index = CaskIndexProvider(fetcher: fetcher, cacheDirectory: cache)
        let selection = await MatoiCatalogStore.shared.load(using: fetcher)
        if !Task.isCancelled { catalog = selection }
        return UpdateChecker(fetcher: fetcher, caskIndex: index, selection: selection)
    }

    var candidates: Int { rows.filter(\.readable).count }
    var checked: Int { rows.filter { $0.outcome != nil }.count }
    func count(_ group: Group) -> Int { group == .all ? rows.count : rows.filter { $0.group == group }.count }
    func filtered(_ group: Group, search: String) -> [Row] {
        rows.filter { row in
            (group == .all || row.group == group) && (search.isEmpty ||
                row.name.localizedCaseInsensitiveContains(search) ||
                row.app.name.localizedCaseInsensitiveContains(search) ||
                row.source.localizedCaseInsensitiveContains(search))
        }
    }

    // A single deadline belongs to the app, not a window. Missed intervals
    // during sleep coalesce into one check. A manual check resets the clock.
    private func scheduleNext() {
        timer?.cancel()
        timer = nil
        nextCheck = nil
        guard !busy, let interval = schedule.interval else { return }
        nextCheck = Date().addingTimeInterval(interval)
        timer = Task { [weak self, wait] in
            do { try await wait(.seconds(interval)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.begin(.periodic)
        }
    }

    func stop() {
        task?.cancel()
        finish()
    }

    private func finish() {
        task = nil
        active = nil
        scheduleNext()
    }

    func approve(_ review: CatalogReview) async throws {
        guard !busy, catalog?.review?.id == review.id else { throw CancellationError() }
        catalog = try await MatoiCatalogStore.shared.accept(review)
        refresh()
    }

    func refresh() { begin(.manual) }

    private func begin(_ trigger: Trigger) {
        guard !busy else { return }
        active = trigger
        scheduleNext()
        lastCheck = nil
        task = Task {
            let report = await scanner.scan()
            guard !Task.isCancelled else { return }
            unreadableRoots = report.roots.filter { $0.status == .refused || $0.status == .unavailable }
                .map { $0.scope == .userApplications ? "~/Applications" : "/Applications" }
            skipped = report.issues.count
            rows = report.applications.filter {
                $0.claimedBundleIdentifier != Bundle.main.bundleIdentifier && !$0.vendorMetadata.backgroundOnly
            }.map(Row.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            let apps = rows.filter(\.readable).map(\.app)
            if !apps.isEmpty, trigger != .launch || schedule != .manual {
                let checker: UpdateChecker
                if let makeChecker { checker = makeChecker() }
                else { checker = await liveChecker() }
                guard !Task.isCancelled else { return }
                _ = await checker.check(apps) { result in
                    await self.accept(result)
                }
                guard !Task.isCancelled else { return }
                lastCheck = Date()
                // Keep buttons stationary while checks arrive. Sort once at completion.
                rows.sort {
                    if $0.group == $1.group { return false }
                    return $0.group == .updates || $1.group == .all
                }
            }
            finish()
        }
    }

    private func accept(_ outcome: AppCheckOutcome) {
        guard !Task.isCancelled, let i = rows.firstIndex(where: { $0.id == outcome.app.path }) else { return }
        rows[i].outcome = outcome
    }
}
