#if FOYER_HOUSEHOLD
import SwiftUI

/// The queue, directory and one-off reviews have the lifetime of the sheet.
/// Nothing in this workflow is written to the viewer's library search history.
@MainActor @Observable
final class HouseholdFlow: Identifiable {
    enum Page {
        case catalog(String), film(String), order(House.Film,House.Copy)
        case cancellation(House.Job), removal(House.File)
    }
    struct Stop: Hashable {
        let id = UUID()
        let page: Page
        static func == (lhs:Self,rhs:Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher:inout Hasher) { hasher.combine(id) }
    }
    let service:House.Service
    var path:[Stop] = []
    var receipt:String?
    var refresh = 0
    var sending = false
    var storage = false

    init(_ library:Library, search:String?) {
        service = House.Service(library)
        if let search { push(.catalog(search)) }
    }

    func push(_ page:Page) {
        receipt = nil
        path.append(Stop(page:page))
    }

    func finish(_ message:String, storage:Bool = false) {
        receipt = message
        self.storage = storage
        refresh += 1
        path.removeAll()
    }
}

struct ServerDownloads: View {
    let room:ScreeningRoom
    @Bindable var flow:HouseholdFlow

    var body:some View {
        NavigationStack(path:$flow.path) {
            ServerQueue(room:room,flow:flow)
                .navigationDestination(for:HouseholdFlow.Stop.self) { step in
                    switch step.page {
                    case .catalog(let text): FileDirectory(room:room,flow:flow,query:text)
                    case .film(let id): RequestedTitle(room:room,flow:flow,id:id)
                    case .order(let film,let copy): OrderReview(flow:flow,film:film,copy:copy)
                    case .removal(let file):
                        RemovalReview(flow:flow) { try await flow.service.preview(file) }
                    case .cancellation(let job):
                        RemovalReview(flow:flow) { try await flow.service.preview(job) }
                    }
                }
        }
        .interactiveDismissDisabled(flow.sending)
        #if os(macOS)
        .frame(minWidth:550,idealWidth:685,minHeight:455,idealHeight:626)
        #endif
        .preferredColorScheme(.dark)
        .environment(flow)
        .environment(room)
        .tint(Light.blue)
    }
}

private struct ServerPage<Content:View>:View {
    @Environment(HouseholdFlow.self) private var flow
    @Environment(ScreeningRoom.self) private var room
    @Environment(\.dismiss) private var back
    let title:String
    let content:Content

    init(_ title:String,@ViewBuilder content:()->Content) {
        self.title = title
        self.content = content()
    }

    var body:some View {
        VStack(spacing:0) {
            #if os(iOS)
            if flow.path.isEmpty { header }
            #else
            header
            #endif
            content
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background(Light.backdrop(cool:true).ignoresSafeArea())
        #if os(iOS)
        .navigationTitle(title)
        .toolbar(flow.path.isEmpty ? .hidden : .visible,for:.navigationBar)
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("Close") { room.transfers = nil }.disabled(flow.sending)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(flow.sending)
        .toolbarBackground(.hidden,for:.navigationBar)
        #else
        .navigationBarBackButtonHidden()
        #endif
    }

    private var header:some View {
        HStack(spacing:10) {
            #if os(macOS)
            if !flow.path.isEmpty {
                Button { back() } label: {
                    Image(systemName:"chevron.left").frame(width:26,height:28)
                }.buttonStyle(.plain).accessibilityLabel("Back").keyboardShortcut("[",modifiers:.command)
            }
            #endif
            Text(title).font(.marquee(31)).accessibilityAddTraits(.isHeader)
            Spacer(minLength:5)
            Button(flow.path.isEmpty ? "Done" : "Close") {
                room.transfers = nil
            }
            .buttonStyle(.plain).foregroundStyle(Light.blue).frame(minHeight:44)
            .keyboardShortcut(.cancelAction)
        }
        .disabled(flow.sending)
        .padding(.horizontal,21).padding(.top,13).padding(.bottom,5)
    }
}

private struct ServerQueue:View {
    let room:ScreeningRoom
    @Bindable var flow:HouseholdFlow
    @State private var queue:House.Queue?
    @State private var files:House.Storage?
    @State private var problem:String?
    @State private var loading = false

