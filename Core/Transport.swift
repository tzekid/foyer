import Foundation
import Synchronization

/// A request never carries a viewer’s credentials to another address.
final class Boundary: NSObject, URLSessionDataDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class Transport: Sendable {
    let server: Server
    let device: String
    private let session: URLSession
    private let pictures: URLSession
    private let token: String?

    init(server: Server, device: String = UUID().uuidString, token: String? = nil) {
        self.server = server
        self.device = device
        self.token = token
        let options = URLSessionConfiguration.ephemeral
        options.urlCredentialStorage = nil
        options.urlCache = nil
        options.httpCookieStorage = nil
        options.httpShouldSetCookies = false
        options.timeoutIntervalForRequest = 16
        options.timeoutIntervalForResource = 36
        options.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: options, delegate: Boundary(), delegateQueue: nil)
        // A wall of posters must leave room for Play, detail and progress calls.
        options.httpMaximumConnectionsPerHost = 4
        pictures = URLSession(configuration:options, delegate:Boundary(), delegateQueue:nil)
    }

    // URLSession traps if asked for another task after invalidation. Close admission
    // and cancel the outstanding requests first. Only the last owner invalidates it.
    private typealias Transfer = Task<(Data,URLResponse),Error>
    private let requests = Mutex<[UUID:Transfer]?>([:])

    deinit { session.invalidateAndCancel(); pictures.invalidateAndCancel() }

    func close() {
        let pending = requests.withLock { active in
            defer { active = nil }
            return active
        }
        pending?.values.forEach { $0.cancel() }
    }

    private func transfer(_ request: URLRequest, artwork:Bool = false) async throws -> (Data,URLResponse) {
        let id = UUID()
        let transfer: Transfer = try requests.withLock { active in
            guard active != nil else { throw CancellationError() }
            let line = artwork ? pictures : session
            let work = Transfer { [line] in
                try Task.checkCancellation()
                return try await line.data(for:request)
            }
            active?[id] = work
            return work
        }
        defer { requests.withLock { $0?[id] = nil } }
        let result = try await withTaskCancellationHandler {
            try await transfer.value
        } onCancel: { transfer.cancel() }
        guard !transfer.isCancelled else { throw CancellationError() }
        return result
    }

    func request(_ path: String, query: [String:String] = [:]) throws -> URLRequest {
        guard requests.withLock({ $0 != nil }) else { throw CancellationError() }
        #if os(tvOS)
        let label = "Apple TV"
        #elseif os(macOS)
        let label = "Mac"
        #else
        let label = "iPhone"
        #endif
        var auth = #"MediaBrowser Client="Foyer", Device="\#(label)", DeviceId="\#(try device.validID())", Version="2.0""#
        if let token { auth += #", Token="\#(try token.validID())""# }
        var request = URLRequest(url: try server.endpoint(path, query: query))
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        return request
    }

    #if os(tvOS)
    func playbackSocket() throws -> URLSessionWebSocketTask {
        var request = try request("socket")
        guard let url = request.url, var address = URLComponents(url:url,resolvingAgainstBaseURL:false),
              address.scheme == "https" || address.scheme == "http" else { throw Failure.address }
        address.scheme = address.scheme == "https" ? "wss" : "ws"
        guard let socketURL = address.url else { throw Failure.address }
        request.url = socketURL
        let socket = session.webSocketTask(with:request)
        socket.maximumMessageSize = 512 * 1024
        return socket
    }
    #endif

    private func send(_ path: String, query: [String:String] = [:],
                      method: String = "GET", data: Data? = nil, accept: String = "application/json", artwork:Bool = false) async throws -> Data {
        var r = try request(path, query: query)
        if path.hasPrefix("Sessions/Playing") || path.hasPrefix("UserItems/") || path == "Users/Me" || path == "System/Info/Public" {
            r.timeoutInterval = 5
        } else if path.contains("/Trickplay/") {
            r.timeoutInterval = 2
        }
        r.httpMethod = method
        r.httpBody = data
        r.setValue(accept, forHTTPHeaderField: "Accept")
        if data != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            try Task.checkCancellation()
            let (body, response) = try await transfer(r,artwork:artwork)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
            switch http.statusCode {
            case 200...299:
                guard body.count <= 24 * 1024 * 1024 else { throw Failure.invalid }
                return body
            case 300...399: throw Failure.redirect
            case 401: throw token == nil ? Failure.signIn : Failure.expired
            case 403: throw Failure.refused
            case 404: throw Failure.missing
            case 429, 500...599: throw Failure.busy
            default: throw Failure.invalid
            }
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            if path == "System/Info/Public" || path == "Users/Me" {
                switch error.code {
                case .notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotFindHost,
                     .dnsLookupFailed, .cannotConnectToHost, .dataNotAllowed: throw Failure.offline
                default: throw Failure.unavailable
                }
            }
            throw token == nil ? Failure.unavailable : Failure.offline
        }
    }

    func get<T: Decodable & Sendable>(_ path: String, _ query: [String:String] = [:]) async throws -> T {
        try decode(await send(path, query: query))
    }

    func post<T: Decodable & Sendable>(_ path: String, _ body: some Encodable & Sendable) async throws -> T {
        try decode(await send(path, method: "POST", data: JSONEncoder().encode(body)))
    }

    func act(_ path: String, method: String = "POST", query: [String:String] = [:], data: Data? = nil) async throws {
        _ = try await send(path, query: query, method: method, data: data)
    }

    func attachment(_ path: String) async throws -> Data {
        let bytes = try await send(path)
        guard bytes.count <= 4_194_304 else { throw Failure.invalid }
        return bytes
    }

    func image(_ path: String, _ query: [String:String], duringPlayback:Bool = false) async throws -> Data {
        try await send(path, query: query, accept: "image/jpeg,image/png,image/*", artwork:!duringPlayback)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Failure.invalid }
    }
}

