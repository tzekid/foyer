import SwiftUI
import JellyfinAPI

@main
struct FoyerApp: App {
    @State private var house = House()
    var body: some Scene {
        WindowGroup {
            Group {
                if house.needsKeychain {
                    ContentUnavailableView {
                        Label("Can’t open saved profiles", systemImage: "lock")
                    } description: {
                        Text("Foyer couldn’t read the saved sign-in or profile restrictions.")
                    } actions: {
                        Button("Try again") { house.restore() }.buttonStyle(TheatrePrimaryButtonStyle())
                    }.background(EmptyStage())
                }
                else if let profile = house.current {
                    if let lock = house.lock {
                        RestrictedEntrance(profile: profile, lock: lock).id(profile.id)
                    } else { Library(profile: profile, restricted: false).id(profile.id) }
                } else if house.lock != nil {
                    KidsPanel()
                } else {
                    Login()
                }
            }.environment(house).preferredColorScheme(.dark)
                .onOpenURL { house.handle($0) }
                .alert("Foyer", isPresented: Binding(get: { house.message != nil }, set: { if !$0 { house.message = nil }})) {
                    Button("Close", role: .cancel) {}
                } message: { Text(house.message ?? "") }
        }
    }
}

/// Recheck server restrictions on entry and every foreground transition before
/// the library or any saved account controls become visible.
private struct RestrictedEntrance: View {
    let profile: Account
    let lock: KidsLock
    @Environment(\.scenePhase) private var phase
    @State private var allowed = false
    @State private var blocked = false
    @State private var retry = 0
    @State private var unlock = false

    var body: some View {
        Group {
            if allowed { Library(profile: profile, restricted: true) }
            else if blocked && unlock {
                KidsPanel().onExitCommand { unlock = false }
            } else if blocked {
                ContentUnavailableView {
                    Label("Kids mode is locked", systemImage: "lock")
                } description: {
                    Text("Jellyfin couldn’t confirm which titles this profile can watch.")
                } actions: {
                    Button("Check again") { retry += 1 }.buttonStyle(TheatrePrimaryButtonStyle())
                    Button("Leave Kids mode with PIN") { unlock = true }.buttonStyle(TheatreGlassButtonStyle())
                }.background(EmptyStage())
            } else { ProgressView("Checking Kids mode…") }
        }
        .onChange(of: phase) { _, value in if value == .background { allowed = false; unlock = false } }
        .task(id: "\(phase == .active)-\(retry)") {
            guard phase == .active else { return }
            blocked = false
            do {
                guard profile.id == lock.accountID else { throw Failure("Profile mismatch") }
                try await KidsLock.validate(profile)
                try Task.checkCancellation()
                allowed = true
            } catch { if !Task.isCancelled { allowed = false; blocked = true } }
        }
    }
}

@Observable @MainActor
final class House {
    var profiles: [Account] = []
    var needsKeychain = false
    var lock: KidsLock?
    var failedUnlocks = 0
    var unlockDelayed = false
    var current: Account? {
        didSet {
            if current != nil { previousProfile = nil }
            if let oldValue, oldValue.id != current?.id { TopShelf.clear() }
        }
    }
    private var previousProfile: String?
    var canReturnToProfile: Bool { previousProfile != nil && lock == nil && !needsKeychain }

    func chooseProfile() {
        guard lock == nil, !needsKeychain else { return }
        previousProfile = current?.id
        pending = nil
        current = nil
    }

    func returnToProfile() {
        guard canReturnToProfile, let previousProfile else { return }
        self.previousProfile = nil
        current = profiles.first { $0.id == previousProfile }
    }
    var message: String?
    var pending: URL?
    func handle(_ url: URL) {
        guard
            lock == nil, url.scheme == "foyertv", ["play", "title"].contains(url.host ?? ""),
            let snap = ShelfSnapshot.read(), let profile = profiles.first(where: { $0.device == snap.device }),
            snap.entries.contains(where: { $0.handle == url.lastPathComponent }) else { return }
        pending = url
        current = profile
    }

    func expired(_ p: Account) {
        guard current?.token == p.token else { return }
        profiles.removeAll { $0.token == p.token && $0.id == p.id }
        current = nil
        pending = nil
        do { try Vault.save(profiles)
            message = "Sign in to " + p.name + " again. Your session has expired." } catch { message = explain(error) }
    }

