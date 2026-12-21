import SwiftUI

/// Single-row entry point designed to drop cleanly into `App/Settings.swift` (`Preferences`).
struct AmbienceSettingsLink: View {
    let coordinator: AmbienceCoordinator
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            HStack {
                Text("Living room & ambience")
                Spacer()
                Text(coordinator.preferences.summaryText)
                    .font(.callout)
                    .foregroundStyle(coordinator.preferences.summaryText == "Off" ? .secondary : Color.amber)
            }
        }
        .navigationDestination(isPresented: $presented) {
            AmbiencePreferencesView(coordinator: coordinator)
        }
    }
}

/// Per-profile tvOS preferences for Idle Cover Wall, HomeKit playback scenes, and Title-page Theme Music.
struct AmbiencePreferencesView: View {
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
        if coordinator.restricted {
            VStack(spacing: 18) {
                Text("Ambience settings are unavailable in Kids mode.")
                    .font(.title2)
                    .foregroundStyle(Color.linen)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.theatre.ignoresSafeArea())
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Living room & ambience")
                            .font(.largeTitle)
                        Text("Saved per profile. All active features stay off until you enable them.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    coverWallSection
                    homeKitSection
                    themeMusicSection
                }
                .padding(44)
            }
            .frame(maxWidth: 1020)
            .buttonStyle(FoyerButton())
            .background(Color.theatre.ignoresSafeArea())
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
    }

    // MARK: - Cover Wall Section

    private var coverWallSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Idle cover wall")
                .font(.title2)
                .foregroundStyle(Color.amber)

            Toggle("Start cover wall when idle", isOn: $coordinator.preferences.coverWallEnabled)

            Menu("Style: \(coordinator.preferences.coverWallStyle.rawValue)") {
                ForEach(AmbienceWallStyle.allCases) { style in
                    Button("\(style.rawValue) — \(style.caption)") {
                        coordinator.preferences.coverWallStyle = style
                    }
                }
            }

            Menu("Start after: \(coordinator.preferences.coverWallIdleMinutes) minutes") {
                ForEach(AmbiencePreferences.idleMinuteOptions, id: \.self) { minutes in
                    Button("\(minutes) minutes") {
                        coordinator.preferences.coverWallIdleMinutes = minutes
                    }
                }
            }

            Toggle("Show living-room clock", isOn: $coordinator.preferences.coverWallShowClock)
            Toggle("Show spotlight title", isOn: $coordinator.preferences.coverWallShowTitles)

            Button("Preview cover wall") {
                coordinator.presentWallPreview()
            }

            Text("Uses your library artwork with gentle pixel orbit for OLED panels, and automatically yields to Apple TV sleep after 60 minutes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - HomeKit Scenes Section

    private var homeKitSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("HomeKit lighting scenes")
                .font(.title2)
                .foregroundStyle(Color.amber)

            Toggle("Trigger HomeKit scenes on playback", isOn: $coordinator.preferences.homeKitEnabled)

            Text(coordinator.scenes.status.explanation)
                .font(.callout)
                .foregroundStyle(coordinator.scenes.status.isActionable ? Color.sea : .secondary)

            if coordinator.preferences.homeKitEnabled {
                Button("Refresh Apple Home scenes") {
                    Task {
                        await coordinator.scenes.refreshScenes()
                        ensureDefaultHomeSelected()
                    }
                }

                if coordinator.scenes.homes.count > 1 {
                    Menu("Home: \(coordinator.scenes.homeName(for: selectedHomeID) ?? "Choose home")") {
                        ForEach(coordinator.scenes.homes) { home in
                            Button("\(home.name) (\(home.scenes.count) scenes)") {
                                coordinator.preferences.homeKitHomeID = home.id
                                coordinator.preferences.homeKitPlaySceneID = nil
                                coordinator.preferences.homeKitPauseSceneID = nil
                                coordinator.preferences.homeKitFinishSceneID = nil
                            }
                        }
                    }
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

                Menu("Pause delay: \(debounceLabel(coordinator.preferences.homeKitPauseDebounceSeconds))") {
                    ForEach(AmbiencePreferences.pauseDebounceOptions, id: \.self) { seconds in
                        Button(debounceLabel(seconds)) {
                            coordinator.preferences.homeKitPauseDebounceSeconds = seconds
                        }
                    }
                }

                Toggle("Active during evening hours only", isOn: $coordinator.preferences.homeKitScheduleEnabled)

                if coordinator.preferences.homeKitScheduleEnabled {
                    Menu("Active hours: \(coordinator.preferences.homeKitSchedule.formattedDescription)") {
                        ForEach(AmbienceScheduleWindow.presets) { preset in
                            Button(preset.label) {
                                coordinator.preferences.homeKitSchedule = preset.window
                            }
                        }
                    }
                }

                if coordinator.scenes.isSupported,
                   let homeID = selectedHomeID,
                   hasTestableScene
                {
                    HStack(spacing: 18) {
                        if let playID = coordinator.preferences.homeKitPlaySceneID,
                           availableScenes.contains(where: { $0.id == playID })
                        {
                            Button("Test start scene") {
                                Task {
                                    await coordinator.scenes.testScene(
                                        homeID: homeID,
                                        sceneID: playID,
                                        label: "Test start"
                                    )
                                }
                            }
                            .disabled(coordinator.scenes.isExecuting)
                        }
                        if let pauseID = coordinator.preferences.homeKitPauseSceneID,
                           availableScenes.contains(where: { $0.id == pauseID })
                        {
                            Button("Test pause scene") {
                                Task {
                                    await coordinator.scenes.testScene(
                                        homeID: homeID,
                                        sceneID: pauseID,
                                        label: "Test pause"
                                    )
                                }
                            }
                            .disabled(coordinator.scenes.isExecuting)
                        }
                        if let finishID = coordinator.preferences.homeKitFinishSceneID,
                           availableScenes.contains(where: { $0.id == finishID })
                        {
                            Button("Test finish scene") {
                                Task {
                                    await coordinator.scenes.testScene(
                                        homeID: homeID,
                                        sceneID: finishID,
                                        label: "Test finish"
                                    )
                                }
                            }
                            .disabled(coordinator.scenes.isExecuting)
                        }
                    }
                }

                if let summary = coordinator.scenes.lastTriggeredSummary {
                    Text("Last run: \(summary)")
                        .font(.caption)
                        .foregroundStyle(Color.sea)
                }
                if let error = coordinator.scenes.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.amber)
                }
            }

            Text("Lighting-only filter: Foyer only lists and runs Apple Home scenes whose actions solely control lightbulbs (or switches and outlets set to Display as Light in Apple Home) using power, brightness, hue, saturation, or color temperature. Scenes with locks, thermostats, blinds, speakers, or other accessories are excluded and blocked at execution.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Playback safety: failed loads never trigger pause or finish scenes, quick pauses cancel before lighting changes, and auto-next episodes keep lights dimmed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Theme Music Section

    private var themeMusicSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Title-page theme music")
                .font(.title2)
                .foregroundStyle(Color.amber)

            Toggle("Play theme songs on title pages", isOn: $coordinator.preferences.themeMusicEnabled)

            if coordinator.preferences.themeMusicEnabled {
                Menu("Volume: \(volumeLabel(coordinator.preferences.themeMusicVolume))") {
                    ForEach(AmbiencePreferences.themeVolumeOptions) { option in
                        Button(option.label) {
                            coordinator.preferences.themeMusicVolume = option.value
                        }
                    }
                }

                Menu("Start delay: \(String(format: "%.1f s", coordinator.preferences.themeMusicDwellSeconds))") {
                    ForEach(AmbiencePreferences.themeDwellOptions, id: \.self) { seconds in
                        Button(String(format: "%.1f seconds", seconds)) {
                            coordinator.preferences.themeMusicDwellSeconds = seconds
                        }
                    }
                }
            }

            Text(
                coordinator.theme.isAudibleCapable
                    ? "Streams Jellyfin theme songs directly without server transcoding, fades out after 90 seconds, and immediately mutes when playback, Cover Wall, or another audio app is active."
                    : "Theme audio playback is compiled out on Simulator (silent mode active)."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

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
        if let selectedID = selection.wrappedValue, !selectedID.isEmpty {
            current = coordinator.scenes.sceneName(for: selectedID, in: selectedHomeID)
                ?? "Unavailable (non-lighting or removed)"
        } else {
            current = "None"
        }
        return Menu("\(title): \(current)") {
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
        }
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
