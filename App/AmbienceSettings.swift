import SwiftUI

/// Single-row entry point for navigating to Living-Room Ambience preferences from any surface.
struct AmbienceSettingsLink: View {
    let coordinator: AmbienceCoordinator
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            TheatreValueRowLabel(
                title: "Living room & ambience",
                value: coordinator.preferences.summaryText,
                accentValue: coordinator.preferences.summaryText != "Off"
            )
        }
        .buttonStyle(TheatreRowButtonStyle())
        .navigationDestination(isPresented: $presented) {
            AmbiencePreferencesView(coordinator: coordinator)
        }
    }
}

/// Full-bleed dark-theatre standalone page (zero white pillarboxes on 16:9 TV screens).
struct AmbiencePreferencesView: View {
    @Bindable var coordinator: AmbienceCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            TheatreTheme.obsidian.ignoresSafeArea()

            if coordinator.restricted {
                VStack(spacing: 24) {
                    Text("Ambience settings are unavailable in Kids mode.")
                        .font(.system(size: 32, weight: .medium, design: .serif))
                        .foregroundStyle(Color.linen)
                    Button("Back") { dismiss() }
                        .buttonStyle(TheatrePrimaryButtonStyle())
                }
            } else {
                ScrollView(.vertical) {
                    AmbiencePreferencesContent(coordinator: coordinator)
                        .frame(maxWidth: 1140, alignment: .leading)
                        .padding(.horizontal, 84)
                        .padding(.vertical, 56)
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
            }
        }
    }
}

/// Reusable content view embedded inline in `Preferences` (2-pane Settings) and standalone `AmbiencePreferencesView`.
struct AmbiencePreferencesContent: View {
    @Bindable var coordinator: AmbienceCoordinator

    private var selectedHomeID: String? {
        if let saved = coordinator.preferences.homeKitHomeID,
           coordinator.scenes.homes.contains(where: { $0.id == saved })
        {
            return saved
        }
        return coordinator.scenes.homes.first?.id
    }

