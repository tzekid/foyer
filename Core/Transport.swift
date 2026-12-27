import Foundation
import Synchronization

/// A request never carries a viewer’s credentials to another address.
private final class Boundary: NSObject, URLSessionDataDelegate, Sendable {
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
    }

    // URLSession traps if asked for another task after invalidation. Close admission
    // and cancel the outstanding requests first. Only the last owner invalidates it.
    private typealias Transfer = Task<(Data,URLResponse),Error>
    private let requests = Mutex<[UUID:Transfer]?>([:])

    deinit { session.invalidateAndCancel() }

    func close() {
        let pending = requests.withLock { active in
            defer { active = nil }
            return active
        }
        pending?.values.forEach { $0.cancel() }
    }

    private func transfer(_ request: URLRequest) async throws -> (Data,URLResponse) {
        let id = UUID()
        let transfer: Transfer = try requests.withLock { active in
            guard active != nil else { throw CancellationError() }
            let work = Transfer { [session] in
                try Task.checkCancellation()
                return try await session.data(for:request)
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
                      method: String = "GET", data: Data? = nil, accept: String = "application/json") async throws -> Data {
        var r = try request(path, query: query)
        if path.hasPrefix("Sessions/Playing") || path.hasPrefix("UserItems/") || path == "Users/Me" || path == "System/Info/Public" {
            r.timeoutInterval = 5
        }
        r.httpMethod = method
        r.httpBody = data
        r.setValue(accept, forHTTPHeaderField: "Accept")
        if data != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            try Task.checkCancellation()
            let (body, response) = try await transfer(r)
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

    func image(_ path: String, _ query: [String:String]) async throws -> Data {
        try await send(path, query: query, accept: "image/jpeg,image/png,image/*")
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Failure.invalid }
    }
}
