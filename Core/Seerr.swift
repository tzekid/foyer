import Foundation
import Security
import Observation

struct RequestTitle: Decodable, Hashable, Identifiable, Sendable {
    struct Genre: Decodable, Hashable, Sendable {
        let id: Int?
        let name: String?
    }

    struct Transfer: Decodable, Hashable, Sendable {
        let size, sizeLeft: Double
        let status, timeLeft, downloadId: String?
    }

    struct SeasonAvailability: Decodable, Hashable, Sendable {
        let seasonNumber: Int
        let status: Int?
    }

    struct SeasonRequest: Decodable, Hashable, Sendable {
        let status: Int?
        let is4k: Bool?
        let seasons: [SeasonAvailability]?
    }

    struct Info: Decodable, Hashable, Sendable {
        let requests: [SeasonRequest]?
        let downloadStatus, downloadStatus4k: [Transfer]?
        let jellyfinMediaId, jellyfinMediaId4k: String?
        let seasons: [SeasonAvailability]?
        let status: Int?
        let tmdbId: Int?
        let mediaType: String?

        var progress: Double? {
            let jobs = (downloadStatus ?? []) + (downloadStatus4k ?? [])
            var ids = Set<String>()
            let items = jobs.filter { $0.size > 0 && ($0.downloadId.map { ids.insert($0).inserted } ?? true) }
            let total = items.reduce(0) { $0 + $1.size }
            guard total > 0 else { return nil }
            let remaining = items.reduce(0) { $0 + min($1.size, max(0, $1.sizeLeft)) }
            return 1 - remaining / total
        }

        func canRequest(_ type: String?, season: Int?) -> Bool {
            if status == 6 || status == 5 { return false }
            if type == "movie" { return status != 2 && status != 3 }
            guard type == "tv", let season else { return false }
            return seasonStatus(season) == .open
        }

        var jellyfinID: String? {
            guard let raw = jellyfinMediaId ?? jellyfinMediaId4k else { return nil }
            let id = raw.replacingOccurrences(of: "-", with: "")
            return id.count == 32 && id.allSatisfy(\.isHexDigit) ? id : nil
        }

        static func statusLabel(_ code: Int?) -> String {
            switch code {
            case 2: "Pending"
            case 3: "Processing"
            case 4: "Partly available"
            case 5: "Available"
            case 6: "Blocked"
            default: "Not requested"
            }
        }

        var state: String { Self.statusLabel(status) }

        enum SeasonStatus: String {
            case open = "Not requested"
            case pending = "Pending"
            case processing = "Processing"
            case partial = "Partly available"
            case available = "Available"
            case blocked = "Blocked"
            case failed = "Request failed"
            case unavailable = "Unavailable"
        }

        func seasonStatus(_ season: Int) -> SeasonStatus {
            if status == 6 { return .blocked }
            if status == 5 { return .available }
            let recorded = seasons?.first { $0.seasonNumber == season }?.status
            if recorded == 5 { return .available }
            if recorded == 6 { return .blocked }
            if recorded == 4 { return .partial }

            // Seerr excludes only declined and completed requests when deduplicating.
            // A failed request still blocks a new one. Request and media codes differ.
            let existing = (requests ?? []).filter { $0.is4k != true && $0.status != 3 && $0.status != 5 }
            if let match = existing.first(where: { $0.seasons?.contains(where: { $0.seasonNumber == season }) == true }) {
                switch match.status {
                case 1: return .pending
                case 2: return .processing
                case 4: return .failed
                default: return .unavailable
                }
            }
            // Don't infer another season's status from a show-wide flag.
            let hasDetails = seasons?.isEmpty == false || existing.contains { $0.seasons?.isEmpty == false }
            switch recorded ?? (hasDetails ? nil : status) {
            case 2: return .pending
            case 3: return .processing
            case nil, 1, 7: return .open
            case 4 where recorded == nil: return .open
            default: return .unavailable
            }
        }

        func seasonState(_ season: Int) -> String { seasonStatus(season).rawValue }

