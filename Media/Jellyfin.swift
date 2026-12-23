import Foundation
import Synchronization

private final class StayHere: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class Connection: Sendable {
    let server: Server
    let device: String
    let header: String
    let token: String?
    private let http: URLSession
    private let authenticated: Bool
    private struct Transfers {
        var closed = false
        var active: [UUID: Task<(Data, URLResponse), Error>] = [:]
    }
    private let transfers = Mutex(Transfers())

    init(_ server: Server, device: String = UUID().uuidString, token: String? = nil) {
        self.server = server
        self.device = device
        self.token = token
        authenticated = token != nil
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 35
        config.httpMaximumConnectionsPerHost = 8
        self.http = URLSession(configuration: config, delegate: StayHere(), delegateQueue: nil)
        #if os(tvOS)
        let client = "Foyer", name = "Apple TV"
        #else
        let client = "Foyer Remote", name = "iPhone"
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        let agent = "MediaBrowser Client=\"\(client)\", Device=\"\(name)\", DeviceId=\"\(device)\", Version=\"\(version)\""
        self.header = agent + (token.map { ", Token=\"\($0)\"" } ?? "")
    }

    deinit { http.invalidateAndCancel() }
    func cancel() {
        let tasks = transfers.withLock { state in
            state.closed = true
            return Array(state.active.values)
        }
        for task in tasks { task.cancel() }
    }

    // Revoke admission and cancel work under a single lifetime. Invalidate only
    // in deinit, when even requests queued by image decoding have released us.
    private func transfer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let key = UUID()
        let operation = try transfers.withLock { state in
            guard !state.closed else { throw CancellationError() }
            let requestTask = Task { [http] in
                try Task.checkCancellation()
                return try await http.data(for: request)
            }
            state.active[key] = requestTask
            return requestTask
        }
        defer { transfers.withLock { state in state.active[key] = nil } }
        return try await withTaskCancellationHandler {
            let response = try await operation.value
            guard transfers.withLock({ !$0.closed }) else { throw CancellationError() }
            return response
        } onCancel: { operation.cancel() }
    }

    func endpoint(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard !path.isEmpty, !path.contains(".."), !path.contains("?"), !path.contains("#"),
              !path.contains("\\"), !path.contains("%"), !path.contains(":") else { throw Problem.server }
        var result = server.url.appending(path: path)
        if !query.isEmpty {
            result = result.appending(queryItems: query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) })
        }
        guard result.host == server.url.host, result.port == server.url.port, result.scheme == server.url.scheme
        else { throw Problem.server }
        return result
    }

    @discardableResult
    func send(_ path: String, _ query: [String: String] = [:], method: String = "GET",
              body: Data? = nil, timeout: Double = 12) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: try endpoint(path, query), timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(header, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transfer(request)
        try Task.checkCancellation()
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw Problem.server }
        switch code {
        case 200...299:
            guard data.count <= 24 * 1024 * 1024 else { throw Problem.server }
            return data
        case 401: throw authenticated ? Problem.expired : .credentials
        case 403: throw Problem.access
        case 404: throw Problem.missing
        case 300...399: throw Problem.address
        case 500...599: throw Problem.unavailable
        default: throw Problem.server
        }
    }

    func request<T: Decodable & Sendable>(_ path: String, _ query: [String: String] = [:],
                                          post: Data? = nil) async throws -> T {
        let data = try await send(path, query, method: post == nil ? "GET" : "POST", body: post)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Problem.server }
    }

    struct Info: Decodable, Sendable {
        let ServerName: String?
        let Id: String
    }
    struct Quick: Decodable, Sendable {
        let Code, Secret: String
        let Authenticated: Bool
    }
    struct Identity: Decodable, Sendable {
        let Id: String
        let Name: String
    }
    private struct Access: Decodable, Sendable {
        let User: Identity
        let ServerId, AccessToken: String
    }

    func info() async throws -> Info {
        let info: Info = try await request("System/Info/Public")
        guard !info.Id.isEmpty else { throw Problem.server }
        return info
    }

    func begin() async throws -> Quick { try await request("QuickConnect/Initiate", post: Data()) }

    func authorized(_ quick: Quick) async throws -> Bool {
        struct Approval: Decodable { let Authenticated: Bool }
        let reply: Approval = try await request("QuickConnect/Connect", ["secret": quick.Secret])
        return reply.Authenticated
    }

    func signIn(to identity: Info, secret: String) async throws -> Account {
        try await signIn(to: identity, path: "Users/AuthenticateWithQuickConnect", body: ["Secret": secret])
    }

    func signIn(to identity: Info, name: String, password: String) async throws -> Account {
        try await signIn(to: identity, path: "Users/AuthenticateByName", body: ["Username": name, "Pw": password])
    }

    private func signIn(to identity: Info, path: String, body: [String: String]) async throws -> Account {
        let result: Access
        do { result = try await request(path, post: JSONEncoder().encode(body)) }
        catch Problem.access { throw Problem.credentials }
        guard result.ServerId == identity.Id else { throw Problem.changed }
        guard !result.AccessToken.isEmpty, result.AccessToken.utf8.count < 1024,
              result.AccessToken.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              !result.User.Id.isEmpty else { throw Problem.credentials }
        return Account(server: server, serverID: result.ServerId, userID: result.User.Id,
                       name: result.User.Name, device: device, token: result.AccessToken)
    }
}

