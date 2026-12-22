import SwiftUI

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case playback = "Playback"
    case ambience = "Living Room"
    case together = "Watch Together"
    case services = "Services & Safety"
    case account = "Account"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .playback: return "play.rectangle"
        case .ambience: return "sparkles.tv"
        case .together: return "person.2"
        case .services: return "shield.lefthalf.filled"
        case .account: return "person.crop.circle"
        }
    }
}

struct Preferences: View {
    @Environment(House.self) var house
    @Environment(Room.self) var room
    @Environment(\.sectionEntry) private var enter: Int

    @State private var selected: SettingsCategory = .playback
    @State private var removing = false
    @State private var seerr = false
    @State private var kids = false
    @FocusState private var sidebarFocus: SettingsCategory?
    @FocusState private var detailEntry: SettingsCategory?

    var body: some View {
        let profile = room.jelly.profile
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()

            if room.restricted {
                VStack {
                    KidsPanel()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 52) {
                    categorySidebar(profile: profile)
                    detailPane(profile: profile)
                }
                .padding(.horizontal, 48)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
        }
        .onChange(of: enter) { _, _ in
            if !room.restricted {
                sidebarFocus = selected
            }
        }
        .onChange(of: sidebarFocus) { _, value in
            if !seerr && !kids, let value { selected = value }
        }
        .onChange(of: seerr || kids) { _, showing in
            if !showing {
                // Both screens return to Services. Never land on Disconnect after signing in.
                selected = .services
                sidebarFocus = .services
            }
        }
        .task { await room.party.list() }
        .navigationDestination(isPresented: $kids) {
            ZStack {
                TheatreTheme.obsidian.ignoresSafeArea()
                KidsPanel()
            }
        }
        .navigationDestination(isPresented: $seerr) {
            ZStack {
                TheatreTheme.obsidian.ignoresSafeArea()
                SeerrLogin(desk: room.desk)
            }
        }
        .confirmationDialog("Remove this sign-in from Foyer?", isPresented: $removing, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task {
                    room.ambience.clearPreferencesForSignOut()
                    await Artwork.shared.clear()
                    await room.desk.disconnect()
                    await room.party.leave()
                    await house.forget(profile)
                }
            }
            Button("Keep profile", role: .cancel) {}
        }
    }

    // MARK: - Left Category Navigation Rail

    private func categorySidebar(profile: Account) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            // Profile identity header
            HStack(spacing: 18) {
                ZStack {
                    Circle().fill(Color.amber.opacity(0.18))
                    Text(String(profile.name.prefix(1)).uppercased())
                        .font(.system(size: 32, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.amber)
                }
                .frame(width: 66, height: 66)
                .overlay(Circle().strokeBorder(Color.amber.opacity(0.4), lineWidth: 1.5))

                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.name)
                        .font(.system(size: 34, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                        .lineLimit(1)
                    Text(profile.server.host ?? profile.server.absoluteString)
                        .font(.system(size: 20))
                        .foregroundStyle(TheatreTheme.mutedText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

            VStack(spacing: 12) {
                ForEach(SettingsCategory.allCases) { category in
                    Button {
                        selected = category
                        detailEntry = category
                    } label: {
                        SidebarCategoryLabel(
                            category: category,
                            selected: selected == category,
                            badge: sidebarBadge(for: category)
                        )
                    }
                    .buttonStyle(TheatreRowButtonStyle(selected: selected == category))
                    .focused($sidebarFocus, equals: category)
                    .accessibilityIdentifier("settings." + category.id)
                }
            }

            Spacer(minLength: 12)

            Button {
                house.chooseProfile()
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "person.2.circle")
                        .font(.system(size: 24, weight: .medium))
                        .frame(width: 34)
                    Text("Change profile or add a server")
                        .font(.system(size: 23, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
            .buttonStyle(TheatreRowButtonStyle())

            HStack(spacing: 12) {
                Marque().fixedSize().scaleEffect(0.55, anchor: .leading).frame(width: 104, height: 28, alignment: .leading)
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    .font(.system(size: 20, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(TheatreTheme.mutedText)
            }
            .padding(.horizontal, 12)
        }
        .frame(width: 490)
        .focusSection()
    }

    private func sidebarBadge(for category: SettingsCategory) -> String? {
        switch category {
        case .ambience:
            let text = room.ambience.preferences.summaryText
            return text == "Off" ? nil : "On"
        case .together:
            if room.together.joined { return "SharePlay" }
            if room.party.active != nil { return "Joined" }
            return nil
        case .services:
            return room.desk.connected ? "Seerr" : nil
        default:
            return nil
        }
    }

    // MARK: - Right Detail Canvas

    private func detailPane(profile: Account) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 32) {
                switch selected {
                case .playback:
                    playbackPane(profile: profile)
                case .ambience:
                    AmbiencePreferencesContent(coordinator: room.ambience)
                        .focused($detailEntry, equals: .ambience)
                case .together:
                    togetherPane
                case .services:
                    servicesPane
                case .account:
                    accountPane(profile: profile)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 1140, alignment: .leading)
        }
        .id(selected)
        .scrollClipDisabled()
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .onExitCommand {
            // Back/Menu inside a scrolled detail pane returns cleanly to the category rail (never traps or aborts).
            sidebarFocus = selected
        }
    }

    private func playbackPane(profile: Account) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            paneHeading(
                title: "Playback & Quality",
                subtitle: "Saved separately for \(profile.name)."
            )
            QualityPreference(account: profile)
                .focused($detailEntry, equals: .playback)
            AutoplayControls(profile: profile)
            IntroPreference(key: "intro." + profile.id)
        }
    }

    private var togetherPane: some View {
        VStack(alignment: .leading, spacing: 22) {
            paneHeading(
                title: "Watch Together",
                subtitle: "Synchronize playback via Jellyfin SyncPlay or Apple SharePlay."
            )

            // Live connection card
            HStack(spacing: 16) {
                Circle()
                    .fill(room.party.online ? Color.sea : Color.amber)
                    .frame(width: 14, height: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(room.party.online ? "SyncPlay Connected" : "Waiting for Jellyfin")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Color.linen)
                    Text(
                        room.together.joined
                            ? "Active FaceTime SharePlay session."
                            : (room.party.active.map { "In group “\($0.groupName ?? "SyncPlay")”." } ?? "Create a group or join an active room below.")
                    )
                    .font(.system(size: 21))
                    .foregroundStyle(TheatreTheme.secondaryText)
                }
                Spacer()
            }
            .padding(26)
            .background(TheatreTheme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(TheatreTheme.hairline, lineWidth: 1))

            if room.together.joined {
                Button("Leave SharePlay") { room.together.leave() }
                    .buttonStyle(TheatreRowButtonStyle(destructive: true))
                    .focused($detailEntry, equals: .together)
            } else if let active = room.party.active {
                Button("Leave \(active.groupName ?? "group")") {
                    Task { await room.party.leave() }
                }
                .buttonStyle(TheatreRowButtonStyle(destructive: true))
                .focused($detailEntry, equals: .together)
            } else {
                Button {
                    guard room.party.online else {
                        room.error = "Reconnect to Jellyfin to create a SyncPlay group."
                        return
                    }
                    Task { await room.party.join() }
                } label: {
                    Label("Create SyncPlay group", systemImage: "plus.circle")
                }
                .buttonStyle(TheatreRowButtonStyle())
                .focused($detailEntry, equals: .together)
                .accessibilityHint(room.party.online ? "" : "Jellyfin is offline")

                ForEach(room.party.groups, id: \.groupID) { group in
                    Button {
                        Task { await room.party.join(group) }
                    } label: {
                        TheatreValueRowLabel(
                            title: "Join \(group.groupName ?? "group")",
                            value: "SyncPlay",
                            accentValue: true
                        )
                    }
                    .buttonStyle(TheatreRowButtonStyle())
                }

                Button {
                    Task { await room.party.list() }
                } label: {
                    Label("Refresh groups", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TheatreRowButtonStyle())
            }

            if let message = room.party.notice {
                Text(message)
                    .font(.system(size: 22))
                    .foregroundStyle(Color.amber)
            }
        }
    }

    private var servicesPane: some View {
        VStack(alignment: .leading, spacing: 28) {
            paneHeading(
                title: "Services & Safety",
                subtitle: "Connect Seerr to request titles, or lock this TV to a child’s profile."
            )

            VStack(alignment: .leading, spacing: 16) {
                Text("SEERR REQUESTS")
                    .font(.system(size: 19, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(Color.amber)

                if room.desk.connected {
                    Button {
                        Task {
                            await room.desk.disconnect()
                            if selected == .services && sidebarFocus == nil { detailEntry = .services }
                        }
                    } label: {
                        TheatreValueRowLabel(
                            title: "Disconnect Seerr",
                            value: room.desk.hostname,
                            accentValue: true
                        )
                    }
                    .buttonStyle(TheatreRowButtonStyle(destructive: true))
                    .focused($detailEntry, equals: .services)
                    .accessibilityIdentifier("seerr.disconnect")
                } else {
                    Button {
                        seerr = true
                    } label: {
                        TheatreValueRowLabel(title: "Connect Seerr", value: "Not connected")
                    }
                    .buttonStyle(TheatreRowButtonStyle())
                    .focused($detailEntry, equals: .services)
                    .accessibilityIdentifier("seerr.connect")
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                if room.archive.canManage {
                    Button { room.path.append(CloudRoute.manage) } label: {
                        TheatreValueRowLabel(title: "Automatic archiving and pins",
                                             value: room.archive.policy?.enabled == true ? "On" : "Off")
                    }.buttonStyle(TheatreRowButtonStyle())
                }
                Text("PARENTAL CONTROLS")
                    .font(.system(size: 19, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(Color.amber)

                if !room.party.joined && !room.together.joined {
                    Button {
                        kids = true
                    } label: {
                        TheatreValueRowLabel(title: "Kids mode", value: "Set PIN lock")
                    }
                    .buttonStyle(TheatreRowButtonStyle())

                    Text("Locks Foyer to a restricted Jellyfin profile with a 6-digit PIN and hides downloads, requests, SyncPlay, Top Shelf, and Ambience.")
                        .font(.system(size: 21))
                        .foregroundStyle(TheatreTheme.mutedText)
                } else {
                    Text("Leave SyncPlay or SharePlay before enabling Kids mode.")
                        .font(.system(size: 22))
                        .foregroundStyle(TheatreTheme.secondaryText)
                }
            }
        }
    }

    private func accountPane(profile: Account) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            paneHeading(
                title: "Account & Profiles",
                subtitle: "Signed in on this Apple TV."
            )

            VStack(alignment: .leading, spacing: 10) {
                Text(profile.name)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .foregroundStyle(Color.linen)
                Text(profile.server.absoluteString)
                    .font(.system(size: 22, design: .monospaced))
                    .foregroundStyle(TheatreTheme.secondaryText)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(26)
            .background(TheatreTheme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(TheatreTheme.hairline, lineWidth: 1))

            Button {
                removing = true
            } label: {
                Label("Sign out of \(profile.name)", systemImage: "rectangle.portrait.and.arrow.right")
            }
            .buttonStyle(TheatreRowButtonStyle(destructive: true))
            .focused($detailEntry, equals: .account)
        }
    }

    private func paneHeading(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 46, weight: .medium, design: .serif))
                .foregroundStyle(Color.linen)
            Text(subtitle)
                .font(.system(size: 23))
                .foregroundStyle(TheatreTheme.secondaryText)
        }
        .padding(.bottom, 6)
    }
}

private struct SidebarCategoryLabel: View {
    @Environment(\.isFocused) private var focused
    let category: SettingsCategory
    let selected: Bool
    let badge: String?

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: category.icon)
                .font(.system(size: 24, weight: .medium))
                .frame(width: 34)
            Text(category.rawValue)
            Spacer()
            if let badge {
                Text(badge)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(
                        focused
                            ? Color.theatre.opacity(0.75)
                            : (selected ? Color.amber : TheatreTheme.mutedText)
                    )
                    .lineLimit(1)
            }
        }
    }
}

