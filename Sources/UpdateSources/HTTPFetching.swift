// Modified for Matoi on 2026-12-26. See NOTICE (GPL-3.0-only).
import Foundation

public enum FetchLimits {
    public static let feedBytes = 4 * 1024 * 1024
    /// The single GitHub release record Patched reads about itself.
    public static let releaseBytes = 256 * 1024
    /// Apple's public OS version feed (gdmf.apple.com), about 90 KB in November 2026.
    public static let macOSFeedBytes = 1024 * 1024
    public static let caskIndexBytes = 64 * 1024 * 1024
    public static let timeout: TimeInterval = 20
    public static let concurrency = 6
}

public enum FetchError: Error, Sendable, Equatable {
    case insecureScheme(String)
    case insecureRedirect(String)
    case tooLarge
    case http(Int)
    case transport(String)
    /// The request never reached a server: see `FetchError.offlineCodes`.
    case offline(String)

    /// URLSession failures that mean "no usable connection", not "the server answered badly".
    public static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
        .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]

    /// Classifies a URLSession error: offline for the codes above, transport for anything else.
    public static func classify(_ error: Error) -> FetchError {
        if let url = error as? URLError, offlineCodes.contains(url.code) { return .offline(url.localizedDescription) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, offlineCodes.contains(URLError.Code(rawValue: ns.code)) { return .offline(ns.localizedDescription) }
        return .transport(ns.localizedDescription)
    }

    public var refusal: RefusalReason {
        switch self {
        case .insecureScheme(let u): return .insecureFeed(u)
        case .insecureRedirect(let u): return .insecureRedirect(u)
        case .tooLarge: return .tooLarge
        case .http(let code): return .network("HTTP \(code)")
        case .transport(let detail): return .network(detail)
        case .offline(let detail): return .offline(detail)
        }
    }
}

public protocol HTTPFetching: Sendable {
    #if MATOI
    func caskIndex(ifNoneMatch tag: String?) async throws -> (data: Data?, tag: String?)
    #endif
    func fetch(_ url: URL, maxBytes: Int) async throws -> Data
    /// As `fetch(_:maxBytes:)`, with `Accept` and `User-Agent` set (the only headers that can be chosen) and, when
    /// `allowedRedirectHosts` is given, redirects limited to those hosts (any other redirect fails the request).
    /// Fetchers that do not care about headers need not implement it.
    func fetch(_ url: URL, maxBytes: Int, accept: String?, userAgent: String?, allowedRedirectHosts: Set<String>?) async throws -> Data
}

extension HTTPFetching {
    #if MATOI
    public func caskIndex(ifNoneMatch tag: String?) async throws -> (data: Data?, tag: String?) {
        (try await fetch(CaskIndexProvider.url, maxBytes: FetchLimits.caskIndexBytes), nil)
    }
    #endif
    public func fetch(_ url: URL, maxBytes: Int, accept: String?, userAgent: String?, allowedRedirectHosts: Set<String>?) async throws -> Data {
        try await fetch(url, maxBytes: maxBytes)
    }
}

/// Redirects may only stay on https. A pure function so it can be tested without a network.
public enum HTTPSRedirectPolicy {
    public static func decide(_ proposed: URLRequest, allowedHosts: Set<String>? = nil) -> URLRequest? {
        guard let url = proposed.url, url.isHTTPS else { return nil }
        if let allowedHosts, !allowedHosts.contains(url.host?.lowercased() ?? "") { return nil }
        return proposed
    }
}

#if MATOI
/// Limits metadata requests to HTTPS DNS names on the standard TLS port.
/// This validates URL syntax only. It cannot establish where DNS resolves.
public enum MatoiNetworkPolicy {
    public static func allows(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              url.port == nil || url.port == 443,
              let rawHost = components.host
        else { return false }

        let host = rawHost.lowercased()
        guard host != "localhost", !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !host.hasSuffix(".internal"), !host.hasSuffix(".home.arpa"), host.utf8.count <= 253,
              !host.isEmpty, !host.contains(":") else { return false }
        guard !host.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == 46 }) else { return false }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let suffix = labels.last,
              suffix.utf8.allSatisfy({ (97...122).contains($0) }) else { return false }
        return labels.allSatisfy { label in
            guard !label.isEmpty, label.utf8.count <= 63,
                  label.first != "-", label.last != "-" else { return false }
            return label.utf8.allSatisfy { byte in
                (byte >= 97 && byte <= 122) ||
                (byte >= 48 && byte <= 57) || byte == 45
            }
        }
    }
}
#endif

