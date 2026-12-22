import SwiftUI

struct CloudPoster: View {
    @Environment(Room.self) private var room
    let id: String
    let title: String
    let width: CGFloat
    var episode: CloudEpisode? = nil
    @State private var bitmap: UIImage?
    @State private var loaded: URL?

    var body: some View {
        let api = room.jelly
        let image = api.cloudImage(id: id, episode: episode)
        ZStack {
            TheatreTheme.elevated
            if loaded == image, let bitmap {
                if episode == nil, bitmap.size.width > bitmap.size.height {
                    // Preserve the full widescreen still within a portrait gallery.
                    Image(uiImage: bitmap).resizable().scaledToFill().blur(radius: 22).opacity(0.36)
                    Image(uiImage: bitmap).resizable().scaledToFit()
                        .frame(width: width)
                } else {
                    Image(uiImage: bitmap).resizable().scaledToFill()
                }
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "icloud").font(.title2)
                    Text(title).lineLimit(2).font(.caption).multilineTextAlignment(.center)
                }.padding().foregroundStyle(Color.linen.opacity(0.85))
            }
        }
        .frame(width: width, height: episode == nil ? width * 1.5 : width * 9 / 16).clipped()
        .task(id: image) {
            guard room.archive.canManage, let image else { return }
            let value = await Artwork.shared.fetch(image, profile: api.profile, maxWidth: Int(width * 2))
            guard !Task.isCancelled else { return }
            loaded = image
            bitmap = value
        }
    }
}

struct CloudMove: View {
    @Environment(Room.self) private var room
    @Environment(\.dismiss) private var dismiss
    let target: ArchiveTarget
    @State private var preview: CloudPreview?
    @State private var provider = "google"
    @State private var failure: String?
    @State private var request = 0
    @State private var confirm = false
    @State private var sent: String?
    @State private var submitting = false
    @State private var showArchive = false
    @FocusState private var keepFocused: Bool

