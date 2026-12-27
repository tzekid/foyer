import SwiftUI

@main
struct FoyerMac: App {
    @NSApplicationDelegateAdaptor(PlaybackExit.self) private var playbackExit

    var body: some Scene {
        Window("Foyer",id:"foyer") {
            FoyerRoot()
                .frame(minWidth:860,minHeight:560)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width:1170,height:752)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing:.newItem) {}
            PlayerCommands()
        }
    }
}
