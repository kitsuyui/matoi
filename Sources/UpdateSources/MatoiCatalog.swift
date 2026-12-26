// SPDX-License-Identifier: GPL-3.0-only
#if MATOI
import CryptoKit
import Foundation

public struct CatalogRule: Identifiable, Equatable, Sendable {
    public let id, kind, value, evidence: String
}

struct MatoiCatalog: Sendable {
    static let limit = 128 * 1024
    let serial: Int
    let digest: String
    var rules = [String: CatalogRule]()
    var feeds = [String: UpdateSource]()
    var successors = [String: Int]()

    static func decode(_ data: Data) throws -> Self {
        enum Invalid: Error { case schema, rule }
        struct Document: Decodable {
            let schema, serial: Int
            let rules: [[String: String]]
        }
        guard data.count <= limit else { throw Invalid.schema }
        let doc = try JSONDecoder().decode(Document.self, from: data)
        guard doc.schema == 2, (1...Int(Int32.max)).contains(doc.serial),
              (1...512).contains(doc.rules.count),
              let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(fields.keys) == ["schema", "serial", "rules"] else { throw Invalid.schema }
        var result = Self(serial: doc.serial, digest: Data(SHA256.hash(data: data)).base64EncodedString())
        var seen = Set<String>()
        for rule in doc.rules {
            guard rule.count == 4, let id = rule["id"], let kind = rule["kind"],
                  let value = rule["value"], let evidence = rule["evidence"],
                  id.utf8.count <= 155, BundleIDSyntax.isValid(id), seen.insert(id.lowercased()).inserted,
                  value.utf8.count <= 1024, evidence.utf8.count <= 1024,
                  evidence.wholeMatch(of: /https:\/\/[a-z0-9.-]+\/[A-Za-z0-9_.\/-]*/) != nil,
                  !evidence.contains(".."), let page = URL(string: evidence), MatoiNetworkPolicy.allows(page)
            else { throw Invalid.rule }
            // Evidence is display-only. Even an approved rule cannot use it as a request URL.
            switch kind {
            case "sparkle":
                guard value.wholeMatch(of: /https:\/\/(?:persistent\.oaistatic\.com|release\.files\.ghostty\.org|pkgs\.tailscale\.com)\/[A-Za-z0-9_.\/-]+/) != nil,
                      !value.contains(".."), let url = URL(string: value), MatoiNetworkPolicy.allows(url)
                else { throw Invalid.rule }
                result.feeds[id] = .sparkle(feed: url)
            case "github":
                guard value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}/) != nil
                else { throw Invalid.rule }
                result.feeds[id] = .github(repository: value)
            case "successor":
                guard value.wholeMatch(of: /[1-9][0-9]{0,11}/) != nil, let track = Int(value),
                      page.host == "support.apple.com" else { throw Invalid.rule }
                result.successors[id] = track
            default: throw Invalid.rule
            }
            result.rules[id] = CatalogRule(id: id, kind: kind, value: value, evidence: evidence)
        }
        return result
    }
}

public struct CatalogChange: Identifiable, Sendable {
    public let id: String
    public let before, after: CatalogRule?
}

public struct CatalogReview: Identifiable, Sendable {
    public let id = UUID()
    public let serial: Int
    public let changes: [CatalogChange]

    init(from old: MatoiCatalog?, to new: MatoiCatalog) {
        serial = new.serial
        let oldRules = old?.rules ?? [:]
        changes = Set(oldRules.keys).union(new.rules.keys).sorted().compactMap { id in
            let before = oldRules[id], after = new.rules[id]
            guard before != after else { return nil }
            return CatalogChange(id: id, before: before, after: after)
        }
    }
}

public struct CatalogSelection: Sendable {
    public enum State: Sendable { case refreshed, cached, fallback, unavailable }
    public let state: State
    let catalog: MatoiCatalog?
    public let review: CatalogReview?
    public var serial: Int? { catalog?.serial }
    public var count: Int { catalog?.rules.count ?? 0 }
    public var rules: [CatalogRule] { catalog?.rules.values.sorted { $0.id < $1.id } ?? [] }
}