final class HTTPSOnlyRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowedHosts: Set<String>?
    init(allowedHosts: Set<String>? = nil) { self.allowedHosts = allowedHosts }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let proposed = HTTPSRedirectPolicy.decide(request, allowedHosts: allowedHosts)
        #if MATOI
        guard let proposed, let url = proposed.url, MatoiNetworkPolicy.allows(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(proposed)
        #else
        completionHandler(proposed)
        #endif
    }

    #if MATOI
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Leave server trust evaluation to the OS. Supply no passwords or client identity.
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    #endif
}

/// https-only, ephemeral (no cache, no cookies), size-capped fetcher with a generic User-Agent.
public struct URLSessionFetcher: HTTPFetching {
    #if MATOI
    public static let userAgent = "Matoi"
    #else
    public static let userAgent = "Patched"
    #endif
    private let session: URLSession

    public init() { self.init(configuration: .ephemeral) }

    /// Applies the same hardening to the given configuration (tests pass one with a stub `URLProtocol`).
    public init(configuration config: URLSessionConfiguration) {
        config.timeoutIntervalForRequest = FetchLimits.timeout
        config.timeoutIntervalForResource = FetchLimits.timeout * 6
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        #if MATOI
        config.urlCredentialStorage = nil
        #endif
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
    }

    public func fetch(_ url: URL, maxBytes: Int) async throws -> Data {
        try await fetch(url, maxBytes: maxBytes, accept: nil, userAgent: nil, allowedRedirectHosts: nil)
    }

    public func fetch(_ url: URL, maxBytes: Int, accept: String?, userAgent: String?, allowedRedirectHosts: Set<String>?) async throws -> Data {
        let response = try await read(url, maxBytes: maxBytes, accept: accept, userAgent: userAgent,
                                      allowedRedirectHosts: allowedRedirectHosts, etag: nil)
        guard let data = response.data else { throw FetchError.http(304) }
        return data
    }

    #if MATOI
    public func caskIndex(ifNoneMatch tag: String?) async throws -> (data: Data?, tag: String?) {
        try await read(CaskIndexProvider.url, maxBytes: FetchLimits.caskIndexBytes, accept: nil, userAgent: nil,
                       allowedRedirectHosts: [], etag: tag)
    }
    #endif

    private func read(_ url: URL, maxBytes: Int, accept: String?, userAgent: String?,
                      allowedRedirectHosts: Set<String>?, etag: String?) async throws -> (data: Data?, tag: String?) {
        guard url.isHTTPS else { throw FetchError.insecureScheme(url.absoluteString) }
        #if MATOI
        try Task.checkCancellation()
        // A lookup includes a batch of bundle IDs. Do not redirect it to another host.
        let allowedRedirectHosts: Set<String>? = url.host?.lowercased() == "itunes.apple.com"
            ? ["itunes.apple.com"] : allowedRedirectHosts
        guard MatoiNetworkPolicy.allows(url) else { throw FetchError.insecureScheme(url.absoluteString) }
        #endif
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: FetchLimits.timeout)
        #if MATOI
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        #else
        request.setValue(userAgent ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
        #endif
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: HTTPSOnlyRedirectGuard(allowedHosts: allowedRedirectHosts))
            guard let http = response as? HTTPURLResponse else { throw FetchError.transport("non-HTTP response") }
            if http.statusCode == 304, let etag { return (nil, etag) }
            if (300..<400).contains(http.statusCode) { throw FetchError.insecureRedirect(http.value(forHTTPHeaderField: "Location") ?? url.absoluteString) }
            guard http.statusCode == 200 else { throw FetchError.http(http.statusCode) }
            if http.expectedContentLength > Int64(maxBytes) { throw FetchError.tooLarge }
            var data = Data(), chunk = [UInt8]()
            chunk.reserveCapacity(65_536)
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count == 65_536 {
                    data.append(contentsOf: chunk); chunk.removeAll(keepingCapacity: true)
                    if data.count > maxBytes { throw FetchError.tooLarge }
                }
            }
            data.append(contentsOf: chunk)
            if data.count > maxBytes { throw FetchError.tooLarge }
            return (data, http.value(forHTTPHeaderField: "ETag"))
        } catch let error as FetchError {
            throw error
        } catch {
            throw FetchError.classify(error)
        }
    }
}
