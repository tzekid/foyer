import SwiftUI
import ImageIO

private enum Device {
    #if os(iOS)
    static let name = "iPhone"
    #else
    static let name = "Mac"
    #endif

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount:count,countStyle:.file)
    }
}

struct DeviceShortcut: View {
    let room: ScreeningRoom

    var body: some View {
        Button { room.showCopies = true } label: {
            Image(systemName:room.copies.running == nil ? "arrow.down.circle" : "arrow.down.circle.fill")
                #if os(iOS)
                .font(.system(size:25,weight:.medium))
                .frame(width:44,height:44)
                .background(.white.opacity(0.09),in:.circle)
                #else
                .font(.title2).frame(width:31,height:31)
                #endif
        }
        .buttonStyle(.plain)
        .help("On this \(Device.name)").accessibilityLabel("On this \(Device.name)")
    }
}

struct DeviceAction: View {
    @Environment(ViewerLink.self) private var viewer
    let room: ScreeningRoom
    let item: Title
    var compact = false

    @ViewBuilder var body: some View {
        if item.play && (viewer.canRemember || viewer.saved != nil) {
            let shelf = room.copies
            let entry = shelf.entries.first { $0.id == item.id }
            let active = shelf.running == item.id || shelf.queue.contains(item.id)
            let size = item.playbackMedia.flatMap { media -> Int64? in
                guard media.Protocol?.lowercased() == "file", let count = media.Size, count > 0 else { return nil }
                return count
            }
            let download = "Download to \(Device.name)" + (size.map { " · " + Device.bytes($0) } ?? "")
            let label = entry?.ready == true ? "On this \(Device.name)" :
                active ? "Downloading" : entry == nil ? download : entry?.problem == nil ? "View download" : "Check download"
            Button {
                if entry != nil { room.showCopies = true }
                else if viewer.saved?.device != room.library.account.device {
                    room.issue = "Turn on Stay signed in when you connect to keep downloads on this \(Device.name)."
                } else if !room.permitted {
                    room.issue = "Offline viewing needs Jellyfin download permission and a profile without viewing hours."
                } else {
                    shelf.save(item)
                }
            } label: {
                Label(label,systemImage:entry?.ready == true ? "checkmark.circle.fill" :
                        active ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .labelStyle(DeviceLabel(compact:compact))
            }
            .accessibilityLabel(label)
            .help(label)
        }
    }

    private struct DeviceLabel: LabelStyle {
        let compact: Bool
        func makeBody(configuration: Configuration) -> some View {
            HStack {
                configuration.icon
                if !compact { configuration.title }
            }
        }
    }
}

struct DeviceLibrary: View {
    @Environment(ViewerLink.self) private var viewer
    let room: ScreeningRoom
    @State private var reconnecting = false
    @State private var unreachable = false
    @State private var signout = false

    var body: some View {
        let entries = room.copies.entries
        let saved = entries.filter(\.ready)
        let progress = entries.filter { !$0.ready }
        VStack(alignment:.leading,spacing:16) {
            HStack {
                if room.offlineOnly {
                    Button(reconnecting ? "Connecting…" : "Try online") {
                        reconnecting = true
                        Task {
                            unreachable = !(await viewer.checkIn(room))
                            reconnecting = false
                            if !unreachable { room.showCopies = false }
                        }
                    }.disabled(reconnecting)
                    Spacer()
                    Button("Sign out",role:.destructive) { signout = true }
                } else {
                    Button { room.showCopies = false } label: { Label("Back",systemImage:"chevron.left") }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                }
            }.buttonStyle(CinemaButton(compact:true))
            VStack(alignment:.leading,spacing:5) {
                Text("On this \(Device.name)").font(.marquee(36)).accessibilityAddTraits(.isHeader)
                if !entries.isEmpty {
                    let bytes = entries.reduce(Int64.zero) { $0 + $1.received }
                    Text("\(Device.bytes(bytes)) on device  ·  \(saved.count) ready offline")
                        .foregroundStyle(Light.quieter).font(.subheadline)
                }
                if room.offlineOnly {
                    Text(unreachable ? "Still offline. Your saved videos are here." : "Offline  ·  \(room.library.account.viewer.Name)")
                        .foregroundStyle(Light.blue)
                }
            }
            if entries.isEmpty {
                ContentUnavailableView("Take a film or episode with you",systemImage:"arrow.down.circle",
                    description:Text("Choose Download on its page while connected to Wi-Fi. You can play the saved copy here without internet."))
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:14) {
                        if !progress.isEmpty {
                            Text("Downloads").font(.title3.bold())
                            Text("Keep Foyer open on Wi-Fi until the video is ready.").font(.subheadline).foregroundStyle(Light.quieter)
                            cards(progress)
                        }
                        if !saved.isEmpty {
                            if !progress.isEmpty { Text("Ready offline").font(.title3.bold()).padding(.top,10) }
                            cards(saved)
                        }
                    }.padding(.bottom,24)
                }
            }
        }
        .padding(.horizontal,21).padding(.top,16)
        .frame(maxWidth:1120,maxHeight:.infinity,alignment:.topLeading)
        .confirmationDialog("Remove downloads and sign out?",isPresented:$signout,titleVisibility:.visible) {
            Button("Sign out",role:.destructive) { viewer.signOut() }
        }
    }

    private func cards(_ entries: [DeviceShelf.Entry]) -> some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:270),spacing:14)],alignment:.leading,spacing:14) {
            ForEach(entries) { entry in
                LocalCard(room:room,entry:entry)
            }
        }
    }
}