    var body:some View {
        ServerPage(flow.storage ? "Storage" : "Downloads") {
            VStack(alignment:.leading,spacing:13) {
                if queue?.can_manage_storage == true {
                    Picker("Server space",selection:$flow.storage) {
                        Text("Downloads").tag(false)
                        Text("Storage").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                HStack {
                    Button { flow.push(.catalog("")) } label:{
                        Label("Search FileList",systemImage:"magnifyingglass")
                    }.buttonStyle(CinemaButton(primary:true))
                    Spacer()
                    Button { flow.refresh += 1 } label: {
                        Image(systemName:"arrow.clockwise").frame(width:44,height:44)
                    }.buttonStyle(.plain).accessibilityLabel("Refresh").disabled(loading)
                }
                if let receipt = flow.receipt {
                    Label(receipt,systemImage:"checkmark.circle.fill").foregroundStyle(Light.blue)
                }
                if let problem {
                    Text(problem).foregroundStyle(Light.paper)
                }
                if loading { ProgressView().frame(maxWidth:.infinity) }
            }
            .padding(.horizontal,21)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:14) {
                    if flow.storage, let files {
                        Text(files.capacity).foregroundStyle(Light.quieter)
                        ProgressView(value:min(1,max(0,files.used_bytes/max(files.total_bytes,1))))
                        if files.items.isEmpty { Text("No files to manage.") }
                        ForEach(files.items) { file in
                            VStack(alignment:.leading,spacing:7) {
                                Text(file.title).font(.headline)
                                Text(House.line(file.scope,file.status)).foregroundStyle(Light.quieter)
                                if let problem = file.problem { Text(problem) }
                                if file.removable {
                                    Button("Review removal") { flow.push(.removal(file)) }
                                        .buttonStyle(CinemaButton())
                                }
                            }.panelRow()
                        }
                    } else if !flow.storage, let queue {
                        Text(queue.capacity).foregroundStyle(Light.quieter)
                        if queue.jobs.isEmpty {
                            ContentUnavailableView("Nothing downloading",systemImage:"arrow.down.circle",
                                description:Text("Find a film or show in FileList to add it to this server."))
                        }
                        ForEach(queue.jobs) { job in
                            VStack(alignment:.leading,spacing:10) {
                                Text(job.name).font(.headline)
                                ProgressView(value:job.progress,total:100)
                                Text(job.detail).foregroundStyle(Light.quieter)
                                if let id = job.available?.id, id.isServiceID {
                                    LibraryShortcut(room:room,id:id)
                                } else if !job.changing && job.progress < 100 && queue.can_cancel_downloads {
                                    Button("Review cancellation") { flow.push(.cancellation(job)) }
                                        .buttonStyle(CinemaButton())
                                }
                            }.panelRow()
                        }
                    }
                }.padding(21)
            }
            .refreshable { flow.refresh += 1 }
        }
        .task(id:Snapshot(storage:flow.storage,change:flow.refresh)) {
            while !Task.isCancelled {
                let storage = flow.storage
                loading = true
                do {
                    if storage {
                        let space = try await flow.service.storage()
                        try Task.checkCancellation()
                        files = space
                    } else {
                        let snapshot = try await flow.service.jobs()
                        try Task.checkCancellation()
                        queue = snapshot
                    }
                    problem = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    problem = HouseIssue.message(error)
                    if storage { files = nil } else { queue = nil }
                }
                loading = false
                guard !storage, problem == nil, queue?.jobs.contains(where:{$0.available == nil}) == true else { break }
                try? await Task.sleep(for:.seconds(12))
            }
        }
        .onChange(of:flow.storage) { old,new in
            if !new { files = nil }
        }
    }

    private struct Snapshot:Hashable { let storage:Bool; let change:Int }
}

private struct LibraryShortcut:View {
    let room:ScreeningRoom
    let id:String
    @State private var opening = false
    @State private var errorText:String?
    var body:some View {
        Button("Open in library") { opening = true }
            .buttonStyle(CinemaButton(primary:true))
            .disabled(opening)
            .task(id:opening) {
                guard opening else { return }
                do {
                    let item = try await room.library.title(id)
                    guard !Task.isCancelled else { return }
                    room.transfers = nil
                    room.present(item)
                } catch {
                    if !Task.isCancelled { errorText = HouseIssue.message(error) }
                }
                opening = false
            }
        if let errorText { Text(errorText) }
    }
}

private extension View {
    func panelRow() -> some View {
        padding(15).frame(maxWidth:.infinity,alignment:.leading)
            .background(.white.opacity(0.081),in:.rect(cornerRadius:15))
    }
}

private struct FileDirectory:View {
    let room:ScreeningRoom
    let flow:HouseholdFlow
    @State var query:String
    @State private var page = 0
    @State private var completed:Int?
    @State private var submitted:String?
    @State private var next:String?
    @State private var entries:[House.Film] = []
    @State private var problem:String?
    @State private var loading = false
    @FocusState private var focused:Bool