struct Library: Sendable {
    let profile: Account
    let api: Connection
    private let fields = "Overview,Genres,ChildCount"

    init(_ account: Account) {
        profile = account
        api = Connection(account.server, device: account.device, token: account.token)
    }

    func validate() async throws {
        let info = try await api.info()
        guard info.Id == profile.serverID else { throw Problem.changed }
        let user: Connection.Identity = try await api.request("Users/Me")
        guard user.Id == profile.userID else { throw Problem.changed }
    }

    func resume() async throws -> [Title] {
        let page: Page = try await api.request("UserItems/Resume", [
            "UserId": profile.userID, "MediaTypes": "Video", "Limit": "12", "Fields": fields
        ])
        return page.Items.filter { $0.playable && $0.position > 0 }
    }

    func next() async throws -> [Title] {
        let page: Page = try await api.request("Shows/NextUp", [
            "UserId": profile.userID, "Limit": "12", "Fields": fields
        ])
        return page.Items.filter(\.playable)
    }

    func browse(_ kind: String, start: Int = 0, count: Int = 60,
                order: String = "SortName", descending: Bool = false,
                search: String? = nil, favorites: Bool = false) async throws -> Page {
        var query = ["UserId": profile.userID, "IncludeItemTypes": kind, "Recursive": "true",
                     "Limit": String(count), "StartIndex": String(start), "Fields": fields,
                     "SortBy": order, "SortOrder": descending ? "Descending" : "Ascending"]
        if let search { query["SearchTerm"] = search }
        if favorites { query["Filters"] = "IsFavorite" }
        return try await api.request("Items", query)
    }

    func title(_ id: String) async throws -> Title {
        let result: Title = try await api.request("Items/\(id)", ["UserId": profile.userID])
        guard result.id == id else { throw Problem.changed }
        return result
    }

    func episodes(of show: String) async throws -> [Title] {
        var found: [Title] = []
        var visited = Set<String>()
        var offset = 0
        repeat {
            let page: Page = try await api.request("Shows/\(show)/Episodes", [
                "UserId": profile.userID, "Fields": fields, "IsMissing": "false",
                "StartIndex": String(offset), "Limit": "250"
            ])
            let fresh = page.Items.filter { visited.insert($0.id).inserted }
            found.append(contentsOf: fresh.filter { $0.playable && $0.SeriesId == show })
            offset += page.Items.count
            if offset >= page.TotalRecordCount || page.Items.isEmpty { break }
            guard !fresh.isEmpty else { throw Problem.server }
        } while true
        return found
    }

    func favorite(_ item: Title, set: Bool) async throws {
        try await api.send("UserFavoriteItems/\(item.id)", ["UserId": profile.userID],
                           method: set ? "POST" : "DELETE")
    }

    func logout() async throws {
        try await api.send("Sessions/Logout", method: "POST", timeout: 5)
    }
}