private struct AutoplayControls: View {
    @AppStorage var stopAtEnd: Bool
    @AppStorage var credits: Bool

    init(profile: Account) {
        _stopAtEnd = AppStorage(wrappedValue: false, "stopAtEnd." + profile.id)
        _credits = AppStorage(wrappedValue: false, "duringCredits." + profile.id)
    }

    var body: some View {
        TheatreToggleRow(
            title: "Stop after each episode",
            subtitle: "Disable automatic countdown to the next episode.",
            isOn: $stopAtEnd
        )
        if !stopAtEnd {
            TheatreToggleRow(
                title: "Start next episode during final credits",
                subtitle: "Begins the Up Next countdown when credits markers start.",
                isOn: $credits
            )
        }
    }
}

private struct QualityPreference: View {
    @AppStorage var value: String

    init(account: Account) {
        _value = AppStorage(wrappedValue: Quality.original.rawValue, "quality." + account.id)
    }

    var body: some View {
        Menu {
            ForEach(Quality.allCases) { mode in
                Button((value == mode.rawValue ? "✓ " : "") + mode.rawValue) {
                    value = mode.rawValue
                }
            }
        } label: {
            TheatreValueRowLabel(title: "Playback quality", value: value, accentValue: true)
        }
        .buttonStyle(TheatreRowButtonStyle())
    }
}

private struct IntroPreference: View {
    @AppStorage var enabled: Bool

    init(key: String) {
        _enabled = AppStorage(wrappedValue: false, key)
    }

    var body: some View {
        TheatreToggleRow(
            title: "Skip detected intros automatically",
            subtitle: "Jumps past verified intro segments without pressing Select.",
            isOn: $enabled
        )
    }
}
