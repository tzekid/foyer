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
        let current = try JSONDecoder().decode(RequestTitle.self, from: data)
        guard current.id == item.id else { throw Failure("Seerr returned details for another title. Try again.") }
        return current
    }

    func request(_ item: RequestTitle, season: Int?) async throws {
        guard
            let kind = item.mediaType,
            kind == "movie" || (kind == "tv" && season != nil) else { throw Failure("Select the season first.") }
        let fresh = try await detail(item)
        guard fresh.mediaInfo?.canRequest(kind, season: season) != false,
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
            Text("Connect Seerr").font(.system(size: 59, weight: .medium, design: .serif))
            Text("Use your Seerr account to request movies and shows from Find.")
                .foregroundStyle(TheatreTheme.secondaryText).font(.system(size: 29))
            TheatreField(title: "https://", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TheatreField(title: "Email", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TheatreField(title: "Seerr password", text: $password, secure: true)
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
        }.buttonStyle(TheatrePrimaryButtonStyle()).frame(maxWidth: 980)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(EmptyStage())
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
    @State private var retry = 0
    @State private var completed: String?
    private var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var key: String { shelf.rawValue + "|" + query + "|\(retry)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 24) {
                Text("Seerr").font(.system(size: 46, weight: .bold))
                TheatreField(title: "Search movies and series", text: $term).autocorrectionDisabled()
                if !query.isEmpty {
                    Button("Clear") { term = "" }
                }
                Menu(query.isEmpty ? shelf.rawValue : "Browse") {
                    ForEach(DiscoverShelf.allCases) { choice in
                        Button(choice.rawValue) { term = ""; shelf = choice }
                    }
                }
            }.buttonStyle(TheatreGlassButtonStyle()).padding(.horizontal, 24).focusSection()
            if let failed {
                Text(failed).font(.body).foregroundStyle(Color.amber)
                Button("Try again") { retry += 1 }.buttonStyle(TheatreGlassButtonStyle())
            } else if loading || completed != key {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView("No titles found", systemImage: "magnifyingglass",
                                       description: Text("Try a different title or browse another category."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(entries, id: \.self) { item in
                            Button { selected = item } label: {
                                HStack(spacing: 22) {
                                    Image(systemName: item.mediaType == "tv" ? "tv" : "film")
                                    Text(item.label).lineLimit(1)
                                    Text(item.year).font(.caption).opacity(0.75)
                                    Spacer()
                                    Text(item.mediaInfo?.state ?? "View details").font(.caption).fixedSize()
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                            }.buttonStyle(TheatreRowButtonStyle())
                        }
                    }.padding(24)
                }.focusSection()
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: 1420)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(TheatreTheme.obsidian.ignoresSafeArea())
            .task(id: key) {
                let request = key
                guard completed != request else { return }
                loading = true
                failed = nil
                defer { if !Task.isCancelled { loading = false } }
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                    let result = try await room.desk.search(query, shelf: shelf)
                    guard !Task.isCancelled, key == request else { return }
                    entries = result
                    completed = request
                } catch { if !Task.isCancelled && key == request { failed = explain(error) } }
            }
            .navigationDestination(item: $selected) { item in RequestDetails(item: item, desk: room.desk) }
    }
}