    private var availableScenes: [AmbienceSceneDescriptor] {
        coordinator.scenes.availableScenes(for: selectedHomeID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Living Room & Ambience")
                    .font(.system(size: 46, weight: .medium, design: .serif))
                    .foregroundStyle(Color.linen)
                Text("Saved per profile. Every active behaviour stays off until you enable it.")
                    .font(.system(size: 23))
                    .foregroundStyle(TheatreTheme.secondaryText)
            }

            coverWallSection
            homeKitSection
            themeMusicSection
        }
        .task {
            if coordinator.preferences.homeKitEnabled && coordinator.scenes.homes.isEmpty {
                await coordinator.scenes.refreshScenes()
                ensureDefaultHomeSelected()
            }
        }
        .onChange(of: coordinator.scenes.homes) { _, _ in
            ensureDefaultHomeSelected()
        }
    }

    // MARK: - Cover Wall Section

    private var coverWallSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("IDLE COVER WALL")

            TheatreToggleRow(
                title: "Start cover wall when idle",
                subtitle: "Displays your library posters or backdrops with OLED pixel orbit and 60-minute sleep handoff.",
                isOn: $coordinator.preferences.coverWallEnabled
            )

            Menu {
                ForEach(AmbienceWallStyle.allCases) { style in
                    Button("\(style.rawValue) — \(style.caption)") {
                        coordinator.preferences.coverWallStyle = style
                    }
                }
            } label: {
                TheatreValueRowLabel(
                    title: "Presentation style",
                    value: coordinator.preferences.coverWallStyle.rawValue,
                    accentValue: true
                )
            }
            .buttonStyle(TheatreRowButtonStyle())

            Menu {
                ForEach(AmbiencePreferences.idleMinuteOptions, id: \.self) { minutes in
                    Button("\(minutes) minutes") {
                        coordinator.preferences.coverWallIdleMinutes = minutes
                    }
                }
            } label: {
                TheatreValueRowLabel(
                    title: "Start after",
                    value: "\(coordinator.preferences.coverWallIdleMinutes) min"
                )
            }
            .buttonStyle(TheatreRowButtonStyle())

            TheatreToggleRow(
                title: "Show living-room clock",
                isOn: $coordinator.preferences.coverWallShowClock
            )

            TheatreToggleRow(
                title: "Show spotlight title",
                isOn: $coordinator.preferences.coverWallShowTitles
            )

            Button {
                coordinator.presentWallPreview()
            } label: {
                HStack {
                    Label("Preview cover wall", systemImage: "sparkles.tv")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 20, weight: .semibold))
                        .opacity(0.6)
                }
            }
            .buttonStyle(TheatreRowButtonStyle())
        }
    }

    // MARK: - HomeKit Scenes Section

    private var homeKitSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("HOMEKIT LIGHTING SCENES")

            TheatreToggleRow(
                title: "Trigger lighting scenes on playback",
                subtitle: "Only runs verified lighting-only scenes on Start, Pause, and Finish.",
                isOn: $coordinator.preferences.homeKitEnabled
            )

            // Clear capability / status card
            HStack(spacing: 16) {
                Circle()
                    .fill(coordinator.scenes.status.isActionable ? Color.sea : Color.amber)
                    .frame(width: 12, height: 12)
                Text(coordinator.scenes.status.explanation)
                    .font(.system(size: 22))
                    .foregroundStyle(coordinator.scenes.status.isActionable ? Color.sea : TheatreTheme.secondaryText)
                Spacer()
            }
            .padding(22)
            .background(TheatreTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(TheatreTheme.hairline, lineWidth: 1))

            if coordinator.preferences.homeKitEnabled {
                Button {
                    Task {
                        await coordinator.scenes.refreshScenes()
                        ensureDefaultHomeSelected()
                    }
                } label: {
                    Label("Refresh Apple Home scenes", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TheatreRowButtonStyle())

                if coordinator.scenes.homes.count > 1 {
                    Menu {
                        ForEach(coordinator.scenes.homes) { home in
                            Button("\(home.name) (\(home.scenes.count) lighting scenes)") {
                                coordinator.preferences.homeKitHomeID = home.id
                                coordinator.preferences.homeKitPlaySceneID = nil
                                coordinator.preferences.homeKitPauseSceneID = nil
                                coordinator.preferences.homeKitFinishSceneID = nil
                            }
                        }
                    } label: {
                        TheatreValueRowLabel(
                            title: "Apple Home",
                            value: coordinator.scenes.homeName(for: selectedHomeID) ?? "Choose home",
                            accentValue: true
                        )
                    }
                    .buttonStyle(TheatreRowButtonStyle())
                }

                if !availableScenes.isEmpty {
                    sceneMenu(
                        title: "On playback start",
                        selection: $coordinator.preferences.homeKitPlaySceneID
                    )
                    sceneMenu(
                        title: "On pause",
                        selection: $coordinator.preferences.homeKitPauseSceneID
                    )
                    sceneMenu(
                        title: "On playback finish",
                        selection: $coordinator.preferences.homeKitFinishSceneID
                    )
                }

                Menu {
                    ForEach(AmbiencePreferences.pauseDebounceOptions, id: \.self) { seconds in
                        Button(debounceLabel(seconds)) {
                            coordinator.preferences.homeKitPauseDebounceSeconds = seconds
                        }
                    }
                } label: {
                    TheatreValueRowLabel(
                        title: "Pause delay",
                        value: debounceLabel(coordinator.preferences.homeKitPauseDebounceSeconds)
                    )
                }
                .buttonStyle(TheatreRowButtonStyle())

                TheatreToggleRow(
                    title: "Active during evening hours only",
                    subtitle: "Avoids changing lights during daytime viewing.",
                    isOn: $coordinator.preferences.homeKitScheduleEnabled
                )

                if coordinator.preferences.homeKitScheduleEnabled {
                    Menu {
                        ForEach(AmbienceScheduleWindow.presets) { preset in
                            Button(preset.label) {
                                coordinator.preferences.homeKitSchedule = preset.window
                            }
                        }
                    } label: {
                        TheatreValueRowLabel(
                            title: "Active hours",
                            value: coordinator.preferences.homeKitSchedule.formattedDescription,
                            accentValue: true
                        )
                    }
                    .buttonStyle(TheatreRowButtonStyle())
                }

                if coordinator.scenes.isSupported,
                   let homeID = selectedHomeID,
                   hasTestableScene
                {
                    HStack(spacing: 16) {
                        if let playID = coordinator.preferences.homeKitPlaySceneID,
                           availableScenes.contains(where: { $0.id == playID })
                        {
                            Button("Test Start") {
                                Task {
                                    await coordinator.scenes.testScene(
                                        homeID: homeID,
                                        sceneID: playID,
                                        label: "Test start"
                                    )
                                }
                            }
                            .buttonStyle(TheatreGlassButtonStyle(compact: true))
                            .disabled(coordinator.scenes.isExecuting)
                        }
                        if let pauseID = coordinator.preferences.homeKitPauseSceneID,
                           availableScenes.contains(where: { $0.id == pauseID })
                        {
                            Button("Test Pause") {
                                Task {
                                    await coordinator.scenes.testScene(
                                        homeID: homeID,
                                        sceneID: pauseID,
                                        label: "Test pause"
                                    )
                                }
                            }
                            .buttonStyle(TheatreGlassButtonStyle(compact: true))
                            .disabled(coordinator.scenes.isExecuting)
                        }
                        if let finishID = coordinator.preferences.homeKitFinishSceneID,
                           availableScenes.contains(where: { $0.id == finishID })
                        {
                            Button("Test Finish") {
                                Task {
                                    await coordinator.scenes.testScene(
                                        homeID: homeID,
                                        sceneID: finishID,
                                        label: "Test finish"
                                    )
                                }
                            }
                            .buttonStyle(TheatreGlassButtonStyle(compact: true))
                            .disabled(coordinator.scenes.isExecuting)
                        }
                    }
                    .padding(.vertical, 6)
                }

                if let summary = coordinator.scenes.lastTriggeredSummary {
                    Text("Last run: \(summary)")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(Color.sea)
                }
                if let error = coordinator.scenes.lastError {
                    Text(error)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(Color.amber)
                }
            }

            Text("Lighting-only filter: Foyer only lists and runs Apple Home scenes whose actions solely control lightbulbs (or switches and outlets set to Display as Light in Apple Home) using power, brightness, hue, saturation, or color temperature. Scenes with locks, thermostats, blinds, speakers, or other accessories are excluded and blocked at execution.")
                .font(.system(size: 20))
                .foregroundStyle(TheatreTheme.mutedText)
                .padding(.top, 4)

            Text("Playback safety: failed loads never trigger pause or finish scenes, quick pauses cancel before lighting changes, and auto-next episodes keep lights dimmed.")
                .font(.system(size: 20))
                .foregroundStyle(TheatreTheme.mutedText)
        }
    }

    // MARK: - Theme Music Section

    private var themeMusicSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("TITLE-PAGE THEME MUSIC")

            TheatreToggleRow(
                title: "Play theme songs on title pages",
                subtitle: coordinator.theme.isAudibleCapable
                    ? "Direct streams Jellyfin theme songs (no transcode), fades out after 90 s, and mutes automatically on playback or other audio."
                    : "Theme audio playback is compiled out on Simulator (silent mode active).",
                isOn: $coordinator.preferences.themeMusicEnabled
            )

            if coordinator.preferences.themeMusicEnabled {
                Menu {
                    ForEach(AmbiencePreferences.themeVolumeOptions) { option in
                        Button(option.label) {
                            coordinator.preferences.themeMusicVolume = option.value
                        }
                    }
                } label: {
                    TheatreValueRowLabel(
                        title: "Volume",
                        value: volumeLabel(coordinator.preferences.themeMusicVolume),
                        accentValue: true
                    )
                }
                .buttonStyle(TheatreRowButtonStyle())

                Menu {
                    ForEach(AmbiencePreferences.themeDwellOptions, id: \.self) { seconds in
                        Button(String(format: "%.1f seconds", seconds)) {
                            coordinator.preferences.themeMusicDwellSeconds = seconds
                        }
                    }
                } label: {
                    TheatreValueRowLabel(
                        title: "Start delay",
                        value: String(format: "%.1f s", coordinator.preferences.themeMusicDwellSeconds)
                    )
                }
                .buttonStyle(TheatreRowButtonStyle())
            }
        }
    }

    // MARK: - Helpers

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 19, weight: .bold))
            .tracking(1.2)
            .foregroundStyle(Color.amber)
            .padding(.top, 6)
    }

    private var hasTestableScene: Bool {
        let validIDs = Set(availableScenes.map(\.id))
        return [
            coordinator.preferences.homeKitPlaySceneID,
            coordinator.preferences.homeKitPauseSceneID,
            coordinator.preferences.homeKitFinishSceneID,
        ].compactMap { $0 }.contains { validIDs.contains($0) }
    }

    private func sceneMenu(title: String, selection: Binding<String?>) -> some View {
        let current: String
        let isUnavailable: Bool
        if let selectedID = selection.wrappedValue, !selectedID.isEmpty {
            if let name = coordinator.scenes.sceneName(for: selectedID, in: selectedHomeID) {
                current = name
                isUnavailable = false
            } else {
                current = "Unavailable (non-lighting or removed)"
                isUnavailable = true
            }
        } else {
            current = "None"
            isUnavailable = false
        }
        return Menu {
            Button("None") {
                selection.wrappedValue = nil
            }
            ForEach(availableScenes) { scene in
                Button("\(scene.name) (\(scene.actionCount) light action\(scene.actionCount == 1 ? "" : "s"))") {
                    if coordinator.preferences.homeKitHomeID == nil {
                        coordinator.preferences.homeKitHomeID = scene.homeID
                    }
                    selection.wrappedValue = scene.id
                }
            }
        } label: {
            TheatreValueRowLabel(
                title: title,
                value: current,
                accentValue: !isUnavailable && current != "None"
            )
        }
        .buttonStyle(TheatreRowButtonStyle())
    }

    private func ensureDefaultHomeSelected() {
        guard coordinator.preferences.homeKitHomeID == nil,
              let firstHome = coordinator.scenes.homes.first
        else { return }
        coordinator.preferences.homeKitHomeID = firstHome.id
    }

    private func debounceLabel(_ seconds: Double) -> String {
        seconds <= 0.01 ? "Immediate" : String(format: "%.1f seconds", seconds)
    }

    private func volumeLabel(_ volume: Float) -> String {
        if let match = AmbiencePreferences.themeVolumeOptions.first(where: { abs($0.value - volume) < 0.03 }) {
            return match.label
        }
        return "\(Int((volume * 100).rounded()))%"
    }
}
