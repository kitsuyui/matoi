import Foundation
import UpdateSources

private final class FixtureFetcher: HTTPFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var seen = [String]()
    let sparkleURL: URL
    let failingURL: URL

    init(sparkleURL: URL, failingURL: URL) {
        self.sparkleURL = sparkleURL
        self.failingURL = failingURL
    }

    func fetch(_ url: URL, maxBytes: Int) async throws -> Data {
        lock.withLock { seen.append(url.absoluteString) }
        if url == sparkleURL {
            return Data("""
            <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
            <sparkle:version>2</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
            <enclosure url="https://downloads.example.test/Safe-2.zip" length="1" type="application/zip"/>
            </item></channel></rss>
            """.utf8)
        }
        if url == failingURL { throw FetchError.offline("fixture") }
        if url.host == "itunes.apple.com" {
            return Data("""
            {"results":[{"kind":"mac-software","bundleId":"example.store","trackId":7,"version":"2.0","trackViewUrl":"https://apps.apple.com/app/id7"}]}
            """.utf8)
        }
        throw FetchError.http(404)
    }

    var requests: [String] { lock.withLock { seen } }
}

private final class ResultLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values = [String]()
    func append(_ value: String) { lock.withLock { values.append(value) } }
    var recorded: [String] { lock.withLock { values } }
}

private struct EmptyCaskIndex: CaskIndexProviding {
    func index() async -> Result<CaskIndex, RefusalReason> { .success(CaskIndex(tokensByApp: [:])) }
}

@main
enum MatoiChecks {
    static func main() async throws {
        let fileManager = FileManager.default
        // Foundation may present /private/var as /var, a symlink rejected by the scanner.
        guard let path = realpath(fileManager.temporaryDirectory.path, nil) else { fatalError("No temporary directory") }
        defer { free(path) }
        let base = URL(fileURLWithPath: String(cString: path)).appendingPathComponent("matoi-check-\(UUID().uuidString)", isDirectory: true)
        let applications = base.appendingPathComponent("Applications", isDirectory: true)
        defer { try? fileManager.removeItem(at: base) }
        try fileManager.createDirectory(at: applications, withIntermediateDirectories: true)

        let sparkleURL = URL(string: "https://updates.example.test/safe.xml")!
        let failingURL = URL(string: "https://updates.example.test/failing.xml")!
        let safe = applications.appendingPathComponent("Safe.app", isDirectory: true)
        let contents = safe.appendingPathComponent("Contents", isDirectory: true)
        try fileManager.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleName": "Safe",
            "CFBundleIdentifier": "example.safe",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "SUFeedURL": sparkleURL.absoluteString,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        try fileManager.createSymbolicLink(at: applications.appendingPathComponent("Linked.app"), withDestinationURL: safe)

        let observation = await LocalApplicationInventory(scanningDirectories: [applications.path]).scan()
        precondition(observation.provenance == .fixture)
        precondition(observation.completeness == .incomplete)
        guard let local = observation.applications.first(where: { $0.path.hasSuffix("/Safe.app") }) else { preconditionFailure("fixture app missing") }
        precondition(local.path == safe.path)
        precondition(local.vendorMetadata.sparkleFeedURL == sparkleURL.absoluteString)
        precondition(local.vendorMetadata.sparkleDisposition == .observed)
        precondition(observation.applications.count == 1)
        precondition(observation.issues.contains { $0.kind == .unsafePath && $0.path?.hasSuffix("Linked.app") == true })

        var row = Row(local)
        precondition(row.stillPresent() && row.storePage == nil && row.group == .unknown)
        let safeApp = row.app
        let storeApp = InstalledApp(name: "Store", path: "/fixture/Store.app", bundleID: "example.store",
                                    shortVersion: "1.0", build: "1", isAppStore: true)
        let failedApp = InstalledApp(name: "Failed", path: "/fixture/Failed.app", bundleID: "example.failed",
                                     shortVersion: "1.0", build: "1", sparkleFeed: failingURL.absoluteString)
        let fetcher = FixtureFetcher(sparkleURL: sparkleURL, failingURL: failingURL)
        let checker = UpdateChecker(fetcher: fetcher, caskIndex: EmptyCaskIndex(), builtIn: [:],
                                    environment: HostEnvironment(arch: .arm64, osVersion: "15.0"),
                                    concurrency: 1, storeCountry: "us")
        let log = ResultLog()
        let results = await checker.check([safeApp, storeApp, failedApp]) { result in
            log.append(result.app.name)
        }
        precondition(Set(log.recorded) == Set(results.map(\.app.name)))
        precondition(results.map(\.app.name) == ["Safe", "Store", "Failed"])
        guard case .updateAvailable = results[0].result else { preconditionFailure("Sparkle update missing") }
        guard case .updateAvailable = results[1].result else { preconditionFailure("App Store update missing") }
        guard case .refused(.offline) = results[2].result else { preconditionFailure("offline result missing") }
        row.outcome = results[0]
        precondition(row.group == .updates && row.nextVersion == "2.0" && row.storePage == nil)
        // Only completed checks with a verifiable result may display a number.
        let now = Date()
        var failed = Row(local)
        failed.outcome = results[2]
        var uncertain = Row(local)
        uncertain.outcome = AppCheckOutcome(app: safeApp, teamID: nil, source: results[0].source,
            lowConfidence: true, installable: false, result: results[0].result)
        var current = Row(local)
        current.outcome = AppCheckOutcome(app: safeApp, teamID: nil, source: results[0].source,
            lowConfidence: false, installable: false, result: .upToDate)
        precondition(MenuCount(rows: [], busy: false, lastCheck: now).badge == "–")
        precondition(MenuCount(rows: [row], busy: false, lastCheck: nil).badge == "–")
        precondition(MenuCount(rows: [row], busy: true, lastCheck: nil).badge == "…")
        precondition(MenuCount(rows: [failed, uncertain], busy: false, lastCheck: now).badge == "–")
        precondition(MenuCount(rows: [current, failed], busy: false, lastCheck: now).badge == "0")
        let summary = MenuCount(rows: [row, current, failed, uncertain], busy: false, lastCheck: now)
        precondition(summary.badge == "1" && summary.updates == 1 && summary.unverified == 2)
        precondition(MenuCount(rows: Array(repeating: row, count: 12), busy: false, lastCheck: now).badge == "12")

        try fileManager.moveItem(at: safe, to: base.appendingPathComponent("Moved.app"))
        precondition(!row.stillPresent())
        precondition(fetcher.requests.allSatisfy { $0.hasPrefix("https://") })
        precondition(fetcher.requests.contains(sparkleURL.absoluteString))
        precondition(fetcher.requests.contains(failingURL.absoluteString))
    }
}
