import SwiftUI

struct PlayOnTV:View {
    let room:ScreeningRoom
    let item:Title
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var choices:[TVSession.Destination]?
    @State private var refresh = 0
    @State private var sending:Task<Void,Never>?
    @State private var target:String?
    @State private var playing:TVSession?
    @State private var problem:String?

    var body:some View {
        Group {
            #if os(iOS)
            if let playing {
                TVRemote(room:room,playing:playing)
            } else { picker }
            #else
            picker.frame(minWidth:436,idealWidth:498,minHeight:431,idealHeight:550)
            #endif
        }
        .background(Light.backdrop(cool:true).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onDisappear { sending?.cancel() }
        .onChange(of:phase) { _,state in
            if state == .active, sending == nil, playing == nil { refresh += 1 }
        }
    }

    private var picker:some View {
        VStack(spacing:0) {
            HStack {
                Text("Play on TV").font(.marquee(31)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(playing != nil ? "Done" : "Close") { dismiss() }
                    .buttonStyle(CinemaButton(compact:true)).keyboardShortcut(.cancelAction)
            }.padding(.horizontal,21).padding(.vertical,17)
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if let image = item.landscape {
                        Color.clear.aspectRatio(1.95,contentMode:.fit)
                            .overlay { ArtworkView(image,in:room.gallery,width:900) }
                            .clipShape(.rect(cornerRadius:16))
                    }
                    VStack(alignment:.leading,spacing:6) {
                        Text(item.headline).font(.title2.bold())
                        if item.episode { Text(item.number + "  " + item.Name) }
                        if let cut = item.cuts.first(where:{ $0.id == item.id }) {
                            Text(cut.description).font(.callout).foregroundStyle(Light.quieter)
                        }
                    }
                    if let playing {
                        Label("Playing on " + playing.name,systemImage:"checkmark.circle.fill")
                            .foregroundStyle(Light.blue)
                    } else if let problem {
                        Text(problem).foregroundStyle(Light.paper)
                        checkAgain
                    } else if let target {
                        ProgressView("Waiting for " + target + "…")
                        Text("Only the TV can confirm playback.").foregroundStyle(Light.quieter)
                    } else if let choices {
                        if choices.isEmpty {
                            Text("No TV ready").font(.headline)
                            Text("On Apple TV, open Foyer Cinema. In Settings → TV remote, choose Start and control. Return to Watch and use \(room.library.account.viewer.Name) on both screens.")
                                .foregroundStyle(Light.quieter).lineSpacing(3)
                            checkAgain
                        } else {
                            ForEach(choices) { tv in
                                Button { start(tv) } label: {
                                    Label("Play on " + tv.name,systemImage:"play.tv.fill")
                                        .frame(maxWidth:.infinity)
                                }.buttonStyle(CinemaButton(primary:true))
                            }
                            Text("The TV uses your last saved place and its own sound and subtitle settings.")
                                .font(.callout).foregroundStyle(Light.quieter)
                        }
                    } else { ProgressView("Looking for a TV on Watch…") }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,21).padding(.bottom,22)
            }
        }
        .task(id:refresh) {
            guard sending == nil, playing == nil else { return }
            choices = nil
            problem = nil
            do {
                let ready = try await TVSession.waiting(in:room.library)
                if !Task.isCancelled { choices = ready }
            } catch { failure(error) }
        }
    }

    private var checkAgain:some View {
        Button("Check again") { refresh += 1 }.buttonStyle(CinemaButton())
    }

    private func start(_ tv:TVSession.Destination) {
        guard sending == nil, phase == .active else { return }
        target = tv.name
        sending = Task {
            defer { sending = nil; target = nil }
            do {
                let started = try await tv.start(item,in:room.library)
                if !Task.isCancelled { playing = started }
            } catch { failure(error) }
        }
    }

    private func failure(_ error:Error) {
        if Task.isCancelled { return }
        if error as? Failure == .expired { room.expire?(); return }
        problem = (error as? TVSession.Problem)?.localizedDescription ?? Failure.accessError(error)
    }
}
