import SwiftUI

struct LibraryWindow: View {
    @Environment(ViewerLink.self) private var viewer
    @Bindable var room: ScreeningRoom

    var body: some View {
        ZStack {
            Group {
                if room.offlineOnly || room.showCopies { DeviceLibrary(room:room) }
                else { navigation }
            }
                .opacity(room.now == nil ? 1 : 0)
                .disabled(room.now != nil)
                .allowsHitTesting(room.now == nil)
                .accessibilityHidden(room.now != nil)
            if let ticket = room.now {
                PlaybackView(room:room,showing:ticket).id(ticket.id)
            }
        }
        .onAppear { [weak room,weak viewer] in
            guard let room,let viewer else { return }
            viewer.attach(room)
        }
        #if FOYER_HOUSEHOLD
        .overlay(alignment:.top) {
            if let message = room.serverMessage, room.transfers == nil, room.now == nil {
                Text(message.text).font(.headline).padding(14)
                    .background(.regularMaterial,in:.rect(cornerRadius:15)).padding()
                    .allowsHitTesting(false)
                    .task(id:message.id) {
                        AccessibilityNotification.Announcement(message.text).post()
                        do { try await Task.sleep(for:.seconds(6)) } catch { return }
                        if room.serverMessage?.id == message.id { room.serverMessage = nil }
                    }
            }
        }
        .sheet(item:$room.transfers) { flow in
            ServerDownloads(room:room,flow:flow)
        }
        #endif
        .sheet(isPresented:$room.settings) {
            SettingsPanel(room:room)
                #if os(macOS)
                .frame(minWidth:535,idealWidth:570,minHeight:455,idealHeight:629)
                #endif
                .preferredColorScheme(.dark)
        }
        .alert("Foyer",isPresented:Binding(get:{ room.issue != nil },set:{ if !$0 { room.issue = nil } })) {
            Button("OK") { room.issue = nil }
        } message: { Text(room.issue ?? "") }
        .task(id:room.now?.copy == nil ? room.now?.id : nil) {
            guard let ticket = room.now, ticket.copy == nil else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
                if !viewer.blocked && room.now != nil {
                    await viewer.checkIn(room)
                }
            }
        }
    }

    @ViewBuilder private var navigation: some View {
        #if os(iOS)
        TabView(selection:$room.section) {
            ForEach(RoomSection.allCases,id:\.self) { tab in
                NavigationStack(path:path(tab)) {
                    top(tab)
                        .toolbar(.hidden,for:.navigationBar)
                        .navigationDestination(for:Route.self) { target in
                            RoomDestination(room:room,target:target)
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbarBackground(.hidden,for:.navigationBar)
                                .toolbar(.hidden,for:.tabBar)
                        }
                }
                .toolbarBackground(.visible,for:.tabBar)
                .tabItem { Label(tab.rawValue,systemImage:tab.icon) }
                .tag(tab)
            }
        }
        #else
        VStack(spacing:0) {
            WindowTop(room:room)
            Divider()
            ZStack {
                let route = room.path[room.section] ?? []
                top(room.section)
                    .id(room.section)
                    .opacity(route.isEmpty ? 1 : 0)
                    .disabled(!route.isEmpty)
                    .allowsHitTesting(route.isEmpty)
                    .accessibilityHidden(!route.isEmpty)
                if let target = route.last {
                    RoomDestination(room:room,target:target)
                        .id(target)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .background(Light.dark)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .background(Light.backdrop(cool:room.section == .watch))
        #endif
    }

    private func path(_ tab:RoomSection) -> Binding<[Route]> {
        Binding(get:{ room.path[tab] ?? [] },set:{ room.path[tab] = $0 })
    }

    @ViewBuilder private func top(_ tab:RoomSection) -> some View {
        switch tab {
        case .watch: WatchView(room:room)
        case .films: CollectionView(room:room,shows:false)
        case .shows: CollectionView(room:room,shows:true)
        case .search: LookupView(room:room)
        }
    }
}

#if os(macOS)
private struct WindowTop: View {
    @Bindable var room: ScreeningRoom
    @FocusState private var typing: Bool
    var body: some View {
        let canReturn = room.path[room.section]?.isEmpty == false || room.section == .search
        HStack(spacing:9) {
            Button { room.back() } label:{
                Image(systemName:"chevron.left").font(.body.weight(.semibold))
                    .frame(width:32,height:31).background(.white.opacity(0.1),in:.rect(cornerRadius:8))
            }.buttonStyle(.plain)
                .help("Back").accessibilityLabel("Back").keyboardShortcut("[",modifiers:.command)
                .background {
                    if canReturn && room.now == nil {
                        Button("Back") { typing = false; room.back() }
                            .keyboardShortcut(.cancelAction)
                            .opacity(0).accessibilityHidden(true)
                    }
                }
                .disabled(!canReturn).opacity(canReturn ? 1 : 0).accessibilityHidden(!canReturn)
            ForEach(Array(RoomSection.allCases.dropLast().enumerated()),id:\.offset) { i,tab in
                Button {
                    if room.section == tab { room.path[tab] = [] }
                    room.section = tab
                    typing = false
                } label: {
                    Text(tab.rawValue).font(.system(.body,weight:.semibold))
                        .padding(.horizontal,13).frame(height:31)
                        .background(.white.opacity(tab == room.section ? 0.145 : 0),in:.rect(cornerRadius:7))
                        .contentShape(.rect)
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(tab == room.section ? .isSelected : [])
                    .keyboardShortcut(KeyEquivalent(Character(String(i+1))),modifiers:.command)
            }
            Spacer(minLength:12)
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(Light.quieter)
                TextField(room.section == .search ? room.lookup.prompt : "Search",text:$room.search)
                    .textFieldStyle(.plain)
                    .focused($typing)
                    // AppKit can assign focus here when a grid becomes inactive.
                    // Navigate only on a deliberate click, edit, submit or shortcut.
                    .simultaneousGesture(TapGesture().onEnded { room.toSearch() })
                    .onChange(of:room.search) { _, _ in
                        if typing {
                            // Typing into a different tab's search field starts locally.
                            if room.section != .search { room.lookup.source = .local }
                            room.toSearch()
                        }
                    }
                    .onChange(of:room.editSearch) { _,_ in
                        #if FOYER_HOUSEHOLD
                        guard room.transfers == nil else { return }
                        #endif
                        typing = true
                    }
                    .onKeyPress(.downArrow) {
                        guard typing else { return .ignored }
                        room.toSearch()
                        typing = false
                        room.chooseResult += 1
                        return .handled
                    }
                    .onSubmit {
                        room.toSearch()
                        typing = false
                        room.chooseResult += 1
                    }
                    .onExitCommand { typing = false; room.back() }
                if !room.search.isEmpty {
                    Button { room.toSearch(); room.search = ""; typing = true } label:{
                        Image(systemName:"xmark.circle.fill")
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal,11)
            .frame(width:231,height:32)
            .background(.white.opacity(0.09),in:.rect(cornerRadius:8))
            .overlay { RoundedRectangle(cornerRadius:8).strokeBorder(typing ? Light.blue : .clear,lineWidth:2) }
            .background {
                Button("Search") { room.toSearch(); typing = true }
                    .keyboardShortcut("f",modifiers:.command)
                    .frame(width:0,height:0).opacity(0).accessibilityHidden(true)
            }
            DeviceShortcut(room:room)
            #if FOYER_HOUSEHOLD
            if room.library.account.server.hasHousehold {
                Button { room.downloads() } label: {
                    Image(systemName:"externaldrive").font(.title2).frame(width:31,height:31)
                }.buttonStyle(.plain).help("Server downloads").accessibilityLabel("Server downloads")
            }
            #endif
            Button { room.settings = true } label: {
                Image(systemName:"gearshape.fill").font(.title3).frame(width:35,height:33).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("Settings").help("Settings")
                .keyboardShortcut(",",modifiers:.command)
        }
        .padding(.horizontal,18)
        .padding(.vertical,9)
        .frame(height:51)
    }
}
#endif

struct RoomDestination: View {
    let room: ScreeningRoom
    let target: Route

    var body: some View {
        Group {
            if let credit = target.person {
                PersonPage(room:room,person:credit)
            } else if let title = target.preview {
                if let choice = target.episodes {
                    EpisodeBrowser(room:room,show:title,choice:choice)
                } else if title.Type == "Person" {
                    PersonPage(room:room,person:Credit(person:title))
                } else {
                    FeaturePage(room:room,preview:title)
                }
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Light.backdrop(cool:false))
    }
}
