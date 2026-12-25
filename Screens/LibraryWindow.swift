import SwiftUI

struct LibraryWindow: View {
    let room: ScreeningRoom

    var body: some View {
        WatchView(room:room)
    }
}
