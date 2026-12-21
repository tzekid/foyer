import Foundation
import Security
import JellyfinAPI

struct Account: Codable, Hashable, Identifiable, Sendable {
    let server: URL
    let serverID, user, name, token, device: String
    var id: String { server.absoluteString + "|" + serverID + "|" + user }
    var auth: String { "MediaBrowser Token=\"\(token)\"" }

    /// An optional same-origin service for servers with the Foyer discovery API.
    static var home: URL? {
        guard let address = Bundle.main.object(forInfoDictionaryKey: "FoyerDiscoveryServer") as? String,
              !address.isEmpty else { return nil }
        return try? parse(address)
    }
    static func parse(_ s: String) throws -> URL {
        let raw = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            !raw.isEmpty, var c = URLComponents(string: raw.contains("://") ? raw : "https://" + raw),
            let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil,
            c.fragment == nil else { throw Failure("Enter a server address without a password or query.") }
        c.scheme = c.scheme?.lowercased()
        c.host = host.lowercased()
        if c.scheme == "https" && c.port == 443 { c.port = nil }
        var permitted = c.scheme == "https"
        #if DEBUG && targetEnvironment(simulator)
            permitted = permitted || (host == "127.0.0.1" && c.scheme == "http")
        #endif
        guard permitted else { throw Failure("Use an HTTPS address.") }
        if c.path.hasSuffix("/web/index.html") { c.path.removeLast(15) }
        while c.path.hasSuffix("/") { c.path.removeLast() }
        guard let url = c.url else { throw Failure("Check the server address.") }
        return url
    }

    var hasFileList: Bool {
        #if DEBUG && targetEnvironment(simulator)
            if server.host == "127.0.0.1" && server.port == 18887 { return true }
        #endif
        return server == Self.home
    }

    static func connect(_ url: URL, device: String, token: String? = nil) -> JellyfinClient {
        #if os(tvOS)
            let name = "Foyer", hardware = "Apple TV"
        #else
            let name = "Foyer Remote", hardware = "iPhone"
        #endif
        return JellyfinClient(
            configuration: .init(
                url: url,
                accessToken: token,
                client: name,
                deviceName: hardware,
                deviceID: device,
                version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
            ),
            sessionConfiguration: .ephemeral,
            sessionDelegate: NoRedirect()
        )
    }

    static func decode(_ login: AuthenticationResult, server: URL, device: String) throws -> Account {
        guard
            let id = login.user?.id, let token = login.accessToken, !token.isEmpty,
            token.allSatisfy({ $0.isHexDigit || $0 == "-" }),
            let sid = login.serverID ?? login.user?.serverID
        else { throw Failure("The server did not return a usable session.") }
        return Account(server: server, serverID: sid, user: id, name: login.user?.name ?? "Viewer", token: token, device: device)
    }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

func explain(_ error: Error) -> String {
    if let failure = error as? Failure { return failure.errorDescription ?? "Try again." }
    if let problem = error as? URLError {
        switch problem.code {
        case .timedOut: return "The connection timed out. Try again."
        case .notConnectedToInternet: return "Check the Apple TV network connection."
        default: return "Unable to reach the server. Check its address and try again."
        }
    }
    return "The server could not complete this request. Check the connection and sign-in."
}

enum Vault {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.example.foyer.accounts.v1",
            kSecAttrAccount as String: "profiles"
        ]
    }

    static func read() -> [Account] {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data else { return [] }
        return (try? JSONDecoder().decode([Account].self, from: d)) ?? []
    }

    static func save(_ accounts: [Account]) throws {
        if accounts.isEmpty {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw Failure("Couldn’t remove the saved sign-in.") }
            return
        }
        let attrs: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(accounts),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let code = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if code == errSecItemNotFound {
            guard SecItemAdd(query.merging(attrs) { _, a in a } as CFDictionary, nil) == errSecSuccess
            else { throw Failure("Apple TV couldn’t save this profile securely.") }
        } else if code != errSecSuccess { throw Failure("Couldn’t update the saved profiles.") }
    }
}
