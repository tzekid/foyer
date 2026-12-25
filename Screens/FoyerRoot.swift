import SwiftUI

struct FoyerRoot: View {
    @State private var viewer = ViewerLink()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var viewer = viewer
        ZStack {
            Light.dark.ignoresSafeArea()
            if let room = viewer.room {
                LibraryWindow(room:room)
                    .id(ObjectIdentifier(room))
                    .opacity(viewer.blocked ? 0 : 1)
                    .allowsHitTesting(!viewer.blocked)
                    .accessibilityHidden(viewer.blocked)
            }
            if viewer.busy || viewer.blocked && viewer.problem == nil {
                ProgressView("Opening your library…").padding(20)
            } else if let problem = viewer.problem {
                VStack(spacing:18) {
                    Text("Can’t open \(viewer.room?.library.account.name ?? viewer.saved?.name ?? "your library")")
                        .font(.marquee(32))
                    Text(problem).foregroundStyle(Light.quieter)
                    Button("Try again") {
                        Task {
                            if viewer.room != nil { await viewer.checkViewer() }
                            else { await viewer.retry() }
                        }
                    }.buttonStyle(CinemaButton(primary:true))
                    Button("Change server") { viewer.switching = true }
                        .buttonStyle(CinemaButton())
                    if viewer.saved != nil {
                        Button("Sign out",role:.destructive) { viewer.signOut() }.buttonStyle(.plain)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth:440)
                .padding(22)
            } else if viewer.room == nil {
                SignInPanel(changing:false)
            }
        }
        .sheet(isPresented:$viewer.switching) {
            SignInPanel(changing:true)
                #if os(macOS)
                .frame(width:510,height:590)
                #endif
                .preferredColorScheme(.dark)
        }
        .environment(viewer)
        .foregroundStyle(Light.paper)
        .tint(Light.blue)
        .task { await viewer.restore() }
        .onChange(of:phase) { _, value in
            #if os(iOS)
            if value == .background && viewer.room != nil { viewer.blocked = true }
            if value == .active && viewer.blocked { Task { await viewer.checkViewer() } }
            #endif
        }
    }
}