private struct LocalCard: View {
    let room: ScreeningRoom
    let entry: DeviceShelf.Entry
    @State private var removing = false
    @State private var image: CGImage?
    private var shelf: DeviceShelf { room.copies }
    private var active: Bool { shelf.running == entry.id }
    private var queued: Bool { shelf.queue.contains(entry.id) }

    var body: some View {
        let item = entry.title
        VStack(alignment:.leading,spacing:11) {
            ZStack(alignment:.bottomLeading) {
                Rectangle().fill(Light.blue.opacity(0.13))
                if let image {
                    GeometryReader { proxy in
                        Image(decorative:image,scale:1).resizable().scaledToFill()
                            .frame(width:proxy.size.width,height:proxy.size.height).clipped()
                    }
                }
                LinearGradient(colors:[.clear,.black.opacity(0.91)],startPoint:.top,endPoint:.bottom)
                VStack(alignment:.leading,spacing:4) {
                    Text(item.headline).font(.title3.bold()).lineLimit(2)
                    if item.episode { Text("\(item.number)  \(item.Name)").lineLimit(2).font(.subheadline) }
                }.padding(14)
            }.frame(height:135).clipped()
            HStack {
                if let copy = entry.copy {
                    if entry.ready {
                        let _ = shelf.revision
                        let time = copy.position(for:room.library.account)
                        VStack(alignment:.leading,spacing:9) {
                            Text("\(FilmTime.length(max(0,copy.edition.duration-time)))\(time > 0 ? " left" : "")  ·  \(Device.bytes(copy.total))")
                                .font(.subheadline).foregroundStyle(Light.quieter)
                            if copy.missingCaptions > 0 {
                                Text("Some subtitle files weren’t available.").font(.caption)
                            }
                            Button { room.playCopy(copy) } label: {
                                Label(time > 0 ? "Resume" : "Play",systemImage:"play.fill")
                            }.buttonStyle(CinemaButton(primary:true,compact:true))
                        }
                    } else {
                        VStack(alignment:.leading,spacing:7) {
                            ProgressView(value:min(1,Double(entry.received)/Double(copy.total)))
                            Text("\(Device.bytes(entry.received)) of \(Device.bytes(copy.total))")
                                .monospacedDigit().font(.caption)
                        }
                    }
                }
                Spacer(minLength:4)
                if entry.ready, let copy = entry.copy {
                    Menu {
                        Button("Start over") { room.playCopy(copy,from:0) }
                        Button("Remove from this \(Device.name)",role:.destructive) { removing = true }
                    } label: {
                        Image(systemName:"ellipsis.circle").font(.title2).frame(width:44,height:44)
                    }.accessibilityLabel("More options for \(item.Name)")
                    #if os(macOS)
                    .menuStyle(.borderlessButton).fixedSize()
                    #endif
                }
            }.padding(.horizontal,14)
            if !entry.ready {
                VStack(alignment:.leading,spacing:10) {
                    Text(entry.problem ?? (active ? (entry.received == entry.copy?.total ? "Checking video…" :
                        entry.copy == nil ? "Checking availability…" : "Downloading…") : queued ? "Queued" : "Paused"))
                        .font(.subheadline).foregroundStyle(Light.quieter).fixedSize(horizontal:false,vertical:true)
                    HStack {
                        if active || queued {
                            Button("Pause") { shelf.stop(entry.id) }
                        } else if !room.offlineOnly {
                            Button(entry.received > 0 && entry.copy?.resumable == true ? "Continue" : "Retry") {
                                shelf.save(item)
                            }
                        }
                        Button("Remove",role:.destructive) { removing = true }
                    }.buttonStyle(CinemaButton(compact:true))
                }.padding(.horizontal,14)
            }
        }
        .padding(.bottom,14)
        .background(.white.opacity(0.065),in:.rect(cornerRadius:18))
        .clipShape(.rect(cornerRadius:18))
        .confirmationDialog("Remove \(item.Name) from this \(Device.name)?",isPresented:$removing,titleVisibility:.visible) {
            Button("Remove download",role:.destructive) {
                do { try shelf.remove(entry.id) }
                catch { room.issue = "Couldn’t remove the download. Try again." }
            }
        } message: { Text("Your server copy stays in your library.") }
        .task(id:entry.ready) {
            let cover = shelf.directory(entry.id).appending(path:"cover")
            guard entry.ready else { return }
            image = await Task.detached(priority:.utility) {
                guard let src = CGImageSourceCreateWithURL(cover as CFURL,nil) else { return nil as CGImage? }
                return CGImageSourceCreateImageAtIndex(src,0,nil)
            }.value
        }
    }
}