    private var providerName: String { provider == "icloud" ? "iCloud Drive" : "Google Drive" }
    var body: some View {
        Group {
            if let sent {
                ArchiveDetail(id: sent)
            } else if let preview {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        Text("Move to cloud").font(.headline).foregroundStyle(Color.amber)
                        Text(preview.title).font(.system(size: 58, weight: .semibold, design: .serif)).lineLimit(3)
                        Text(preview.scope + "   ·   " + ArchivePresentation.formattedSize(preview.amount))
                        HStack(spacing: 18) {
                            if preview.providers.google { providerButton("google", "Google Drive") }
                            if preview.providers.icloud { providerButton("icloud", "iCloud Drive") }
                        }
                        if !preview.providers.google && !preview.providers.icloud {
                            Text("Connect a storage provider on the server first.").foregroundStyle(Color.amber)
                        } else {
                            Text(provider == "google" ? (preview.backed == true
                                 ? "A backup already exists on Google Drive. Removing the local copy can begin immediately."
                                 : "Your server uploads directly to Google Drive.")
                                 : preview.providers.awake ? "Keep your Mac awake until the transfer finishes."
                                 : "This transfer will wait for your Mac to connect to iCloud Drive.")
                            Text("After verification, this leaves the playable library and frees about " +
                                 ArchivePresentation.formattedSize(preview.reclaimable_bytes) +
                                 ". Restore it from Archived to watch again.")
                            if preview.pinned {
                                Text("Pinned against automatic moves. This manual move still removes the local copy.")
                                    .foregroundStyle(Color.amber)
                            }
                            if let shortage = preview.projected_shortfall, shortage > 0 {
                                Text("You’d need another " + ArchivePresentation.extraSpace(shortage)
                                     + " free before restoring it.").foregroundStyle(Color.amber)
                            }
                            ForEach(preview.notes.indices, id: \.self) { i in
                                Text(preview.notes[i]).foregroundStyle(TheatreTheme.secondaryText)
                            }
                        }
                        if let failure { Text(failure).foregroundStyle(Color.amber) }
                        HStack(spacing: 24) {
                            Button("Keep on server") { dismiss() }.buttonStyle(TheatreGlassButtonStyle())
                                .focused($keepFocused)
                            if preview.providers.supports(provider) && failure == nil {
                                Button("Move to " + providerName + "…") { confirm = true }
                                    .buttonStyle(TheatrePrimaryButtonStyle())
                                    .accessibilityIdentifier("cloud.move")
                            }
                            if failure != nil {
                                Button("Check Archived") { showArchive = true }
                                    .buttonStyle(TheatreGlassButtonStyle())
                            }
                        }.disabled(submitting)
                        if submitting { ProgressView("Starting transfer…") }
                    }.frame(maxWidth: 1320, alignment: .leading).padding(48)
                }
                .confirmationDialog("Move " + preview.title + " · " + preview.scope + " to " + providerName + "?",
                                    isPresented: $confirm, titleVisibility: .visible) {
                    Button("Keep on server", role: .cancel) {}
                    Button("Move to cloud", role: .destructive) { submit(preview) }
                } message: { Text("Everyone will need to restore this selection before watching it again.") }
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t check this selection", systemImage: "icloud.slash")
                } description: { Text(failure) } actions: {
                    Button("Try again") { request += 1 }
                    Button("Back") { dismiss() }
                }
            } else { ProgressView("Checking files and storage…") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EmptyStage().ignoresSafeArea())
        .navigationDestination(isPresented: $showArchive) { Archived() }
        .task(id: request) {
            guard sent == nil, preview == nil else { return }
            failure = nil
            do {
                let fresh = try await room.archive.preview(target)
                try Task.checkCancellation()
                provider = fresh.providers.google ? "google" : "icloud"
                preview = fresh
                keepFocused = true
            } catch { if !Task.isCancelled { failure = explain(error) } }
        }
    }

    private func providerButton(_ key: String, _ name: String) -> some View {
        Button { provider = key } label: {
            Label(name, systemImage: key == provider ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(TheatreGlassButtonStyle(selected: key == provider))
        .disabled(submitting)
    }

    private func submit(_ preview: CloudPreview) {
        guard !submitting else { return }
        submitting = true
        let selected = provider
        Task {
            defer { submitting = false }
            do { sent = try await room.archive.move(preview, provider: selected) }
            catch {
                failure = explain(error) + " Check Archived before submitting another move."
                keepFocused = true
                await room.archive.refresh()
            }
        }
    }
}

struct CloudSettings: View {
    @Environment(Room.self) private var room
    @State private var change: Change?
    @State private var backupChange: Bool?
    @State private var failure: String?
    private struct Change {
        let target: ArchiveTarget?
        let enabled: Bool
        let question: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Automatic archiving").font(.system(size: 48, weight: .bold))
                Text("When space runs low, the server can move watched titles to Google Drive to keep 10% free. Pinned movies and shows stay on the server.")
                if let space = room.archive.space {
                    Text(gigabytes(space.free / 1e9) + " free   ·   " + gigabytes(space.floor / 1e9) + " kept free on the server")
                        .foregroundStyle(TheatreTheme.secondaryText)
                }
                if let policy = room.archive.policy {
                    Button {
                        change = Change(target: nil, enabled: !policy.enabled,
                                        question: policy.enabled ? "Pause automatic archiving?" : "Turn on automatic archiving?")
                    } label: {
                        TheatreValueRowLabel(title: "Automatic archiving", value: policy.enabled ? "On" : "Off")
                    }.accessibilityIdentifier("cloud.policy")
                    .disabled(!policy.enabled && room.archive.providers?.google != true)
                    if !policy.enabled && policy.reason == "cancelled" {
                        Text("Paused after a cancelled move.").foregroundStyle(Color.amber)
                    }
                    if room.archive.providers?.google != true {
                        Text("Automatic moves require Google Drive.").foregroundStyle(Color.amber)
                    }
                    if let backup = room.archive.listing?.backup {
                        Button { backupChange = !backup.enabled } label: {
                            TheatreValueRowLabel(title: "Back up after \(backup.threshold)% watched", value: backup.enabled ? "On" : "Off")
                        }
                        .disabled(!backup.enabled && room.archive.providers?.google != true)
                        .accessibilityIdentifier("cloud.backup")
                        if let status = backup.activity {
                            Text(status).foregroundStyle(Color.amber).font(.body)
                        }
                        Text("The server backs up watched titles to Google Drive in the background. The video stays playable here. Pins prevent automatic removal.")
                            .foregroundStyle(TheatreTheme.secondaryText)
                    }
                    Text("Pinned to this server").font(.title2).padding(.top, 16)
                    Text("Pin a title from its details page. A show pin covers every season.")
                        .font(.body).foregroundStyle(TheatreTheme.secondaryText)
                    ForEach(policy.pins) { pin in
                        Button {
                            change = Change(target: .storage(pin.id), enabled: false,
                                            question: "Allow automatic archiving of " + pin.title + "?")
                        } label: { TheatreValueRowLabel(title: pin.title, value: "Unpin…") }
                    }
                }
                if let error = failure ?? room.archive.failure { Text(error).foregroundStyle(Color.amber) }
            }
            .disabled(room.archive.sending)
            .buttonStyle(TheatreRowButtonStyle())
            .frame(width: 1350, alignment: .leading).padding(44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EmptyStage().ignoresSafeArea())
        .task { await room.archive.refresh() }
        .confirmationDialog(backupChange == true ? "Enable Google Drive backups?" : "Pause Google Drive backups?",
                            isPresented: Binding(get: { backupChange != nil }, set: { if !$0 { backupChange = nil } }),
                            titleVisibility: .visible, presenting: backupChange) { value in
            Button("Cancel", role: .cancel) {}
            Button(value ? "Enable backups" : "Pause backups") {
                Task {
                    failure = nil
                    do { try await room.archive.configureBackup(value) }
                    catch { failure = explain(error) }
                }
            }
        } message: { _ in Text("This changes background backups for everyone. Existing library files stay in place.") }
        .confirmationDialog(change?.question ?? "", isPresented: Binding(
            get: { change != nil }, set: { if !$0 { change = nil } }
        ), titleVisibility: .visible, presenting: change) { selection in
            Button("Cancel", role: .cancel) {}
            Button(selection.target == nil ? (selection.enabled ? "Turn on" : "Pause") : "Unpin", role: selection.enabled ? nil : .destructive) {
                Task {
                    failure = nil
                    do { try await room.archive.configure(target: selection.target, enabled: selection.enabled) }
                    catch { failure = explain(error) }
                }
            }
        } message: { _ in Text("This changes the storage policy for the whole household.") }
    }
}
