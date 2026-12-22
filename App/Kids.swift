import SwiftUI
import Security
import JellyfinAPI

/// The Jellyfin account enforces content restrictions. This local lock prevents
/// switching to another saved account or opening management and group surfaces.
struct KidsLock: Codable {
    let accountID: String
    private let passcode: String
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.example.foyer.kids",
            kSecAttrAccount as String: "active"
        ]
    }

    static func read() throws -> KidsLock? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure("Unable to read Kids mode.") }
        return try JSONDecoder().decode(KidsLock.self, from: data)
    }

    static func validate(_ profile: Account) async throws {
        let check = Account.connect(profile.server, device: profile.device, token: profile.token)
        let user = try await check.send(Paths.getCurrentUser).value
        guard
            user.id == profile.user, let p = user.policy, p.isAdministrator == false, p.isDisabled == false,
            p
                .enableAllFolders == false ||
                (p.maxParentalRating != nil && p.blockUnratedItems?.contains(.movie) == true && p.blockUnratedItems?
                    .contains(.series) == true)
        else {
            throw Failure(
                "Choose a non-admin Jellyfin profile limited to kids’ libraries, or set a rating limit and block unrated films and series first."
            )
        }
    }

    static func enable(_ profile: Account, pin: String) async throws -> KidsLock {
        guard pin.utf8.count == 6, pin.utf8.allSatisfy({ (48 ... 57).contains($0) }) else { throw Failure("Enter six digits.") }
        try await validate(profile)
        let value = KidsLock(accountID: profile.id, passcode: pin)
        var q = query
        q[kSecValueData as String] = try JSONEncoder().encode(value)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try Task.checkCancellation()
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure("Apple TV couldn’t save Kids mode.") }
        return value
    }

    func remove(pin: String) throws {
        guard pin == passcode else { throw Failure("Incorrect PIN.") }
        guard SecItemDelete(Self.query as CFDictionary) == errSecSuccess else { throw Failure("Couldn’t remove the lock.") }
    }
}

struct KidsPanel: View {
    @Environment(House.self) var house
    @State private var pin = ""
    @State private var repeated = ""
    @State private var errorText: String?
    @State private var busy = false
    private var waiting: Bool { house.unlockDelayed && !locking }
    var locking: Bool { house.lock == nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 27) {
            Text(locking ? "Kids mode" : "Leave Kids mode").font(.title)
            if locking {
                Text(
                    "Use a separate Jellyfin profile with parental controls. Check the titles it can see before you continue. Foyer will hide other profiles, requests, downloads, remote sessions and Top Shelf."
                )
            }
            TheatreField(title: "Six-digit PIN", text: $pin, secure: true).keyboardType(.numberPad)
            if locking { TheatreField(title: "Repeat the PIN", text: $repeated, secure: true).keyboardType(.numberPad) }
            if let errorText { Text(errorText).foregroundStyle(Color.amber) }
            Button { submit() } label: {
                HStack(spacing: 16) {
                    if busy || waiting { ProgressView() }
                    Text(busy || waiting ? (waiting ? "Wait before trying again…" : "Checking…")
                         : locking ? "Stay on this profile" : "Unlock profiles")
                }
            }
        }.frame(width: 900).buttonStyle(TheatreGlassButtonStyle())
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(EmptyStage())
    }

    func submit() {
        guard !busy, !waiting else { return }
        guard !pin.isEmpty else { errorText = "Enter the six-digit PIN."; return }
        errorText = nil
        busy = true
        Task {
            defer { busy = false
                pin = ""
                repeated = "" }
            do {
                if let lock = house.lock {
                    try lock.remove(pin: pin)
                    house.current = nil
                    house.lock = nil
                    house.failedUnlocks = 0
                } else if let account = house.current {
                    guard repeated == pin else { throw Failure("These PINs don’t match.") }
                    let lock = try await KidsLock.enable(account, pin: pin)
                    house.pending = nil
                    TopShelf.clear()
                    house.lock = lock
                    if house.current?.id != lock.accountID { house.current = nil }
                }
            } catch {
                errorText = explain(error)
                if !locking {
                    // Navigating away and back should not shorten the delay.
                    house.failedUnlocks += 1
                    house.unlockDelayed = true
                    try? await Task.sleep(for: .seconds(min(30, house.failedUnlocks * 2)))
                    house.unlockDelayed = false
                }
            }
        }
    }
}