    var body:some View {
        ServerPage("FileList") {
            HStack(spacing:12) {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(Light.quieter)
                    TextField("Film, show or IMDb ID",text:$query)
                        .accessibilityLabel("FileList title").focused($focused)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled().onSubmit { search() }
                        #if os(iOS)
                        .textInputAutocapitalization(.never).submitLabel(.search)
                        #endif
                    if !query.isEmpty {
                        Button { query = ""; focused = true } label: {
                            Image(systemName:"xmark.circle.fill").frame(width:26,height:40)
                        }.buttonStyle(.plain).accessibilityLabel("Clear FileList search")
                    }
                }
                .padding(.horizontal,11).frame(minHeight:46)
                .background(.white.opacity(0.10),in:.rect(cornerRadius:12))
                Button("Search") { search() }.buttonStyle(CinemaButton(primary:true))
            }.padding(.horizontal,20).padding(.top,10)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:9) {
                    if let submitted {
                        Text(submitted.isEmpty ? "Recently added" : "Results for “\(submitted)”")
                            .font(.headline).padding(.bottom,5)
                    }
                    ForEach(entries) { film in
                        Button { flow.push(.film(film.id)) } label: {
                            HStack(alignment:.center,spacing:13) {
                                VStack(alignment:.leading,spacing:6) {
                                    Text(film.title).font(.headline)
                                    Text(film.subtitle).foregroundStyle(Light.blue)
                                    if let text = film.overview, !text.isEmpty {
                                        Text(text).font(.callout).lineLimit(3).foregroundStyle(Light.quieter)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                                Image(systemName:"chevron.right").foregroundStyle(Light.quieter)
                            }
                            .panelRow().contentShape(.rect).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).accessibilityLabel(film.title).accessibilityValue(film.subtitle)
                    }
                    if loading {
                        ProgressView().frame(maxWidth:.infinity)
                    } else if let problem {
                        RetryView(text:problem) { page += 1 }
                    } else if entries.isEmpty {
                        Text("No matches. Try a shorter title or an IMDb ID.")
                    } else if next != nil {
                        Button("Show more titles") { page += 1 }.buttonStyle(CinemaButton())
                    }
                }.padding(20)
            }
            .id(submitted)
            .scrollDismissesKeyboard(.interactively)
        }
        .task(id:page) {
            // Navigation can restart a view task. Only a new search or an
            // explicit request for more titles should advance the cursor.
            let request = page
            guard completed != request else { return }
            if submitted == nil { submitted = query.trimmingCharacters(in:.whitespacesAndNewlines) }
            let cursor = next
            loading = true
            problem = nil
            do {
                let batch = try await flow.service.catalog(submitted ?? "",cursor:cursor)
                try Task.checkCancellation()
                var seen = Set(entries.map(\.id))
                let results = batch.movies.filter { seen.insert($0.id).inserted }
                entries += results
                next = cursor == batch.next_cursor || results.isEmpty ? nil : batch.next_cursor
            } catch {
                guard !Task.isCancelled else { return }
                problem = HouseIssue.message(error)
            }
            completed = request
            loading = false
        }
    }

    private func search() {
        focused = false
        submitted = query.trimmingCharacters(in:.whitespacesAndNewlines)
        entries = []
        next = nil
        page += 1
    }
}

private struct RequestedTitle:View {
    let room:ScreeningRoom
    let flow:HouseholdFlow
    let id:String
    @State private var film:House.Film?
    @State private var artwork:CGImage?
    @State private var season:String?
    @State private var problem:String?
    @State private var retry = 0

    var body:some View {
        ServerPage("FileList") {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if let film {
                        HStack(alignment:.top,spacing:16) {
                            if let artwork {
                                Image(decorative:artwork,scale:1).resizable().scaledToFit()
                                    .frame(width:99).clipShape(.rect(cornerRadius:9))
                            }
                            VStack(alignment:.leading,spacing:6) {
                                Text(film.title).font(.marquee(30)).accessibilityAddTraits(.isHeader)
                                Text(film.facts).foregroundStyle(Light.quieter)
                                if !film.scores.isEmpty { Text(film.scores).foregroundStyle(Light.blue) }
                            }
                        }
                        if let text = film.overview { Text(text).fixedSize(horizontal:false,vertical:true) }
                        if let id = film.available?.id, id.isServiceID { LibraryShortcut(room:room,id:id) }
                        if film.seasons.count > 1 {
                            Picker("Season",selection:$season) {
                                ForEach(film.seasons,id:\.self) { key in
                                    Text(House.season(key)).tag(Optional(key))
                                }
                            }.pickerStyle(.menu).labelsHidden().accessibilityIdentifier("Season")
                        }
                        let versions = film.copies(season:season)
                        if !versions.isEmpty {
                            Text("Versions").font(.headline)
                            ForEach(versions) { item in
                                Button { flow.push(.order(film,item)) } label: {
                                    VStack(alignment:.leading,spacing:6) {
                                        Text(House.line(item.part,item.format)).font(.headline)
                                        Text(House.line(item.size,item.availability)).foregroundStyle(Light.blue)
                                        if item.format != item.release {
                                            Text(item.release).font(.caption).foregroundStyle(Light.quieter)
                                        }
                                    }.panelRow().contentShape(.rect).multilineTextAlignment(.leading)
                                }
                                .buttonStyle(.plain).disabled(!item.ready).opacity(item.ready ? 1 : 0.62)
                            }
                        } else if film.available == nil {
                            Text("No versions available. Try another title.")
                        }
                        if let names = film.directors { Text("Directed by " + names).foregroundStyle(Light.quieter) }
                        if let names = film.cast { Text(names).foregroundStyle(Light.quieter) }
                    } else if let problem {
                        RetryView(text:problem) { retry += 1 }
                    } else { ProgressView("Opening title…") }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(20)
            }
        }
        .task(id:retry) {
            guard film == nil else { return }
            problem = nil
            do {
                let title = try await flow.service.details(id)
                try Task.checkCancellation()
                season = title.seasons.first
                film = title
            } catch { if !Task.isCancelled { problem = HouseIssue.message(error) } }
        }
        .task(id:film?.poster) {
            if let path = film?.poster, let image = await room.gallery.poster(path), !Task.isCancelled {
                artwork = image
            }
        }
    }
}

