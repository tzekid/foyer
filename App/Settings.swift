import SwiftUI

struct Preferences: View {
    @Environment(House.self) var house
    @Environment(Room.self) var room
    @State private var removing = false
    @State private var seerr = false
    @State private var kids = false
    var body: some View {
        let p = room.jelly.profile
        if room.restricted { KidsPanel() } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 27) {
                    Text(p.name).font(.largeTitle)
                    Text(p.server.absoluteString).foregroundStyle(.secondary)
                    AutoplayControls(profile: p)
                    AmbienceSettingsLink(coordinator: room.ambience)
                    QualityPreference(account: p)
                    IntroPreference(key: "intro." + p.id)
                    if !room.party.joined && !room.together.joined { Button("Kids mode") { kids = true }}
                    Button("Change profile or add a server") { house.current = nil }
                    Button("Sign out of this profile") { removing = true }
                    if room.desk.connected {
                        Button("Disconnect " + room.desk.hostname) { Task { await room.desk.disconnect() }}
                    } else { Button("Connect Seerr") { seerr = true }}
                    Text("SyncPlay").font(.title2)
                    if room.together.joined { Button("Leave SharePlay") { room.together.leave() }}
                    else if let active = room.party.active {
                        Button("Leave " + (active.groupName ?? "group")) { Task { await room.party.leave() }}
                    } else {
                        Text(room.party.online ? "Connected" : "Waiting for Jellyfin").font(.caption)
                        Button("Create group") { Task { await room.party.join() }}.disabled(!room.party.online)
                        ForEach(room.party.groups, id: \.groupID) { g in
                            Button("Join " + (g.groupName ?? "group")) { Task { await room.party.join(g) }}}
                        Button("Refresh groups") { Task { await room.party.list() }}
                    }
                    if let message = room.party.notice { Text(message) }
                    Text("Foyer    ·    0.2.1").font(.caption)
                }.padding(40)
            }.frame(width: 970).buttonStyle(FoyerButton())
                .task { await room.party.list() }
                .navigationDestination(isPresented: $kids) { KidsPanel() }
                .navigationDestination(isPresented: $seerr) { SeerrLogin(desk: room.desk) }
                .confirmationDialog("Remove this sign-in from Foyer?", isPresented: $removing, titleVisibility: .visible) {
                    Button("Sign out", role: .destructive) { Task { room.ambience.clearPreferencesForSignOut()
                        UserDefaults.standard.removeObject(forKey: "recent.search." + p.id)
                        await Artwork.shared.clear()
                        await room.desk.disconnect()
                        await room.party.leave()
                        await house.forget(p) }}
                    Button("Keep profile", role: .cancel) {}
                }
        }
    }
}

private struct AutoplayControls: View {
    @AppStorage var stopAtEnd: Bool
    @AppStorage var credits: Bool
    @AppStorage var hideNotices: Bool
    init(profile: Account) {
        _stopAtEnd = AppStorage(wrappedValue: false, "stopAtEnd." + profile.id)
        _credits = AppStorage(wrappedValue: false, "duringCredits." + profile.id)
        _hideNotices = AppStorage(wrappedValue:false, "hideNotices." + profile.id)
    }
    var body: some View {
        Toggle("New episode notices in Foyer", isOn: Binding(get:{ !hideNotices },set:{ hideNotices = !$0 }))
        Toggle("Stop after each episode", isOn: $stopAtEnd)
        if !stopAtEnd { Toggle("Start the next episode during final credits", isOn: $credits) }
    }
}

private struct QualityPreference: View {
    @AppStorage var value: String
    init(account: Account) { _value = AppStorage(wrappedValue: Quality.original.rawValue, "quality." + account.id) }
    var body: some View {
        Menu("Playback quality · " + value) {
            ForEach(Quality.allCases) { mode in
                Button((value == mode.rawValue ? "✓ " : "") + mode.rawValue) { value = mode.rawValue }
            }
        }
    }
}

private struct IntroPreference: View {
    @AppStorage var enabled: Bool
    init(key: String) { _enabled = AppStorage(wrappedValue: false, key) }
    var body: some View { Toggle("Skip detected intros automatically", isOn: $enabled) }
}
