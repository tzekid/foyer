import Foundation
import Security
import SwiftUI

struct RequestTitle: Decodable, Hashable, Identifiable, Sendable {
    struct Transfer: Decodable, Hashable, Sendable {
        let size, sizeLeft: Double
        let status, timeLeft, downloadId: String?
    }
    struct SeasonAvailability: Decodable, Hashable, Sendable {
        let seasonNumber: Int
        let status: Int?
    }
    struct Info: Decodable, Hashable, Sendable {
        let downloadStatus, downloadStatus4k: [Transfer]?
        let jellyfinMediaId, jellyfinMediaId4k: String?
        let seasons: [SeasonAvailability]?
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
            let existing = seasons?.first { $0.seasonNumber == season }
            if let state = existing?.status { return ![2,3,5,6].contains(state) }
            return status != 2 && status != 3
        }

        var jellyfinID: String? {
            guard let raw = jellyfinMediaId ?? jellyfinMediaId4k else { return nil }
            let id = raw.replacingOccurrences(of: "-", with: "")
            return id.count == 32 && id.allSatisfy(\.isHexDigit) ? id : nil
        }
        let status: Int?
        let tmdbId: Int?
        let mediaType: String?
        var state: String {
            switch status {
            case 2: "Pending"
            case 3: "Processing"
            case 4: "Partly available"
            case 5: "Available"
            case 6: "Blocked"
            default: "Not requested"
            }
        }
    }

    struct Season: Decodable, Hashable, Sendable { let seasonNumber: Int
        let name: String? }

    let id: Int
    let mediaType, title, name, overview, firstAirDate, releaseDate: String?
    let mediaInfo: Info?
    let seasons: [Season]?
    var label: String { title ?? name ?? "Untitled" }
    var year: String { String((releaseDate ?? firstAirDate ?? "").prefix(4)) }
}

enum DiscoverShelf: String, CaseIterable, Identifiable {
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

private struct SeerrPage: Decodable { let results: [RequestTitle] }
private struct SignIn: Codable { let origin: URL
    let cookie: String }

@MainActor @Observable
final class RequestDesk {
    private let profile: Account
    private var login: SignIn?
    private let transport: URLSession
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
        config.urlCache = nil
        transport = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        if
            SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
            let d = item as? Data
        { login = try? JSONDecoder().decode(
            SignIn.self,
            from: d
        ) }
    }

    func connect(origin: String, email: String, password: String) async throws {
        let host = try Account.parse(origin)
        #if DEBUG && targetEnvironment(simulator)
        guard host.scheme == "https" || (host.host == "127.0.0.1" && host.port == 18887) else { throw Failure("Enter an HTTPS Seerr server.") }
        #else
        guard host.scheme == "https" else { throw Failure("Enter an HTTPS Seerr server.") }
        #endif
        let url = host.appending(path: "api/v1/auth/local")
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(["email": email, "password": password])
        let (_, reply) = try await transport.data(for: r)
        guard
            let h = reply as? HTTPURLResponse, (200 ..< 300).contains(h.statusCode),
            let fields = h.allHeaderFields as? [String: String],
            let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                .first(where: { $0.name == "connect.sid" }) else { throw Failure("Sign in with a local Seerr email and password.") }
        try Task.checkCancellation()
        let auth = SignIn(origin: host, cookie: "\(cookie.name)=\(cookie.value)")
        var record = query
        record[kSecValueData as String] = try JSONEncoder().encode(auth)
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemDelete(query as CFDictionary)
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw Failure("Couldn’t save this sign-in.") }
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

    private func send(_ endpoint: String, term: String? = nil, body: Data? = nil) async throws -> Data {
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
        guard let response = reply as? HTTPURLResponse, (200 ..< 300).contains(response.statusCode) else {
            throw Failure("Seerr could not complete this action. Check your session and current requests.")
        }
        return data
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
        return try JSONDecoder().decode(RequestTitle.self, from: data)
    }

    func request(_ item: RequestTitle, season: Int?) async throws {
        guard
            let kind = item.mediaType,
            kind == "movie" || (kind == "tv" && season != nil) else { throw Failure("Select the season first.") }
        let fresh = try await detail(item)
        guard fresh.id == item.id, fresh.mediaInfo?.canRequest(kind, season: season) != false,
              season.map({ selected in fresh.seasons?.contains(where: { $0.seasonNumber == selected }) == true }) ?? true else {
            throw Failure("The availability of this title changed. Refresh before requesting it.")
        }
        try Task.checkCancellation()
        var body: [String: Any] = ["mediaId": item.id, "mediaType": kind]
        if let season { body["seasons"] = [season] }
        _ = try await send("request", body: JSONSerialization.data(withJSONObject: body))
    }
}