        func unavailableReason(for type: String?, season: Int?) -> String? {
            guard !canRequest(type, season: season) else { return nil }
            if type == "tv", let season {
                let name = season == 0 ? "Specials" : "Season \(season)"
                switch seasonStatus(season) {
                case .failed: return "The request for \(name) failed. Check it in Seerr before trying again."
                case .available: return "\(name) is already in your library."
                case .partial: return "\(name) is partly available. Seerr won’t accept another request for it."
                case .processing: return "Seerr is already processing \(name)."
                case .pending: return "\(name) is already requested and awaiting approval."
                case .blocked: return "This series is blocked on Seerr."
                default: return "\(name) isn’t available to request right now."
                }
            }
            switch status {
            case 5: return "Already in your Jellyfin library."
            case 3: return "Seerr is already processing this request."
            case 2: return "Already requested and awaiting approval."
            case 6: return "This title is blocked on Seerr."
            default: return "This title isn’t available to request right now."
            }
        }
    }

    struct Season: Decodable, Hashable, Sendable {
        let seasonNumber: Int
        let name: String?
        let episodeCount: Int?
        let airDate: String?
        let overview: String?
        let posterPath: String?

        var displayName: String {
            if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
            return seasonNumber == 0 ? "Specials" : "Season \(seasonNumber)"
        }

        var airYear: String? {
            let prefix = String((airDate ?? "").prefix(4))
            return prefix.count == 4 && prefix.allSatisfy(\.isNumber) ? prefix : nil
        }
    }

    let id: Int
    fileprivate(set) var mediaType: String?
    let title, name, overview, firstAirDate, releaseDate: String?
    let posterPath, backdropPath: String?
    let voteAverage: Double?
    let runtime, numberOfSeasons, numberOfEpisodes: Int?
    let episodeRunTime: [Int]?
    let genres: [Genre]?
    let mediaInfo: Info?
    let seasons: [Season]?

    var key: String { (mediaType ?? "title") + ":" + String(id) }
    var isSeries: Bool { mediaType == "tv" }
    var kindLabel: String { isSeries ? "Series" : "Movie" }
    var label: String { title ?? name ?? "Untitled" }
    var year: String { String((releaseDate ?? firstAirDate ?? "").prefix(4)) }