#if FOYER_HOUSEHOLD
extension Transport {
    private struct SourceProblem: Decodable { let error: String }

    func household<T: Decodable & Sendable>(_ endpoint: House.Route,
                                            _ query: [String:String] = [:], data: Data? = nil,
                                            item:String? = nil) async throws -> T {
        guard server.hasHousehold, let token else { throw HouseIssue.denied }
        guard (item != nil) == (endpoint == .context) else { throw HouseIssue.changed }
        let suffix = try item.map { "/" + (try $0.validID()) } ?? ""
        var request = try request("filelist/api/" + endpoint.rawValue + suffix,query:query)
        request.setValue("FoyerTV " + (try token.validID()),forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.timeoutInterval = endpoint == .source ? 8 : (endpoint.changesFiles ? 30 : 14)
        if let data {
            request.httpMethod = "POST"
            request.httpBody = data
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let failure = endpoint.changesFiles ? HouseIssue.uncertain : .unavailable
        do {
            try Task.checkCancellation()
            var (body,response) = try await transfer(request)
            // A single short retry is safe for the read-only readiness probe.
            // A lost confirmation must never resubmit a server change.
            if endpoint == .source, data == nil, let http = response as? HTTPURLResponse,
               [502,503,504].contains(http.statusCode), http.value(forHTTPHeaderField:"Retry-After") == nil {
                try await Task.sleep(for:.milliseconds(220))
                request.timeoutInterval = 3
                (body,response) = try await transfer(request)
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw failure }
            switch http.statusCode {
            case 200...299:
                guard body.count <= 12 * 1024 * 1024 else { throw failure }
                return try JSONDecoder().decode(T.self,from:body)
            case 401 where endpoint == .source:
                // A household proxy can have its own sign-in problem. Only
                // Jellyfin itself can tell us this viewer needs to sign in again.
                do { _ = try await send("Users/Me") }
                catch Failure.expired { throw Failure.expired }
                catch is CancellationError { throw CancellationError() }
                catch { throw HouseIssue.unavailable }
                throw HouseIssue.denied
            case 401,403: throw HouseIssue.denied
            case 410 where endpoint == .catalog && query["cursor"] != nil: throw HouseIssue.expiredPage
            case 410 where endpoint == .source: throw Failure.missing
            case 404 where endpoint == .source:
                // The service uses the same HTTP status for ordinary links
                // and unavailable managed media. Only the former may play.
                guard body.count <= 4096,
                      let problem = try? JSONDecoder().decode(SourceProblem.self,from:body) else { throw HouseIssue.unavailable }
                switch problem.error {
                case "Not a managed source.": throw HouseIssue.notManaged
                case "Source unavailable.": throw Failure.missing
                default: throw HouseIssue.unavailable
                }
            case 404,409,410,400:
                if endpoint.removal || [.pin,.archivePreview,.move,.restore].contains(endpoint) { throw HouseIssue.stale }
                if endpoint == .context { throw HouseIssue.notManaged }
                if endpoint == .details || endpoint == .contents || endpoint == .download { throw HouseIssue.changed }
                throw HouseIssue.unavailable
            default: throw failure
            }
        } catch let error as HouseIssue { throw error }
        catch let error as Failure where endpoint == .source { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw failure }
    }

    /// The catalog supplies public poster paths. Never forward Jellyfin headers,
    /// cookies, private URLs or a redirect to the image host.
    func cover(_ path: String) async throws -> Data {
        guard server.hasHousehold, let parts = URLComponents(string:path), let origin = parts.host,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.utf8.count <= 768, let url = parts.url else { throw HouseIssue.denied }
        let publicImage = parts.scheme == "https" && parts.port == nil &&
            ["image.tmdb.org","m.media-amazon.com"].contains(origin) &&
            (parts.path.lowercased().hasSuffix(".jpg") || parts.path.lowercased().hasSuffix(".png") ||
                parts.path.lowercased().hasSuffix(".webp") || parts.path.lowercased().hasSuffix(".jpeg"))
        #if DEBUG && (targetEnvironment(simulator) || os(macOS))
        let fixture = origin == "127.0.0.1" && server.url.host == origin && parts.port == server.url.port &&
            parts.scheme == "http" && parts.path.hasPrefix("/poster/")
        guard publicImage || fixture else { throw HouseIssue.denied }
        #else
        guard publicImage else { throw HouseIssue.denied }
        #endif
        var r = URLRequest(url:url,timeoutInterval:10)
        r.httpShouldHandleCookies = false
        r.setValue("image/*",forHTTPHeaderField:"Accept")
        let (body,response) = try await transfer(r,artwork:true)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, body.count <= 8 * 1024 * 1024 else {
            throw HouseIssue.unavailable
        }
        return body
    }
}
#endif