/// The local build and the user's last decision establish which routes can be used.
/// A server response alone cannot authorize a different route, even after a restart.
public actor MatoiCatalogStore {
    static let url = URL(string: "https://raw.githubusercontent.com/kitsuyui/matoi-catalog/main/catalog.json")!
    static let interval: TimeInterval = 86400
    private let bundled: Data
    private let file: URL
    private let now: @Sendable () -> Date
    private let defaults: UserDefaults
    private let floorKey = "catalogSelectionV2"
    private var generation = 0
    private var pending: (review: CatalogReview, catalog: MatoiCatalog, data: Data, fetched: Date)?

    public static let shared = MatoiCatalogStore(
        bundled: Bundle.main.url(forResource: "catalog", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) } ?? Data(),
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Matoi", isDirectory: true))

    init(bundled: Data, directory: URL, preferences: String? = nil,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.bundled = bundled
        self.file = directory.appendingPathComponent("catalog.json")
        self.defaults = preferences.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.now = now
    }

    private func save(_ catalog: MatoiCatalog, data: Data) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        defaults.set(["serial": catalog.serial, "digest": catalog.digest], forKey: floorKey)
    }

    /// Commit the exact bytes shown, without fetching another copy.
    public func accept(_ review: CatalogReview) throws -> CatalogSelection {
        guard let pending, pending.review.id == review.id else { throw CocoaError(.fileReadUnknown) }
        try save(pending.catalog, data: pending.data)
        self.pending = nil
        generation += 1
        return CatalogSelection(state: .refreshed, catalog: pending.catalog, review: nil)
    }

    public func load(using fetcher: any HTTPFetching) async -> CatalogSelection {
        generation += 1
        let request = generation
        let time = now()
        guard let base = try? MatoiCatalog.decode(bundled) else {
            return CatalogSelection(state: .unavailable, catalog: nil, review: nil)
        }
        let previous = try? BoundedFile.read(file, maxBytes: MatoiCatalog.limit)
        let saved = previous.flatMap { try? MatoiCatalog.decode($0.data) }
        let record = defaults.dictionary(forKey: floorKey)
        let floor = record?["serial"] as? Int ?? 0
        let newest = max(floor, base.serial)
        let digest = base.serial >= floor ? base.digest : record?["digest"] as? String
        func matches(_ catalog: MatoiCatalog) -> Bool {
            catalog.serial == newest && catalog.digest == digest
        }
        let approved = saved.flatMap { matches($0) ? $0 : nil }
        let active = approved ?? (matches(base) ? base : nil)
        func fallback() -> CatalogSelection {
            CatalogSelection(state: active == nil ? .unavailable : .fallback, catalog: active, review: nil)
        }
        func recent(_ date: Date) -> Bool {
            (0..<Self.interval).contains(time.timeIntervalSince(date))
        }
        if let pending, recent(pending.fetched) {
            return CatalogSelection(state: active == nil ? .unavailable : .cached, catalog: active, review: pending.review)
        }
        pending = nil
        if let previous, let approved, recent(previous.modified) {
            return CatalogSelection(state: .cached, catalog: approved, review: nil)
        }
        do {
            let wire = try await fetcher.fetch(Self.url, maxBytes: MatoiCatalog.limit,
                                               accept: nil, userAgent: nil, allowedRedirectHosts: [])
            guard request == generation, !Task.isCancelled else { return fallback() }
            let candidate = try MatoiCatalog.decode(wire)
            if !matches(candidate) {
                guard candidate.serial > newest else { return fallback() }
                // With a lost local copy, require review of every incoming rule.
                let review = CatalogReview(from: active, to: candidate)
                if !review.changes.isEmpty {
                    pending = (review, candidate, wire, time)
                    return CatalogSelection(state: active == nil ? .unavailable : .cached, catalog: active, review: review)
                }
                // A metadata refresh must not jump the counter arbitrarily far ahead.
                guard candidate.serial == newest + 1 else { return fallback() }
            }
            try save(candidate, data: wire)
            return CatalogSelection(state: .refreshed, catalog: candidate, review: nil)
        } catch {
            return fallback()
        }
    }
}

/// A stable release must advertise a disk image for this CPU. Only the
/// numeric tag is compared. Asset URLs from the response are never opened.
enum MacRelease {
    static func resolve(repository: String, fetcher: any HTTPFetching, arch: HostEnvironment.Arch)
        async -> Result<UpdateOffer, RefusalReason> {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String }
            let draft, prerelease: Bool
            let tag_name: String
            let assets: [Asset]
        }
        guard repository.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}/) != nil,
              let api = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            return .failure(.invalidSource("repository"))
        }
        do {
            let data = try await fetcher.fetch(api, maxBytes: 512 * 1024, accept: "application/vnd.github+json",
                                               userAgent: nil, allowedRedirectHosts: [])
            let release = try JSONDecoder().decode(Release.self, from: data)
            let suffix = arch == .arm64 ? "-arm64.dmg" : "-x64.dmg"
            guard !release.draft, !release.prerelease,
                  release.tag_name.wholeMatch(of: /v?[0-9]{1,9}(?:\.[0-9]{1,9}){1,4}/) != nil,
                  release.assets.contains(where: { $0.name.hasSuffix(suffix) }) else {
                return .failure(.noCompatibleItem)
            }
            let version = String(release.tag_name.drop(while: { $0 == "v" }))
            return .success(UpdateOffer(displayVersion: version, downloadURL: api, format: .unknown,
                                        source: .github(repository: repository)))
        } catch let failure as FetchError { return .failure(failure.refusal) }
        catch { return .failure(.malformedFeed("GitHub release")) }
    }
}
#endif
