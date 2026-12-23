import Foundation
import Security

enum Problem: Error, Equatable, Sendable {
    case address, server, unavailable, credentials, expired, access, unsupported, changed, vault, missing, media

    var explanation: String {
        switch self {
        case .address: "Enter the server’s HTTPS address. For HTTP at home, use a private IPv4 address and port."
        case .server: "This address didn’t return a Jellyfin server. Check the address and port."
        case .unavailable: "Can’t reach the server. Check your connection and try again."
        case .credentials: "Jellyfin didn’t accept that sign-in. Check the name and password."
        case .expired: "Your session has ended. Sign in again to continue."
        case .access: "This profile doesn’t have permission to do that."
        case .unsupported: "This title has no file available for direct playback."
        case .changed: "The server at this address has changed. Check the address before signing in again."
        case .vault: "Apple TV couldn’t open your saved sign-ins. Try again."
        case .missing: "This title is no longer available. Refresh your library."
        case .media: "This video couldn’t play. Check that the file is available on your server."
        }
    }

    static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "The server took too long to respond. Check your connection and try again."
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .secureConnectionFailed:
                return "The server’s certificate couldn’t be verified. Check the address or contact your server administrator."
            default: break
            }
        }
        return (error as? Problem ?? .unavailable).explanation
    }
}

struct Server: Codable, Hashable, Sendable {
    let url: URL

    init(_ text: String) throws {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = input.contains("://") ? input : "https://" + input
        guard !input.isEmpty, !input.contains("\\"),
              var parts = URLComponents(string: path, encodingInvalidCharacters: false),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil,
              (1...65535).contains(parts.port ?? 443),
              parts.percentEncodedHost?.contains("%") == false else { throw Problem.address }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        if !input.contains("://"), Self.privateLAN(host), let port = parts.port,
           ![443, 8443, 8920].contains(port) {
            // Confirm before the first request. Never retry a failed HTTPS connection over HTTP.
            parts.scheme = "http"
        }
        guard parts.scheme == "https" || (parts.scheme == "http" && Self.privateLAN(host)) else {
            throw Problem.address
        }
        for suffix in ["/web/index.html", "/web/"] where parts.path.hasSuffix(suffix) {
            parts.path.removeLast(suffix.count)
            parts.fragment = nil
            break
        }
        guard parts.fragment == nil, !parts.path.split(separator: "/").contains("..") else { throw Problem.address }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.port == (parts.scheme == "https" ? 443 : 80) { parts.port = nil }
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard let address = parts.url, address.host?.lowercased() == normalized else { throw Problem.address }
        self.url = address
    }

    // Plain HTTP is only available after a warning and only for literal private IPv4.
    // Avoid DNS names, shortened addresses, octal notation and public redirects.
    private static func privateLAN(_ host: String) -> Bool {
        #if targetEnvironment(simulator)
        if host == "127.0.0.1" { return true }
        #endif
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host else { return false }
        return octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 172 && (16...31).contains(octets[1]))
    }

    var unencrypted: Bool { url.scheme == "http" }
    var name: String { url.host ?? "Jellyfin" }
}

struct Account: Codable, Sendable, Identifiable {
    let server: Server
    let serverID: String
    let userID: String
    let name: String
    let device: String
    let token: String

    var id: String { "\(server.url.absoluteString)|\(serverID)|\(userID)" }
}

enum Vault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Foyer") + ".access",
         kSecAttrAccount as String: "users"]
    }

    static func read() throws -> [Account] {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = item as? Data,
              let accounts = try? JSONDecoder().decode([Account].self, from: data) else { throw Problem.vault }
        return accounts
    }

    static func write(_ accounts: [Account]) throws {
        if accounts.isEmpty {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw Problem.vault }
            return
        }
        let fields: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(accounts),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            let insert = query.merging(fields) { _, rhs in rhs }
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw Problem.vault }
        } else if status != errSecSuccess { throw Problem.vault }
    }
}