struct RequestDetails: View {
    @Environment(Room.self) var room
    @Environment(\.dismiss) private var dismiss
    @State private var related: [RequestTitle] = []
    @State private var relatedChoice: RequestTitle?
    let item: RequestTitle
    let desk: RequestDesk
    @State var detail: RequestTitle?
    @State var season: Int?
    @State var confirm = false
    @State private var sending = false
    @State private var submitted: Set<Int> = []
    @State private var uncertain: Set<Int> = []
    @State var message: String?
    private var requestKey: Int { season ?? -1 }
    @State private var refresh = 0
    @State private var loadError: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            Text("Seerr").font(.headline).foregroundStyle(Color.amber)
            Text(item.label).font(.system(size: 57, weight: .semibold, design: .serif)).lineLimit(2)
            Text(detail?.overview ?? item.overview ?? "").lineLimit(5)
            if let detail {
                Text(detail.mediaInfo?.state ?? "Not requested")
                if let progress = detail.mediaInfo?.progress {
                    ProgressView(value: progress) { Text("Downloading · " + progress.formatted(.percent.precision(.fractionLength(0)))) }
                }
                if let id = detail.mediaInfo?.jellyfinID {
                    Button("Open in Jellyfin library") { Task { await room.byID(id) } }.buttonStyle(TheatrePrimaryButtonStyle())
                }
                if !related.isEmpty {
                    Menu("Recommended from Seerr") {
                        ForEach(related, id: \.self) { result in
                            Button(result.label + " · " + result.year) { relatedChoice = result }
                        }
                    }
                }
                if item.mediaType == "tv" {
                    let choices = detail.seasons ?? []
                    if choices.count == 1, let first = choices.first {
                        Text(first.name ?? "Season \(first.seasonNumber)").font(.headline)
                    } else if choices.isEmpty {
                        Text("No seasons are available to request.").font(.body)
                    } else {
                        Menu(season.map { "Season \($0)" } ?? "Choose season") {
                            ForEach(choices, id: \.seasonNumber) { s in
                                Button(s.name ?? "Season \(s.seasonNumber)") { season = s.seasonNumber }
                            }
                        }
                    }
                }
                if uncertain.contains(requestKey) {
                    Button("Check request status") { refresh += 1 }
                } else if (item.mediaType != "tv" || season != nil),
                          !submitted.contains(requestKey),
                          detail.mediaInfo?.canRequest(item.mediaType, season: season) != false {
                    Button(sending ? "Sending request…" : "Request on Seerr") {
                        if !sending { confirm = true }
                    }.buttonStyle(TheatrePrimaryButtonStyle())
                } else if detail.mediaInfo?.jellyfinID == nil, (detail.seasons?.count ?? 0) < 2, loadError == nil {
                    Button { dismiss() } label: { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(TheatrePrimaryButtonStyle())
                }
            } else if loadError == nil { ProgressView() }
            if let loadError {
                Text(loadError).foregroundStyle(Color.amber)
                Button("Try again") { refresh += 1 }
            }
            if let message { Text(message) }
        }.buttonStyle(TheatreGlassButtonStyle()).frame(width: 1060, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(EmptyStage())
            .navigationDestination(item: $relatedChoice) { title in RequestDetails(item: title, desk: desk) }
            .task(id: item.id) { related = (try? await desk.recommendations(item)) ?? [] }
            .onChange(of: season) { _, _ in message = nil }
            .task(id: refresh) {
                loadError = nil
                while !Task.isCancelled {
                    do {
                        // A response already in flight when a request fails cannot settle its status.
                        let checking = uncertain
                        let current = try await desk.detail(item)
                        try Task.checkCancellation()
                        let options = current.seasons ?? []
                        if item.mediaType == "tv" {
                            if options.count == 1 { season = options.first?.seasonNumber }
                            else if !options.contains(where: { $0.seasonNumber == season }) { season = nil }
                        }
                        detail = current
                        if checking.contains(requestKey) {
                            uncertain.remove(requestKey)
                            message = current.mediaInfo?.canRequest(item.mediaType, season: season) == false
                                ? current.mediaInfo?.state
                                : "Seerr shows no request. You can try again."
                        }
                    } catch {
                        if !Task.isCancelled { loadError = explain(error) }
                        return
                    }
                    try? await Task.sleep(for: .seconds(detail?.mediaInfo?.progress != nil ? 6 : 30))
                }
            }
            .confirmationDialog(
                "Request " + item.label + (season.map { " · Season \($0)" } ?? "") + " on Seerr?",
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("Confirm request") {
                    let key = requestKey, chosenSeason = season
                    guard !sending, !submitted.contains(key), !uncertain.contains(key) else { return }
                    sending = true
                    Task {
                        defer { sending = false }
                        do {
                            try await desk.request(item, season: chosenSeason)
                            submitted.insert(key)
                            if requestKey == key { message = "Request sent." }
                            refresh += 1
                        } catch {
                            uncertain.insert(key)
                            if requestKey == key { message = "Couldn’t confirm the request. Check Seerr before trying again." }
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
