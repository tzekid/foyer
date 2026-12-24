import Foundation
import Security

struct Viewer: Codable, Sendable {
    let Id: String
    let Name: String
}

struct Account: Codable, Sendable {
    let server: Server
    let serverID: String
    let name: String
    let viewer: Viewer
    let device: String
    fileprivate let token: String

    var id: String { server.display + "|" + serverID + "|" + viewer.Id }

    func library() -> Library {
        Library(account: self, connection: Transport(server: server, device: device, token: token))
    }
}

/// Keep the password out of persistent storage. Only the server-issued session survives a launch.
enum SignIns {
    private static var query: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Foyer") + ".library",
         kSecAttrAccount as String: "active",
         kSecUseDataProtectionKeychain as String: true]
    }

    static func saved() throws -> Account? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let value = try? JSONDecoder().decode(Account.self, from: bytes)
        else { throw Failure.storage }
        return value
    }

    static func save(_ account: Account) throws {
        let value: [String:Any] = [
            kSecValueData as String: try JSONEncoder().encode(account),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(value) { _, rhs in rhs }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
        } else if status != errSecSuccess { throw Failure.storage }
    }

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
    }
}

struct PublicInfo: Decodable, Sendable {
    let Id: String
    let ServerName: String
    let Version: String
    let StartupWizardCompleted: Bool?
}

struct Code: Decodable, Sendable {
    let Secret: String
    let Code: String
    let Authenticated: Bool
}

struct Entrance: Sendable {
    private struct Reply: Decodable {
        let User: Viewer
        let ServerId: String
        let AccessToken: String
    }
    let connection: Transport
    let info: PublicInfo
    var name: String { info.ServerName.isEmpty ? connection.server.display : info.ServerName }

    static func visit(_ server: Server, expecting: String? = nil) async throws -> Entrance {
        let connection = Transport(server: server)
        let info: PublicInfo
        do {
            info = try await connection.get("System/Info/Public")
        } catch Failure.missing { throw Failure.invalid }
        guard info.Id.isServiceID, info.StartupWizardCompleted != false else { throw Failure.invalid }
        if let expecting, info.Id != expecting { throw Failure.identity }
        return Entrance(connection: connection, info: info)
    }

    func quickConnect() async throws -> Code? {
        do {
            let enabled: Bool = try await connection.get("QuickConnect/Enabled")
            guard enabled else { return nil }
            let code: Code = try await connection.post("QuickConnect/Initiate", [String:String]())
            guard (4...12).contains(code.Code.count), code.Code.allSatisfy(\.isNumber),
                  code.Secret.isServiceID else { throw Failure.invalid }
            return code
        } catch Failure.missing { return nil }
        catch Failure.refused { return nil }
    }

    func check(_ code: Code) async throws -> Account? {
        let status: Code = try await connection.get("QuickConnect/Connect", ["secret": code.Secret])
        guard status.Authenticated else { return nil }
        guard status.Secret == code.Secret else { throw Failure.identity }
        let reply: Reply = try await connection.post("Users/AuthenticateWithQuickConnect", ["Secret":code.Secret])
        return try account(from: reply)
    }

    func signIn(name: String, password: String) async throws -> Account {
        let reply: Reply = try await connection.post("Users/AuthenticateByName", ["Username":name, "Pw":password])
        return try account(from: reply)
    }

    private func account(from reply: Reply) throws -> Account {
        guard reply.ServerId == info.Id, reply.User.Id.isServiceID, reply.AccessToken.isServiceID else {
            throw Failure.identity
        }
        return Account(server: connection.server, serverID: info.Id, name: name,
                       viewer: reply.User, device: connection.device, token: reply.AccessToken)
    }
}
