// SPDX-License-Identifier: GPL-3.0-only
#if MATOI
import CryptoKit
import Foundation

/// An authenticated, declarative set of exceptions. No scripts or install instructions.
struct MatoiCatalog: Sendable {
    static let publicKey = Data(base64Encoded: "YOgCUgwurjRVimW1gC+SiAdvbCVBSKcXRuy/aCHFQus=")!
    static let limit = 128 * 1024
    static let domain = Data("matoi-catalog-v1\n".utf8)
    let serial: Int
    let issued: Date
    let expires: Date
    let digest: String
    var feeds = [String: UpdateSource]()
    var successors = [String: Int]()
    var managed = Set<String>()
    var ids: Set<String> { Set(feeds.keys).union(successors.keys).union(managed) }

    func current(at time: Date) -> Bool { issued <= time && time < expires }

    // Authenticate the exact bytes before parsing. An expired but authentic file
    // still sets a serial floor, never a usable mapping.
    static func decode(_ wire: Data, key: Data) throws -> Self {
        enum Invalid: Error { case signature, schema, rule }
        guard wire.count > 89, wire.count <= limit, wire[wire.startIndex + 88] == 10,
              let sig = Data(base64Encoded: wire.prefix(88)), sig.count == 64 else { throw Invalid.signature }
        let payload = Data(wire.dropFirst(89))
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        guard verifier.isValidSignature(sig, for: domain + payload) else { throw Invalid.signature }
        struct Document: Decodable {
            let schema, serial: Int
            let issued, expires: String
            let rules: [[String: String]]
        }
        let doc = try JSONDecoder().decode(Document.self, from: payload)
        let iso = ISO8601DateFormatter()
        guard doc.schema == 1, (1...Int(Int32.max)).contains(doc.serial), doc.rules.count <= 512,
              let fields = try JSONSerialization.jsonObject(with: payload) as? [String: Any], fields.count == 5,
              let issued = iso.date(from: doc.issued), let expires = iso.date(from: doc.expires),
              issued < expires, expires.timeIntervalSince(issued) <= 366 * 86400 else { throw Invalid.schema }
        var result = Self(serial: doc.serial, issued: issued, expires: expires,
                          digest: Data(SHA256.hash(data: payload)).base64EncodedString())
        var seen = Set<String>()
        for rule in doc.rules {
            guard rule.count == 3, let id = rule["id"], let value = rule["value"],
                  value.utf8.count <= 1024, id.utf8.count <= 155, BundleIDSyntax.isValid(id),
                  seen.insert(id.lowercased()).inserted else { throw Invalid.rule }
            switch rule["kind"] {
            case "sparkle":
                guard value.wholeMatch(of: /https:\/\/(?:persistent\.oaistatic\.com|release\.files\.ghostty\.org|pkgs\.tailscale\.com)\/[A-Za-z0-9_.\/-]+/) != nil,
                      !value.contains(".."), let url = URL(string: value), MatoiNetworkPolicy.allows(url)
                else { throw Invalid.rule }
                result.feeds[id] = .sparkle(feed: url)
            case "github":
                guard value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}/) != nil
                else { throw Invalid.rule }
                result.feeds[id] = .github(repository: value)
            case "cask":
                guard value.wholeMatch(of: /[a-z0-9][a-z0-9@+._-]{0,127}/) != nil else { throw Invalid.rule }
                result.feeds[id] = .homebrewCask(token: value)
            case "successor":
                guard value.wholeMatch(of: /[1-9][0-9]{0,11}/) != nil, let track = Int(value)
                else { throw Invalid.rule }
                result.successors[id] = track
            case "noSource" where value.isEmpty: result.managed.insert(id)
            default: throw Invalid.rule
            }
        }
        return result
    }
}

public struct CatalogSelection: Sendable {
    public enum State: Sendable { case refreshed, cached, fallback, unavailable }
    public let state: State
    let catalog: MatoiCatalog?
    let unavailableIDs: Set<String>
    public var serial: Int? { catalog?.serial }
    public var expires: Date? { catalog?.expires }
    public var count: Int { catalog?.ids.count ?? 0 }
}

/// One bounded file in Application Support, outside purgeable caches. Recheck
/// both the bundled baseline and disk copy on each scan, including offline.
public actor MatoiCatalogStore {
    static let url = URL(string: "https://raw.githubusercontent.com/kitsuyui/matoi-catalog/main/catalog.signed")!
    static let interval: TimeInterval = 86400
    private let bundled: Data
    private let key: Data
    private let file: URL
    private let now: @Sendable () -> Date
    private let defaults: UserDefaults
    private let floorKey = "signedCatalogFloorV1"
    private var generation = 0

    public static let shared = MatoiCatalogStore(
        bundled: Bundle.main.url(forResource: "catalog", withExtension: "signed")
            .flatMap { try? Data(contentsOf: $0) } ?? Data(),
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Matoi", isDirectory: true))

    init(bundled: Data, directory: URL, key: Data = MatoiCatalog.publicKey,
         preferences: String? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.bundled = bundled
        self.file = directory.appendingPathComponent("catalog.signed")
        self.defaults = preferences.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.key = key
        self.now = now
    }

    public func load(using fetcher: any HTTPFetching) async -> CatalogSelection {
        generation += 1
        let request = generation
        let time = now()
        let base = try? MatoiCatalog.decode(bundled, key: key)
        let previous = try? BoundedFile.read(file, maxBytes: MatoiCatalog.limit)
        let saved = previous.flatMap { try? MatoiCatalog.decode($0.data, key: key) }
        let record = defaults.dictionary(forKey: floorKey)
        let floor = record?["serial"] as? Int ?? 0
        let newest = max(floor, base?.serial ?? 0, saved?.serial ?? 0)
        let digest = floor == newest ? record?["digest"] as? String :
            (base?.serial == newest ? base?.digest : saved?.digest)
        func allowed(_ catalog: MatoiCatalog) -> Bool {
            catalog.serial > newest || (catalog.serial == newest && catalog.digest == digest)
        }
        let best = [saved, base].compactMap { $0 }.first(where: allowed)
        func fallback() -> CatalogSelection {
            if let best, best.current(at: now()) {
                return CatalogSelection(state: .fallback, catalog: best, unavailableIDs: [])
            }
            let ids = (base?.ids ?? []).union(saved?.ids ?? [])
            return CatalogSelection(state: .unavailable, catalog: nil, unavailableIDs: ids)
        }
        if let previous, let saved, allowed(saved), saved.current(at: time),
           (0..<Self.interval).contains(time.timeIntervalSince(previous.modified)) {
            return CatalogSelection(state: .cached, catalog: saved, unavailableIDs: [])
        }
        do {
            let wire = try await fetcher.fetch(Self.url, maxBytes: MatoiCatalog.limit,
                                               accept: nil, userAgent: nil, allowedRedirectHosts: [])
            let candidate = try MatoiCatalog.decode(wire, key: key)
            guard request == generation, !Task.isCancelled, allowed(candidate),
                  candidate.current(at: now()) else { return fallback() }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try wire.write(to: file, options: .atomic)
            defaults.set(["serial": candidate.serial, "digest": candidate.digest], forKey: floorKey)
            return CatalogSelection(state: .refreshed, catalog: candidate, unavailableIDs: [])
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