    init() {
        #if DEBUG && targetEnvironment(simulator)
            if let mode = ProcessInfo.processInfo.environment["FOYER_FIXTURE"], ["1", "queue", "cloud", "space"].contains(mode) {
                let fixture = Account(
                    server: URL(string: "http://127.0.0.1:18887")!, serverID: "test", user: "viewer",
                    name: "Home", token: mode == "1" ? "downloads" : "downloads-" + mode, device: "simulator"
                )
                profiles = [fixture]
                current = fixture
                return
            }
            if
                ProcessInfo.processInfo.environment["FOYER_LOCAL"] != nil || ProcessInfo.processInfo
                    .environment["XCTestConfigurationFilePath"] != nil
            {
                profiles = []
                return
            }
        #endif
        restore()
    }

    func restore() {
        do {
            lock = try KidsLock.read()
            needsKeychain = false
            profiles = Vault.read()
            if let lock { current = profiles.first { $0.id == lock.accountID }}
            else if profiles.count == 1 { current = profiles[0] }
        } catch { needsKeychain = true }
    }

    func open(_ p: Account) {
        profiles.removeAll { $0.id == p.id }
        profiles.insert(p, at: 0)
        #if DEBUG && targetEnvironment(simulator)
            if p.server.host == "127.0.0.1" { current = p
                return }
        #endif
        do { try Vault.save(profiles) } catch { message = explain(error) }
        current = p
    }

    func forget(_ p: Account) async {
        UserDefaults.standard.removeObject(forKey: "recent.shuffle." + p.id)
        let c = Account.connect(p.server, device: p.device, token: p.token)
        do { try await c.signOut() } catch {
            message = "Unable to revoke this login on the server. You can remove the device in Jellyfin." }
        profiles.removeAll { $0.id == p.id }
        if current?.id == p.id { current = nil }
        do { try Vault.save(profiles) } catch { message = explain(error) }
    }
}

extension Color {
    static let theatre = Color(red: 0.03, green: 0.089, blue: 0.103)
    static let linen = Color(red: 1, green: 0.965, blue: 0.87)
    static let amber = Color(red: 1, green: 0.83, blue: 0.53)
    static let sea = Color(red: 0.58, green: 0.90, blue: 0.82)
}

struct Marque: View {
    var body: some View {
        HStack(spacing: 12) {
            Canvas { c, s in
                for inset in [3.0, 11.0] {
                    var path = Path()
                    path.move(to: .init(x: inset, y: s.height))
                    path.addArc(
                        center: .init(x: s.width / 2, y: s.width / 2),
                        radius: s.width / 2 - inset,
                        startAngle: .degrees(180),
                        endAngle: .degrees(0),
                        clockwise: false
                    )
                    path.addLine(to: .init(x: s.width - inset, y: s.height))
                    c.stroke(path, with: .color(.amber), lineWidth: 5)
                }
                c.fill(Path(ellipseIn: CGRect(x: s.width / 2 - 4, y: s.height - 14, width: 8, height: 8)), with: .color(.amber))
            }.frame(width: 41, height: 48)
            Text("Foyer").font(.system(size: 45, weight: .bold)).tracking(-2)
        }.foregroundStyle(Color.linen).accessibilityElement(children: .combine)
    }
}

struct FoyerButton: ButtonStyle {
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        Face(content: configuration.label, pressed: configuration.isPressed, destructive: destructive)
    }

    struct Face<V: View>: View {
        @Environment(\.isFocused) var focused
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        let content: V, pressed: Bool, destructive: Bool
        var body: some View {
            content.font(.system(size: 29, weight: .medium))
                .foregroundStyle(focused ? (destructive ? Color(red: 0.5, green: 0.08, blue: 0.04) : .theatre) : .white)
                .padding(.horizontal, 30).padding(.vertical, 21)
                .background(
                    focused ? (destructive ? Color(red: 1, green: 0.82, blue: 0.76) : .linen) : Color(red:0.14,green:0.21,blue:0.23).opacity(0.86),
                    in: RoundedRectangle(cornerRadius: 23)
                )
                .scaleEffect(reduceMotion ? 1 : (pressed ? 0.97 : focused ? 1.028 : 1))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: focused)
        }
    }
}
