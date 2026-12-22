import SwiftUI

struct MakeSpace: View {
    @Environment(Room.self) private var room
    @Environment(\.dismiss) private var dismiss
    let target: SpaceTarget
    @State private var plan: SpacePlan?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var confirm = false
    @State private var submitted = false
    @State private var sending = false
    @State private var checkStatus = false
    private enum Control { case keep, progress, back }
    @FocusState private var focus: Control?

    private func progress() {
        switch target {
        case .restore: dismiss()
        case .download: checkStatus = true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(target.action).font(.headline).foregroundStyle(Color.amber)
                Text(target.title).font(.system(size: 52, weight: .semibold, design: .serif)).lineLimit(2)
                if case .download(_, let release) = target {
                    Text(release.release).font(.caption).lineLimit(2).foregroundStyle(TheatreTheme.secondaryText)
                }
                if submitted {
                    Text("Request sent. The server will continue even if you leave Foyer.")
                    Button("Check progress", action: progress).buttonStyle(TheatrePrimaryButtonStyle())
                        .focused($focus, equals: .progress)
                } else if let failure {
                    Text(failure).foregroundStyle(Color.amber)
                    HStack {
                        Button("Back") { dismiss() }.focused($focus, equals: .back)
                        Button("Check status", action: progress)
                        Button("Review again") { attempt += 1 }
                    }.buttonStyle(TheatreGlassButtonStyle())
                } else if let plan {
                    if plan.plan.isEmpty {
                        Text("There’s enough room now. Go back and refresh to continue.")
                        Button("Back") { dismiss() }.buttonStyle(TheatrePrimaryButtonStyle()).focused($focus, equals: .back)
                    } else {
                        Text("The server needs " + ArchivePresentation.extraSpace(plan.shortfall)
                             + " more. It can move these watched titles to Google Drive first.")
                        ForEach(plan.plan.indices, id: \.self) { i in
                            let item = plan.plan[i]
                            HStack {
                                Text(item.name).lineLimit(2)
                                Spacer()
                                if item.backed { Text("Backed up").foregroundStyle(Color.sea) }
                                Text(ArchivePresentation.formattedSize(item.saving)).monospacedDigit()
                            }.padding(18).background(TheatreTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                        }
                        Text("About " + gigabytes(plan.remaining / 1e9) + " will remain free, including the 10% reserve.")
                        Text("These titles will leave the playable library. The server rechecks viewing activity and pins before each move, so the final list may change.")
                            .foregroundStyle(TheatreTheme.secondaryText)
                        HStack(spacing: 24) {
                            Button("Keep on server") { dismiss() }.focused($focus, equals: .keep).buttonStyle(TheatreGlassButtonStyle())
                            Button(target.action + "…") { confirm = true }
                                .buttonStyle(TheatrePrimaryButtonStyle())
                                .accessibilityIdentifier("space.approve")
                        }.disabled(sending)
                    }
                } else { ProgressView("Checking watched titles…") }
            }.frame(width: 1320, alignment: .leading).padding(56)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EmptyStage().ignoresSafeArea())
        .task(id: attempt) {
            guard !submitted else { return }
            failure = nil
            plan = nil
            do {
                plan = try await room.archive.estimate(target)
                if !Task.isCancelled { focus = plan?.plan.isEmpty == true ? .back : .keep }
            } catch { if !Task.isCancelled { failure = explain(error); focus = .back } }
        }
        .navigationDestination(isPresented: $checkStatus) { Archived() }
        .confirmationDialog(target.action + " · " + target.title + "?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Cancel", role: .cancel) {}
            Button(target.action, role: .destructive) {
                guard let plan, !sending else { return }
                sending = true
                Task {
                    defer { sending = false }
                    do {
                        try await room.archive.approve(target, plan: plan)
                        submitted = true
                        focus = .progress
                        await room.downloads.refresh()
                    } catch {
                        await room.archive.refresh()
                        failure = explain(error) + " Check Archived before trying again."
                        focus = .back
                    }
                }
            }
        } message: { Text("This allows the server to archive watched, unpinned videos for everyone. Completed moves stay archived if you cancel later.") }
    }
}

struct SpaceRequestRow: View {
    @Environment(Room.self) private var room
    let request: SpaceRequest
    @State private var confirm = false
    private var waiting: Bool { request.status == "waiting" }
    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 8) {
                Text((waiting ? "Making room for " : "Couldn’t make room for ") + request.name)
                    .font(.headline).lineLimit(1)
                if waiting, let next = request.next, !next.isEmpty { Text("Next to archive · " + next).lineLimit(2) }
                if !waiting, let reason = request.reason, !reason.isEmpty { Text(reason).lineLimit(3) }
            }
            Spacer()
            Button(waiting ? "Cancel request…" : "Dismiss") { confirm = true }
                .buttonStyle(TheatreGlassButtonStyle(compact: true)).disabled(room.archive.sending)
        }
        .padding(22).background(TheatreTheme.surface, in: RoundedRectangle(cornerRadius: 20))
        .confirmationDialog((waiting ? "Cancel the request for " : "Dismiss the notice for ") + request.name + "?",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Back", role: .cancel) {}
            Button(waiting ? "Cancel request" : "Dismiss", role: waiting ? .destructive : nil) {
                Task {
                    do { try await room.archive.stop(request) }
                    catch { room.error = explain(error); await room.archive.refresh() }
                }
            }
        } message: {
            Text(waiting ? "Completed moves stay archived. This stops the pending request." : "This clears the notice.")
        }
    }
}
