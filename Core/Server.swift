import Foundation

enum Failure: Error, Equatable, LocalizedError {
    case address, insecure, unavailable, invalid, redirect, identity, signIn, refused
    case expired, missing, busy, offline, storage, unsupported, unknownDuration, interrupted, changed, seek

    #if FOYER_HOUSEHOLD
    case sourceCheck, arriving(Int?)
    #endif

    var playbackHeading: String? {
        switch self {
        #if FOYER_HOUSEHOLD
        case .arriving(let progress):
            "Still downloading" + (progress.map { "  ·  \($0)%" } ?? "")
        case .sourceCheck: "Download status unavailable"
        #endif
        case .unknownDuration: "Video isn’t ready"
        case .seek: "Couldn’t jump there"
        default: nil
        }
    }

    static let accessMessage = "Jellyfin isn’t allowing this account to watch right now. Check your viewing hours or try again later."
    static func accessError(_ error: Error) -> String {
        error as? Failure == .refused ? accessMessage : message(error)
    }

    var errorDescription: String? {
        switch self {
        case .address: "Enter the address of your Jellyfin server. Leave out any username, password or search terms."
        case .insecure: "Use HTTPS outside your home network. For HTTP at home, enter a local name or private IP address."
        case .unavailable: "Couldn’t reach the server. Check the address and your connection."
        case .invalid: "That address didn’t return a Jellyfin response. Check whether your server uses a folder."
        case .redirect: "This address moved. Enter the final address from your browser."
        case .identity: "A different server answered at this address. Check the address before signing in again."
        case .signIn: "Check your username and password and try again."
        case .refused: "This account doesn’t have permission to do that."
        case .expired: "Sign in again to continue watching."
        case .missing: "This item is no longer available."
        case .seek: "The video didn’t reach that point. Try the jump again or go back to the title."
        case .busy: "The server is busy. Give it a moment and try again."
        case .offline: "The connection was lost. Check your network and try again."
        case .storage: "Couldn’t update the saved sign-in on this device. Try again."
        case .unsupported: "Jellyfin didn’t offer a playable copy. Check that the file is available on the server."
        case .unknownDuration: "Jellyfin couldn’t read the running time. Wait a moment, then try again."
        #if FOYER_HOUSEHOLD
        case .sourceCheck: "Couldn’t check whether this download has finished. Please try again."
        case .arriving: "You can play this title when the download finishes. Check its progress in Downloads."
        #endif
        case .interrupted: "Playback stopped unexpectedly. You can try again from here."
        case .changed: "Your place changed on another device."
        }
    }

    static func message(_ error: Error) -> String {
        (error as? Failure)?.errorDescription ?? "Something went wrong. Please try again."
    }
}

struct Server: Sendable, Hashable, Codable {
    let url: URL

    init(_ input: String) throws {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = raw.contains("://")
        guard !raw.isEmpty, raw.count < 1500,
              !raw.contains(where: { $0.isWhitespace || $0.isNewline }),
              !raw.contains("\\"), !raw.contains("%"),
              var parts = URLComponents(string: explicit ? raw : "https://" + raw),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !(parts.port.map { !(1...65535).contains($0) } ?? false),
              let scheme = parts.scheme?.lowercased(), ["https","http"].contains(scheme)
        else { throw Failure.address }
        let bytes = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        let lan = bytes.count == 4 && bytes.map(String.init).joined(separator: ".") == host &&
            (bytes[0] == 10 || bytes[0] == 127 || (bytes[0] == 192 && bytes[1] == 168) ||
             (bytes[0] == 172 && (16...31).contains(bytes[1])))
        // A name like "nas" is local to the network. Still require the same
        // explicit cleartext warning as for an address on the LAN.
        let name = host.lowercased()
        let labels = name.split(separator:".",omittingEmptySubsequences:false)
        let homeName = (labels.count == 1 || labels.last == "local") &&
            labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                    label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            } && (labels.count > 1 || (name.utf8.first.map { (97...122).contains($0) } ?? false))
        let local = lan || host == "[::1]" || host == "::1" || homeName
        if scheme == "http" && !local { throw Failure.insecure }
        parts.scheme = local && !explicit ? "http" : scheme
        let path = parts.path.split(separator: "/")
        guard path.allSatisfy({ $0 != ".." && $0 != "." }) else { throw Failure.address }
        parts.path = path.map { "/" + $0 }.joined()
        guard let url = parts.url, url.host != nil else { throw Failure.address }
        self.url = url
    }

    var unencrypted: Bool { url.scheme == "http" }
    var display: String { url.absoluteString }
    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(display)
    }

    func endpoint(_ path: String, query: [String:String]) throws -> URL {
        guard !path.isEmpty, !path.contains(where: { "%?#\\".contains($0) }),
              path.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Failure.address }
        parts.path += "/" + path
        if !query.isEmpty {
            parts.queryItems = query.sorted(by: { $0.key < $1.key }).map(URLQueryItem.init)
        }
        guard let result = parts.url else { throw Failure.address }
        return result
    }
}

extension String {
    func matchesViewer(_ id: String) -> Bool {
        let value = replacingOccurrences(of:"-",with:"")
        return value.utf8.count == 32 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        } && value.lowercased() == id.replacingOccurrences(of:"-",with:"").lowercased()
    }

    var isServiceID: Bool {
        !isEmpty && utf8.count <= 128 &&
        utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }
    func validID() throws -> String {
        guard isServiceID else { throw Failure.invalid }
        return self
    }
}
