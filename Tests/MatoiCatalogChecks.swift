// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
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
        let shipped = try MatoiCatalog.decode(baseline, key: MatoiCatalog.publicKey)
        precondition(shipped.serial >= 2 && shipped.feeds["com.openai.codex"] != nil)

        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation
        let now = Date()
        let iso = ISO8601DateFormatter()
        let rules = [
            ["id": "org.example.App", "kind": "github", "value": "example/app"],
            ["id": "org.example.Test", "kind": "cask", "value": "test"],
            ["id": "org.example.Helper", "kind": "noSource", "value": ""],
            ["id": "org.example.Old", "kind": "successor", "value": "123456"]
        ]
        func signed(_ serial: Int, _ entries: [[String: String]], start: Double = -300, end: Double = 172800,
                    domain: Data = MatoiCatalog.domain) throws -> Data {
            let obj: [String: Any] = ["serial":serial, "schema":1, "issued":iso.string(from: now.addingTimeInterval(start)),
                                      "expires":iso.string(from: now.addingTimeInterval(end)), "rules":entries]
            let json = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            let sig = try key.signature(for: domain + json)
            return Data((sig.base64EncodedString() + "\n").utf8) + json
        }
        let first = try signed(1, [], end: 300000)
        let next = try signed(2, rules)
        func rejects(_ data: Data) {
            precondition((try? MatoiCatalog.decode(data, key: pub)) == nil)
        }
        rejects(baseline)
        rejects(next + Data([32]))
        rejects(Data(next.prefix(70)))
        rejects(Data(repeating: 0, count: MatoiCatalog.limit + 1))
        rejects(try signed(2, rules, domain: Data()))
        rejects(try signed(2, rules + [rules[0]]))
        rejects(try signed(2, rules, end: 40000000))
        for (kind, value) in [("sparkle","https://localhost/feed"), ("sparkle","https://evil.example.com/feed"),
                              ("github","x/y?redirect=1"), ("cask","../app"), ("successor","https://example.org"),
                              ("command","shell")] {
            rejects(try signed(3, [["id":"org.example.Test","kind":kind,"value":value]]))
        }
        func store(_ date: Date) -> MatoiCatalogStore {
            MatoiCatalogStore(bundled: first, directory: temp, key: pub, preferences: suite, now: { date })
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
        for bad in [first, next + Data([0]), try signed(2, []), try signed(3, rules, end: 1),
                    try signed(3, rules, start: 100000)] {
            let selection = await store(later).load(using: Fixture(bad))
            precondition(selection.state == .fallback && selection.serial == 2)
        }
        let expired = await store(now.addingTimeInterval(200000)).load(using: Fixture(first))
        precondition(expired.state == .unavailable && expired.serial == nil)
        precondition(expired.unavailableIDs.contains("org.example.App"))
        let file = temp.appendingPathComponent("catalog.signed")
        try Data("damaged".utf8).write(to: file)
        let rollback = await store(now).load(using: Fixture(first))
        precondition(rollback.state == .unavailable)
        let recovery = await store(now).load(using: Fixture(next))
        precondition(recovery.serial == 2)
        let renewed = await store(later).load(using: Fixture(try signed(3, [])))
        precondition(renewed.serial == 3 && renewed.count == 0)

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
        precondition(outcomes[1].noSourceReason == .updatedElsewhere)
        precondition(outcomes[2].appStoreTrackID == 123456 && outcomes[2].noSourceReason == .appStoreNotListed)
        precondition(outcomes[3].noSourceReason == .appStoreNotListed)
        let hosts = await mock.requests.compactMap(\.host).sorted()
        precondition(hosts == ["api.github.com","itunes.apple.com"])
        if case .success = await MacRelease.resolve(repository: "example/app", fetcher: mock, arch: .x86_64) {
            preconditionFailure("wrong CPU")
        }
        await mock.useBeta()
        if case .success = await MacRelease.resolve(repository: "example/app", fetcher: mock, arch: .arm64) {
            preconditionFailure("pre-release counted")
        }
        print("Catalog signature, freshness, rollback, cache and source checks passed.")
    }
}
