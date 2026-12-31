import SwiftUI

struct FoyerRoot: View {
    @State private var viewer = ViewerLink()
    @State private var leftApp = false
    @State private var confirmingSignOut = false
    @State private var returning:Task<Void,Never>?
    private var covered:Bool {
        #if os(iOS)
        viewer.blocked || phase == .background
        #else
        viewer.blocked
        #endif
    }
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var viewer = viewer
        ZStack {
            Light.dark.ignoresSafeArea()
            if let room = viewer.room {
                LibraryWindow(room:room)
                    .id(ObjectIdentifier(room))
                    .opacity(covered ? 0 : 1)
                    .allowsHitTesting(!covered)
                    .accessibilityHidden(covered)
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
                        Button("Sign out",role:.destructive) { confirmingSignOut = true }.buttonStyle(.plain)
                            .confirmationDialog("Sign out of this library?",isPresented:$confirmingSignOut,titleVisibility:.visible) {
                                Button("Sign out",role:.destructive) { viewer.signOut() }
                            } message: { Text("Signing out removes any downloads on this device. Your server keeps the originals.") }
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
            guard let room = viewer.room else { return }
            #if os(iOS)
            if value == .inactive { return }
            #endif
            if value != .active {
                returning?.cancel()
                leftApp = true
                #if os(iOS)
                room.copies.leaveForeground()
                // A suspended player still needs clearance before reopening media.
                if let ticket = room.now, ticket.copy == nil { viewer.blocked = true }
                #endif
            } else if leftApp {
                leftApp = false
                returning = Task {
                    if viewer.blocked { await viewer.checkViewer() }
                    else if room.now == nil { await viewer.refreshAfterReturn(room) }
                }
            }
        }
    }
}
