// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private actor Fixture: HTTPFetching {
    let wire: Data?
    var requests = [URL]()
    var tags = [String?]()
    var offline = false
    var prerelease = false
    func useBeta() { prerelease = true }
    init(_ wire: Data? = nil) { self.wire = wire }

    func fetch(_ url: URL, maxBytes: Int) async throws -> Data {
        requests.append(url)
        switch url.host {
        case "itunes.apple.com": return Data(#"{"resultCount":0,"results":[]}"#.utf8)
        case "api.github.com":
            if prerelease { return Data(#"{"tag_name":"2.6.1","prerelease":true,"draft":false,"assets":[{"name":"App-arm64.dmg"}]}"#.utf8) }
            return Data(#"{"tag_name":"v2.1","prerelease":false,"draft":false,"assets":[{"name":"App-arm64.dmg"}]}"#.utf8)
        default: throw FetchError.offline("unexpected request")
        }
    }

    func fetch(_ url: URL, maxBytes: Int, accept: String?, userAgent: String?,
               allowedRedirectHosts: Set<String>?) async throws -> Data {
        if url == MatoiCatalogStore.url {
            precondition(allowedRedirectHosts == [] && maxBytes == MatoiCatalog.limit)
            requests.append(url)
            guard let wire else { throw FetchError.offline("fixture") }
            return wire
        }
        if url.host == "api.github.com" { precondition(allowedRedirectHosts == []) }
        return try await fetch(url, maxBytes: maxBytes)
    }

    func disconnect() { offline = true }
    func caskIndex(ifNoneMatch tag: String?) async throws -> (data: Data?, tag: String?) {
        tags.append(tag)
        if offline { throw FetchError.offline("fixture") }
        try await Task.sleep(for: .milliseconds(15))
        if tag != nil { return (nil, tag) }
        let data = Data(#"""
        [{"token":"test","version":"2.3,12","url":"https://example.org/Test.dmg","artifacts":[{"app":["Test.app"]},{"uninstall":[{"quit":"org.example.Test"}]}]},
         {"token":"gone","disabled":true,"version":"9.0","url":"https://example.org/Gone.dmg"}]
        """#.utf8)
        return (data, "\"v1\"")
    }
}

@main enum CatalogChecks {
    static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "catalog-tests." + UUID().uuidString
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: temp)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let baseline = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let shipped = try MatoiCatalog.decode(baseline)
        precondition(shipped.serial >= 3 && shipped.feeds["com.openai.codex"] != nil)
        precondition(shipped.rules.values.allSatisfy { $0.evidence.hasPrefix("https://") })
        precondition(MatoiCatalogStore.url.lastPathComponent == "catalog.json")

        let now = Date()
        let rules = [
            ["id": "org.example.App", "kind": "github", "value": "example/app", "evidence": "https://example.org/app"],
            ["id": "org.example.Test", "kind": "github", "value": "example/test", "evidence": "https://example.org/test"],
            ["id": "org.example.Old", "kind": "successor", "value": "123456", "evidence": "https://support.apple.com/en-us/126151"]
        ]
        func payload(_ serial: Int, _ entries: [[String: String]], extra: [String: Any] = [:]) throws -> Data {
            let obj: [String: Any] = ["serial":serial, "schema":2, "rules":entries]
            return try JSONSerialization.data(withJSONObject: obj.merging(extra) { _, new in new }, options: [.sortedKeys])
        }
        let first = try payload(1, rules)
        let next = try payload(2, rules)
        func rejects(_ data: Data) {
            precondition((try? MatoiCatalog.decode(data)) == nil)
        }
        rejects(Data(next.prefix(70)))
        rejects(Data(repeating: 0, count: MatoiCatalog.limit + 1))
        rejects(try payload(2, rules, extra: ["expires":"2031-01-01"]))
        rejects(try payload(2, rules, extra: ["serial":true]))
        rejects(try payload(2, rules + [rules[0]]))
        rejects(try payload(2, []))
        var missing = rules[0]
        missing.removeValue(forKey: "evidence")
        rejects(try payload(2, [missing]))
        for evidence in ["http://example.org", "https://localhost/", "https://127.0.0.1/",
                         "https://u@example.org/", "https://example.com/../abc", "file:///tmp/a"] {
            rejects(try payload(2, [missing.merging(["evidence":evidence]) { _, new in new }]))
        }
        for (kind, value) in [("sparkle","https://localhost/feed"), ("sparkle","https://evil.example.com/feed"),
                              ("github","x/y?redirect=1"), ("cask","token"), ("successor","https://example.org"),
                              ("noSource",""), ("command","shell")] {
            rejects(try payload(3, [["id":"org.example.Test","kind":kind,"value":value,"evidence":"https://example.org/"]]))
        }
        func store(_ date: Date) -> MatoiCatalogStore {
            MatoiCatalogStore(bundled: first, directory: temp, preferences: suite, now: { date })
        }
        let failed = await store(now).load(using: Fixture())
        precondition(failed.state == .fallback && failed.serial == 1)
        let network = Fixture(next)
        let current = await store(now).load(using: network)
        precondition(current.state == .refreshed && current.serial == 2)
        let cached = await store(now.addingTimeInterval(30)).load(using: network)
        let requests = await network.requests
        precondition(cached.state == .cached && requests == [MatoiCatalogStore.url])
        let later = now.addingTimeInterval(87000)
        var changed = rules
        changed[0]["value"] = "another/app"
        changed.removeLast()
        changed.append(["id":"org.example.New", "kind":"github", "value":"example/new", "evidence":"https://example.org/new"])
        for bad in [first, next + Data([0]), try payload(2, changed), try payload(Int(Int32.max), rules)] {
            let selection = await store(later).load(using: Fixture(bad))
            precondition(selection.state == .fallback && selection.serial == 2 && selection.review == nil)
        }
        let old = await store(now.addingTimeInterval(10 * 365 * 86400)).load(using: Fixture())
        precondition(old.state == .fallback && old.serial == 2)
        let file = temp.appendingPathComponent("catalog.json")
        let third = try payload(3, changed)
        let approving = store(later)
        let held = await approving.load(using: Fixture(third))
        guard let review = held.review else { preconditionFailure("new rules must be reviewed") }
        precondition(held.serial == 2 && held.rules == current.rules && review.changes.count == 3)
        precondition(review.changes.map(\.id) == ["org.example.App","org.example.New","org.example.Old"])
        precondition(review.changes[2].after == nil && review.changes[1].before == nil)
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == next)
        let waiting = await approving.load(using: Fixture(next))
        precondition(waiting.review?.id == review.id)
        let accepted = try await approving.accept(review)
        precondition(accepted.serial == 3 && accepted.review == nil)
        let replay = try? await approving.accept(review)
        precondition(replay == nil)
        let fromDisk = await store(now.addingTimeInterval(60)).load(using: Fixture())
        precondition(fromDisk.serial == 3 && fromDisk.state == .cached)
        let acceptedBytes = try Data(contentsOf: file)
        precondition(acceptedBytes == third)
        try next.write(to: file)
        let rollback = await store(now).load(using: Fixture(first))
        precondition(rollback.state == .unavailable)
        let lost = await store(now).load(using: Fixture(try payload(4, rules)))
        precondition(lost.review?.changes.count == rules.count && lost.serial == nil)
        let recovery = await store(now).load(using: Fixture(third))
        precondition(recovery.serial == 3 && recovery.review == nil)

        let mock = Fixture()
        let index = CaskIndexProvider(fetcher: mock, cacheDirectory: temp)
        async let left = index.index()
        async let right = index.index()
        let (one, two) = await (left, right)
        let single = await mock.tags
        precondition(one == two && single == [nil])
        let parsed = try one.get()
        let offer = try parsed.offer(for: "test").get()
        precondition(offer.displayVersion == "2.3" && offer.buildVersion == "12")
        if case .success = parsed.offer(for: "gone") { preconditionFailure("disabled cask") }
        let stale = now.addingTimeInterval(23000)
        let refresh = CaskIndexProvider(fetcher: mock, cacheDirectory: temp, now: { stale })
        let revalidated = await refresh.index()
        let sent = await mock.tags
        precondition(revalidated == one && sent == [nil, "\"v1\""])
        await mock.disconnect()
        let offline = CaskIndexProvider(fetcher: mock, cacheDirectory: temp, now: { stale.addingTimeInterval(23000) })
        if case .success = await offline.index() { preconditionFailure("stale version claimed") }

        let checker = UpdateChecker(fetcher: mock, caskIndex: index, selection: current,
                                    environment: HostEnvironment(arch: .arm64, osVersion: "15"))
        func app(_ name: String, store: Bool = false) -> InstalledApp {
            InstalledApp(name: name, path: name + ".app", bundleID: "org.example." + name,
                         shortVersion: "1.0", build: "1", isAppStore: store)
        }
        let outcomes = await checker.check([app("App"),app("Helper"),app("Old", store: true),
                                            app("App", store: true),app("Test")])
        precondition(outcomes.count == 5 && outcomes.allSatisfy { !$0.installable })
        guard case .updateAvailable(let github) = outcomes[0].result, github.displayVersion == "2.1",
              case .updateAvailable(let brew) = outcomes[4].result, brew.displayVersion == "2.3"
        else { preconditionFailure("source routing") }
        precondition(outcomes[1].noSourceReason == .noPublicFeed)
        precondition(outcomes[2].appStoreTrackID == 123456 && outcomes[2].noSourceReason == .appStoreNotListed)
        precondition(outcomes[3].noSourceReason == .appStoreNotListed)
        let hosts = await mock.requests.compactMap(\.host).sorted()
        precondition(hosts == ["api.github.com","itunes.apple.com"])
        let declared = InstalledApp(name: "App", path: "App.app", bundleID: "org.example.App",
                                    shortVersion: "1", build: "1", sparkleFeed: "https://example.org/appcast.xml")
        _ = await checker.check([declared])
        let last = await mock.requests.last
        precondition(last?.absoluteString == declared.sparkleFeed)
        if case .success = await MacRelease.resolve(repository: "example/app", fetcher: mock, arch: .x86_64) {
            preconditionFailure("wrong CPU")
        }
        await mock.useBeta()
        if case .success = await MacRelease.resolve(repository: "example/app", fetcher: mock, arch: .arm64) {
            preconditionFailure("pre-release counted")
        }
        print("Catalog evidence, review, rollback, cache and source priority checks passed.")
    }
}