struct SeerrLogin: View {
    let desk: RequestDesk
    @State private var address = ""
    @State private var email = ""
    @State private var password = ""
    @State private var saving = false
    @State private var errorText: String?
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Connect Seerr").font(.title)
            Text("Use the local account on your own Seerr server. Requests stay separate from FileList.")
            TextField("https://", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Email", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Seerr password", text: $password)
            if let errorText { Text(errorText).foregroundStyle(Color.amber) }
            Button(saving ? "Connecting…" : "Sign in") {
                saving = true
                Task {
                    defer { saving = false
                        password = "" }
                    do { try await desk.connect(origin: address, email: email, password: password)
                        dismiss() } catch { errorText = explain(error) }
                }
            }.disabled(saving || password.isEmpty || address.isEmpty || email.isEmpty)
        }.buttonStyle(FoyerButton()).frame(maxWidth: 980)
    }
}

struct Requests: View {
    @Environment(Room.self) var room
    @State var term = ""
    @State private var shelf = DiscoverShelf.trending
    @State private var loading = false
    @State private var entries: [RequestTitle] = []
    @State private var failed: String?
    @State private var selected: RequestTitle?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                TextField("Search Seerr", text: $term)
                Menu(shelf.rawValue) {
                    ForEach(DiscoverShelf.allCases) { choice in
                        Button(choice.rawValue) { term = ""; shelf = choice }
                    }
                }
            }.focusSection()
            if loading { ProgressView() }
            else if entries.isEmpty && failed == nil { Text("No results for this search.") }
            if let failed { Text(failed) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    ForEach(entries, id: \.self) { item in
                        Button { selected = item } label: {
                            HStack { Text(item.label)
                                Text(item.year)
                                Spacer()
                                Text(item.mediaInfo?.state ?? "Request") }
                        }.buttonStyle(FoyerButton())
                    }
                }.padding(17)
            }
        }.frame(maxWidth: 1400)
            .task(id: shelf.rawValue + "|" + term) {
                loading = true
                defer { if !Task.isCancelled { loading = false } }
                entries = []
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                do {
                    let result = try await room.desk.search(term, shelf: shelf)
                    if !Task.isCancelled { entries = result
                        failed = nil }
                } catch { if !Task.isCancelled { failed = explain(error) }}
            }.navigationDestination(item: $selected) { item in RequestDetails(item: item, desk: room.desk) }
    }
}

struct RequestDetails: View {
    @Environment(Room.self) var room
    @State private var related: [RequestTitle] = []
    @State private var relatedChoice: RequestTitle?
    let item: RequestTitle
    let desk: RequestDesk
    @State var detail: RequestTitle?
    @State var season: Int?
    @State var confirm = false
    @State var sent = false
    @State var message: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(item.label).font(.title)
            Text(detail?.overview ?? item.overview ?? "").lineLimit(5)
            if let detail {
                Text(detail.mediaInfo?.state ?? "Not requested")
                if let progress = detail.mediaInfo?.progress {
                    ProgressView(value: progress) { Text("Downloading · " + progress.formatted(.percent.precision(.fractionLength(0)))) }
                }
                if let id = detail.mediaInfo?.jellyfinID {
                    Button("Open in Jellyfin library") { Task { await room.byID(id) } }.buttonStyle(FoyerButton())
                }
                if !related.isEmpty {
                    Menu("Recommended from Seerr") {
                        ForEach(related, id: \.self) { result in
                            Button(result.label + " · " + result.year) { relatedChoice = result }
                        }
                    }
                }
                if item.mediaType == "tv" {
                    Menu(season.map { "Season \($0)" } ?? "Choose season") {
                        ForEach(detail.seasons ?? [], id: \.seasonNumber) { s in
                            Button(s.name ?? "Season \(s.seasonNumber)") { season = s.seasonNumber }}
                    }
                }
                if detail.mediaInfo?.canRequest(item.mediaType, season: season) != false {
                    Button("Request on Seerr") { confirm = true }.buttonStyle(FoyerButton())
                        .disabled(sent || (item.mediaType == "tv" && season == nil))
                }
            } else if message == nil { ProgressView() }
            if let message { Text(message) }
        }.frame(maxWidth: 1160)
            .navigationDestination(item: $relatedChoice) { title in RequestDetails(item: title, desk: desk) }
            .task(id: item.id) { related = (try? await desk.recommendations(item)) ?? [] }
            .task {
                while !Task.isCancelled {
                    do { detail = try await desk.detail(item) } catch { message = explain(error)
                        return }
                    try? await Task.sleep(for: .seconds(detail?.mediaInfo?.progress != nil ? 6 : 30))
                }
            }
            .confirmationDialog(
                "Request " + item.label + (season.map { " · Season \($0)" } ?? "") + " on Seerr?",
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("Confirm request") {
                    guard !sent else { return }
                    sent = true
                    Task {
                        do { try await desk.request(item, season: season)
                            message = "Request sent."
                            detail = try await desk.detail(item) } catch {
                            message = "Check Seerr before sending another request." }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