    var posterURL: String? {
        guard let raw = posterPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") {
            let tail = raw.dropFirst()
            guard !tail.isEmpty, tail.count <= 120, !raw.contains(".."),
                  tail.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") })
            else { return nil }
            return "https://image.tmdb.org/t/p/w500" + raw
        }
        return raw.hasPrefix("https://") ? raw : nil
    }

    var ratingLabel: String? {
        guard let voteAverage, voteAverage > 0, voteAverage <= 10 else { return nil }
        return String(format: "★ %.1f", voteAverage)
    }

    var runtimeLabel: String? {
        if let runtime, runtime > 0 { return minutes(Double(runtime) * 60) }
        if isSeries, let first = episodeRunTime?.first, first > 0 {
            return minutes(Double(first) * 60) + " per episode"
        }
        return nil
    }

    var genreSummary: String? {
        let names = (genres ?? []).compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.prefix(3).joined(separator: " · ")
    }

    var sortedSeasons: [Season] {
        (seasons ?? []).filter { $0.episodeCount != 0 }.sorted { lhs, rhs in
            let l = lhs.seasonNumber == 0 ? Int.max : lhs.seasonNumber
            let r = rhs.seasonNumber == 0 ? Int.max : rhs.seasonNumber
            return l < r
        }
    }

    var seasonCountLabel: String? {
        guard isSeries else { return nil }
        let count = numberOfSeasons ?? sortedSeasons.filter { $0.seasonNumber > 0 }.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 season" : "\(count) seasons"
    }

    var factsLine: String {
        [year.isEmpty ? nil : year, kindLabel, seasonCountLabel, runtimeLabel]
            .compactMap { $0 }
            .joined(separator: "   ·   ")
    }

    var cleanOverview: String? {
        guard let overview else { return nil }
        let trimmed = overview.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum DiscoverShelf: String, CaseIterable, Identifiable, Sendable {
    case trending = "Trending", movies = "Movies", tv = "Series", upcoming = "Coming soon"
    var id: String { rawValue }
    var route: String {
        switch self {
        case .trending: "discover/trending"
        case .movies: "discover/movies"
        case .tv: "discover/tv"
        case .upcoming: "discover/movies/upcoming"
        }
    }
}

enum SeerrSubmitOutcome: Sendable {
    case sent
    case rejected(String, shouldRefresh: Bool)
    case uncertain(String)
}

private struct SeerrPage: Decodable { let results: [RequestTitle] }
private struct SignIn: Codable {
    let origin: URL
    let cookie: String
}

private enum SeerrHTTPStatus: Error {
    case status(Int)
}

@MainActor @Observable
final class RequestDesk {
    private let profile: Account
    private var login: SignIn?
    private let transport: URLSession
    private var activeSubmissions = Set<String>()
    var connected: Bool { login != nil }
    var hostname: String { login?.origin.host ?? "" }
    var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.example.foyer.seerr",
            kSecAttrAccount as String: profile.id
        ]
    }

    init(_ p: Account) {
        profile = p
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        transport = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        if
            SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
            let d = item as? Data
        {
            login = try? JSONDecoder().decode(SignIn.self, from: d)
        }
    }

    func connect(origin: String, email: String, password: String) async throws {
        let host = try Account.parse(origin)
        #if DEBUG && targetEnvironment(simulator)
            guard host.scheme == "https" || (host.host == "127.0.0.1" && host.port == 18887) else {
                throw Failure("Enter an HTTPS Seerr server.")
            }
        #else
            guard host.scheme == "https" else { throw Failure("Enter an HTTPS Seerr server.") }
        #endif
        let cleanedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedEmail.isEmpty else { throw Failure("Enter your Seerr email address.") }
        let url = host.appending(path: "api/v1/auth/local")
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(["email": cleanedEmail, "password": password])
        let (_, reply) = try await transport.data(for: r)
        guard let h = reply as? HTTPURLResponse else {
            throw Failure("Seerr did not return a valid response. Check the server address.")
        }
        guard (200 ..< 300).contains(h.statusCode) else {
            switch h.statusCode {
            case 401: throw Failure("Check your local Seerr email and password.")
            case 403: throw Failure("This account isn’t allowed to sign in locally on Seerr.")
            default: throw Failure("Sign in with a local Seerr email and password.")
            }
        }
        guard
            let fields = h.allHeaderFields as? [String: String],
            let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                .first(where: { $0.name == "connect.sid" })
        else { throw Failure("Sign in with a local Seerr email and password.") }
        try Task.checkCancellation()
        let auth = SignIn(origin: host, cookie: "\(cookie.name)=\(cookie.value)")
        var record = query
        record[kSecValueData as String] = try JSONEncoder().encode(auth)
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemDelete(query as CFDictionary)
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else {
            throw Failure("Couldn’t save this sign-in.")
        }
        login = auth
    }

    func disconnect() async {
        let auth = login
        login = nil
        SecItemDelete(query as CFDictionary)
        if let auth {
            var r = URLRequest(url: auth.origin.appending(path: "api/v1/auth/logout"))
            r.httpMethod = "POST"
            r.setValue(auth.cookie, forHTTPHeaderField: "Cookie")
            _ = try? await transport.data(for: r)
        }
    }

    private func sendRaw(_ endpoint: String, term: String? = nil, body: Data? = nil) async throws -> Data {
        guard let login else { throw Failure("Connect Seerr in Settings.") }
        var url = login.origin.appending(path: "api/v1/" + endpoint)
        if let term { url = url.appending(queryItems: [.init(name: "query", value: term)]) }
        var r = URLRequest(url: url)
        r.setValue(login.cookie, forHTTPHeaderField: "Cookie")
        if let body {
            r.httpMethod = "POST"
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, reply) = try await transport.data(for: r)
        guard let response = reply as? HTTPURLResponse else {
            throw Failure("Seerr did not respond cleanly. Try again shortly.")
        }
        guard (200 ..< 300).contains(response.statusCode) else {
            throw SeerrHTTPStatus.status(response.statusCode)
        }
        return data
    }

    private func mapStatus(_ code: Int) -> Failure {
        switch code {
        case 401: return Failure("Your Seerr session expired. Reconnect Seerr in Settings.")
        case 403: return Failure("This Seerr account doesn’t have permission for this action.")
        case 404, 410: return Failure("Seerr couldn’t find this title. Return to search for current results.")
        case 409: return Failure("This title or season is already requested or available on Seerr.")
        default: return Failure("Seerr could not complete this action. Check your session and current requests.")
        }
    }

    private func send(_ endpoint: String, term: String? = nil, body: Data? = nil) async throws -> Data {
        do {
            return try await sendRaw(endpoint, term: term, body: body)
        } catch SeerrHTTPStatus.status(let code) {
            throw mapStatus(code)
        }
    }

    func search(_ term: String, shelf: DiscoverShelf = .trending) async throws -> [RequestTitle] {
        let data = try await send(term.isEmpty ? shelf.route : "search", term: term.isEmpty ? nil : term)
        return try JSONDecoder().decode(SeerrPage.self, from: data).results
            .filter { $0.mediaType == "movie" || $0.mediaType == "tv" }
    }

    func recommendations(_ item: RequestTitle) async throws -> [RequestTitle] {
        let route = item.mediaType == "tv" ? "tv" : "movie"
        let data = try await send(route + "/" + String(item.id) + "/recommendations")
        return try JSONDecoder().decode(SeerrPage.self, from: data).results.filter {
            $0.mediaType == "movie" || $0.mediaType == "tv"
        }
    }

    func detail(_ item: RequestTitle) async throws -> RequestTitle {
        let data = try await send((item.mediaType == "tv" ? "tv/" : "movie/") + String(item.id))
        var current = try JSONDecoder().decode(RequestTitle.self, from: data)
        // The movie and TV detail endpoints infer the type from the route.
        if current.mediaType == nil { current.mediaType = item.mediaType }
        guard current.id == item.id, current.mediaType == item.mediaType else {
            throw Failure("Seerr returned details for another title. Try again.")
        }
        return current
    }

    /// Distinguishes pre-submission checks and deterministic server refusals from ambiguous POST failures
    /// so viewers can safely retry pre-check errors without weakening duplicate-request protection.
    func submit(_ item: RequestTitle, season: Int?) async -> SeerrSubmitOutcome {
        guard
            let kind = item.mediaType,
            kind == "movie" || (kind == "tv" && season != nil)
        else { return .rejected("Select a season first.", shouldRefresh: false) }

        let submissionKey = item.key + "|" + String(season ?? -1)
        guard activeSubmissions.insert(submissionKey).inserted else {
            return .rejected("This request is already being sent.", shouldRefresh: false)
        }
        defer { activeSubmissions.remove(submissionKey) }

        let fresh: RequestTitle
        do {
            fresh = try await detail(item)
        } catch {
            if Task.isCancelled { return .rejected("Request cancelled before sending.", shouldRefresh: false) }
            return .rejected(explain(error) + " Nothing was requested.", shouldRefresh: false)
        }

        guard fresh.mediaInfo?.canRequest(kind, season: season) != false,
              season.map({ selected in fresh.sortedSeasons.contains(where: { $0.seasonNumber == selected }) }) ?? true
        else {
            return .rejected("The availability of this title changed. Refreshing current status.", shouldRefresh: true)
        }

        guard !Task.isCancelled else {
            return .rejected("Request cancelled before sending.", shouldRefresh: false)
        }

        let payload: Data
        do {
            var body: [String: Any] = ["mediaId": item.id, "mediaType": kind]
            if let season { body["seasons"] = [season] }
            payload = try JSONSerialization.data(withJSONObject: body)
        } catch {
            return .rejected("Couldn’t prepare this request. Nothing was sent.", shouldRefresh: false)
        }

        do {
            _ = try await sendRaw("request", body: payload)
            return .sent
        } catch SeerrHTTPStatus.status(let code) {
            switch code {
            case 401:
                return .rejected("Your Seerr session expired. Reconnect Seerr in Settings.", shouldRefresh: false)
            case 403:
                return .rejected("This Seerr account doesn’t have permission to request this title.", shouldRefresh: false)
            case 404, 410:
                return .rejected("This title is no longer available on Seerr.", shouldRefresh: false)
            case 409:
                return .rejected("Already requested or available on Seerr. Updating status.", shouldRefresh: true)
            case 400, 422:
                return .rejected("Seerr couldn’t accept that selection. Review the season and try again.", shouldRefresh: true)
            default:
                return .uncertain("Couldn’t confirm whether Seerr saved this request. Check status before trying again.")
            }
        } catch {
            return .uncertain("Couldn’t confirm whether Seerr saved this request. Check status before trying again.")
        }
    }
}