private struct OrderReview:View {
    let flow:HouseholdFlow
    let film:House.Film
    let copy:House.Copy
    @State private var choice:House.Selection?
    @State private var contents:House.Contents?
    @State private var problem:String?

    var body:some View {
        ServerPage("Download to server") {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text(film.title).font(.marquee(31)).accessibilityAddTraits(.isHeader)
                    Text(House.line(copy.part,copy.format,copy.size)).font(.headline)
                    Text(copy.release).foregroundStyle(Light.quieter)
                    Text(House.line(copy.availability,contents?.summary))
                    Divider()
                    if let problem {
                        Text(problem)
                    } else if let choice {
                        Text(choice.queue.capacity).foregroundStyle(Light.blue)
                        if choice.fits {
                            Button("Download to server") { submit(choice) }
                                .buttonStyle(CinemaButton(primary:true)).disabled(flow.sending)
                            if flow.sending { ProgressView("Adding to Downloads…") }
                        } else { Text(HouseIssue.noSpace.localizedDescription) }
                    } else { ProgressView("Checking available space…") }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(21)
            }
        }
        .task {
            do {
                let fresh = try await flow.service.review(film,copy)
                if !Task.isCancelled { choice = fresh }
            } catch { if !Task.isCancelled { problem = HouseIssue.message(error) } }
        }
        .task {
            contents = try? await flow.service.contents(film,copy)
        }
    }

    private func submit(_ selection:House.Selection) {
        guard !flow.sending, problem == nil else { return }
        flow.sending = true
        Task {
            defer { flow.sending = false }
            do {
                let result = try await flow.service.add(selection)
                flow.finish(result)
            } catch {
                problem = HouseIssue.message(error)
                flow.refresh += 1
            }
        }
    }
}

private struct RemovalReview:View {
    @Environment(\.dismiss) private var back
    let flow:HouseholdFlow
    let preview:() async throws -> House.Removal
    @State private var removal:House.Removal?
    @State private var problem:String?

    var body:some View {
        ServerPage("Review") {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let problem {
                        Text(problem)
                        Button("Back to list") { back() }.buttonStyle(CinemaButton(primary:true))
                    } else if let removal {
                        Text(removal.preview.title).font(.marquee(31)).accessibilityAddTraits(.isHeader)
                        Text(removal.detail).foregroundStyle(Light.blue)
                        Text(removal.cancel ? "Cancelling removes the unfinished download." :
                            "This removes files from the server for everyone. You can’t undo it.")
                        ForEach(Array(removal.preview.notes.enumerated()),id:\.offset) { _,note in
                            Text(note).foregroundStyle(Light.quieter)
                        }
                        Divider()
                        if flow.sending {
                            ProgressView("Waiting for the server…")
                        } else {
                            Button(removal.keep) { back() }.buttonStyle(CinemaButton(primary:true))
                            Button(removal.action,role:.destructive) { confirm(removal) }
                                .buttonStyle(.bordered).tint(.red).controlSize(.large)
                        }
                    } else { ProgressView("Checking the files…") }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(21)
            }
        }
        .task {
            do {
                let fresh = try await preview()
                if !Task.isCancelled { removal = fresh }
            } catch { if !Task.isCancelled { problem = HouseIssue.message(error) } }
        }
    }

    private func confirm(_ value:House.Removal) {
        guard !flow.sending, problem == nil else { return }
        flow.sending = true
        Task {
            defer { flow.sending = false }
            do {
                let result = try await flow.service.confirm(value)
                flow.finish(result,storage:!value.cancel)
            } catch {
                problem = HouseIssue.message(error)
                flow.refresh += 1
            }
        }
    }
}
#endif
