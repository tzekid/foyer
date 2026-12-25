import SwiftUI

struct LibraryWindow: View {
    @Environment(ViewerLink.self) private var viewer
    let room: ScreeningRoom

    var body: some View {
        ZStack {
            WatchView(room:room)
                .opacity(room.now == nil ? 1 : 0)
                .allowsHitTesting(room.now == nil)
                .accessibilityHidden(room.now != nil)
            if let ticket = room.now {
                PlaybackView(room:room,showing:ticket).id(ticket.id)
            }
        }
        .onAppear { [weak room,weak viewer] in
            guard let room,let viewer else { return }
            room.expire = { [weak viewer,weak room] in
                if viewer?.room === room { viewer?.expire() }
            }
            room.verify = { [weak viewer,weak room] in
                guard let viewer,viewer.room === room else { return }
                Task { await viewer.checkViewer() }
            }
        }
    }
}
