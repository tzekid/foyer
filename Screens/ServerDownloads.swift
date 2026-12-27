#if FOYER_HOUSEHOLD
import SwiftUI

/// Keep changes and receipts with the viewer if they close the sheet.
/// Nothing in this workflow is written to the viewer's library search history.
@MainActor @Observable
final class HouseholdFlow: Identifiable {
    enum Area:String, CaseIterable { case queue = "On server", archive = "Archive" }
    enum Item { case stored(House.Storage.Group), library(String) }
    enum Page {
        case catalog(String), film(House.Film), order(House.Film,House.Copy)
        case manage(Item), review(House.Review)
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
    var area = Area.queue {
        didSet {
            // Moving between lists dismisses the previous list’s status.
            // A successful submission can also move us to its destination.
            if area != oldValue && !sending { failed = nil; receipt = nil }
        }
    }

    var failed:String?
    var onReply: ((String,String?,Bool) -> Void)?

    init(_ service:House.Service) { self.service = service }

    func open(_ search:String?) {
        if !sending { failed = nil; receipt = nil }
        area = .queue
        path.removeAll()
        if let search { push(.catalog(search)) }
    }

    func push(_ page:Page) {
        if !sending { receipt = nil; failed = nil }
        path.append(Stop(page:page))
    }

    // A confirmed request outlives the sheet. Returning to Downloads must
    // show its progress, and a late reply must not pop a newer selection.
    func send(to destination:Area, action:@escaping @MainActor () async throws -> String,
              onFailure:@escaping @MainActor (String) -> Void) {
        guard !sending, let origin = path.last else { return }
        failed = nil
        receipt = nil
        sending = true
        // Capture the exact initiating route before the sheet can be dismissed.
        let source = path.compactMap { step -> String? in
            if case .manage(.library(let id)) = step.page { return id }
            return nil
        }.last
        let removed:String?
        let review:House.Review?
        if case .review(let order) = origin.page { review = order } else { review = nil }
        if case .remove(let file) = review, file.wholeTitle { removed = source }
        else { removed = nil }
        let inventoryChanged:Bool
        switch review {
        case .remove, .archive, .restore: inventoryChanged = true
        default: inventoryChanged = false
        }
        Task {
            defer { sending = false; refresh += 1 }
            do {
                let text = House.line(review?.subject,try await action())
                receipt = text
                onReply?(text,removed,inventoryChanged)
                if path.last == origin {
                    if review != nil, let order = path.lastIndex(where:{ step in
                        if case .order = step.page { return true }
                        return false
                    }) {
                        // Return to the exact version. Check capacity again on
                        // arrival, leaving the download for a separate decision.
                        path.removeSubrange((order+1)...)
                    } else {
                        area = destination
                        path.removeAll()
                    }
                }
            } catch {
                let text = House.line(review?.subject,HouseIssue.message(error))
                failed = text
                onReply?(text,nil,inventoryChanged)
                if path.last == origin { onFailure(text) }
            }
        }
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
                    case .film(let preview): RequestedTitle(room:room,flow:flow,preview:preview)
                    case .order(let film,let copy): OrderReview(flow:flow,film:film,copy:copy)
                    case .manage(let item): ServerItem(flow:flow,item:item)
                    case .review(let action): ServerConfirmation(flow:flow,review:action)
                    }
                }
        }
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
                Button("Close") { room.transfers = nil }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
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
        .padding(.horizontal,21).padding(.top,13).padding(.bottom,5)
    }
}

private struct ServerQueue:View {
    let room:ScreeningRoom
    @Bindable var flow:HouseholdFlow
    @State private var list:House.Downloads?
    @State private var problem:String?
    @State private var loading = false

    var body:some View {
        ServerPage("Downloads") {
            VStack(alignment:.leading,spacing:10) {
                if list?.queue.can_manage_storage == true || flow.area == .archive {
                    Picker("Server files",selection:$flow.area) {
                        ForEach(HouseholdFlow.Area.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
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
                if let storage = list?.storage {
                    VStack(alignment:.leading,spacing:3) {
                        Text(list?.queue.capacity ?? "").font(.subheadline.weight(.semibold))
                        Text(House.bytes(storage.free_bytes) + " free of " + House.bytes(storage.total_bytes) + " including server reserves")
                            .font(.caption).foregroundStyle(Light.quieter)
                    }
                    ProgressView(value:min(1,max(0,storage.used_bytes/max(storage.total_bytes,1))))
                        .accessibilityLabel("Storage used")
                } else if let list, flow.area != .archive {
                    Text(list.queue.capacity).foregroundStyle(Light.quieter)
                }
                if flow.sending {
                    ProgressView("Waiting for the server…")
                } else if let failure = flow.failed {
                    Text(failure).foregroundStyle(Light.paper)
                } else if let receipt = flow.receipt {
                    Label(receipt,systemImage:"checkmark.circle.fill").foregroundStyle(Light.blue)
                }
                if let problem = problem ?? list?.warning { Text(problem) }
                if loading && list == nil { ProgressView().frame(maxWidth:.infinity) }
            }
            .padding(.horizontal,21)
            ScrollView {
                if let list {
                    LazyVStack(alignment:.leading,spacing:12) {
                        if list.sections.isEmpty {
                            if flow.area == .archive { Text("No archived titles or active transfers.") }
                            else {
                                ContentUnavailableView("No downloads",systemImage:"arrow.down.circle",
                                    description:Text("Find a film or show in FileList to add it to this server."))
                            }
                        }
                        ForEach(list.sections) { section in
                            Text(section.name).font(.headline).accessibilityAddTraits(.isHeader)
                            ForEach(section.rows) { row in
                                entry(row,in:list)
                                    .disabled(problem != nil)
                            }
                        }
                    }.padding(21)
                }
            }
            .refreshable { flow.refresh += 1 }
        }
        .task(id:Snapshot(area:flow.area,change:flow.refresh)) {
            let area = flow.area
            var previous:House.Downloads?
            while !Task.isCancelled {
                loading = true
                do {
                    let result = try await flow.service.downloads(archive:area == .archive,previous:previous)
                    try Task.checkCancellation()
                    problem = nil
                    list = result
                    if !result.queue.can_manage_storage && area == .archive { flow.area = .queue }
                    previous = result
                } catch {
                    guard !Task.isCancelled else { return }
                    if case HouseIssue.unavailable = error, list != nil {
                        problem = "Showing the last update. Retrying…"
                    } else {
                        list = nil
                        previous = nil
                        if area == .archive { flow.area = .queue }
                        if error as? Failure == .expired { room.report(error) }
                        problem = HouseIssue.message(error)
                    }
                }
                loading = false
                guard let list, list.updating || problem != nil || list.warning != nil else { return }
                try? await Task.sleep(for:.seconds(5))
            }
        }
        .onChange(of:flow.area) { _,_ in list = nil }
    }

    @ViewBuilder private func entry(_ row:House.Downloads.Row,in list:House.Downloads) -> some View {
        if case .archived(let transfer) = row, let archive = list.archive {
            Button { flow.push(.review(.restore(transfer,archive.providers))) } label:{
                storageRow(transfer.name,House.line(transfer.destination, transfer.subtitle))
            }.buttonStyle(.plain)
        } else if let id = row.libraryID {
            HStack(spacing:10) {
                LibraryShortcut(room:room,id:id) {
                    HStack(spacing:12) {
                        Image(systemName:row.group?.item.kind == "series" ? "tv" : "film")
                            .font(.title2).foregroundStyle(Light.blue)
                            .accessibilityHidden(true)
                        VStack(alignment:.leading,spacing:6) {
                            Text(row.name).font(.headline)
                            Text(House.line(row.group?.detail,row.status))
                                .font(.subheadline).foregroundStyle(Light.quieter)
                        }
                        Spacer(minLength:0)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(minHeight:48).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open in library")
                .help("Open in library")
                if list.queue.can_manage_storage {
                    Button { flow.push(.manage(.library(id))) } label:{
                        #if os(macOS)
                        Label("Manage on server",systemImage:"internaldrive")
                        #else
                        Image(systemName:"ellipsis.circle")
                            .font(.title2).frame(width:44,height:44).contentShape(.rect)
                        #endif
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Manage on server")
                    .accessibilityValue(row.name)
                }
            }.panelRow()
        } else if let group = row.group {
            Button { flow.push(.manage(.stored(group))) } label: {
                storageRow(group.item.name,House.line(group.detail,row.status))
            }.buttonStyle(.plain)
        } else if let job = row.job {
            VStack(alignment:.leading,spacing:10) {
                Text(job.name).font(.headline)
                if !job.changing { ProgressView(value:job.progress,total:100) }
                Text(job.detail).foregroundStyle(Light.quieter)
                if !job.changing && job.progress < 100 && list.queue.can_cancel_downloads {
                    Button("Review cancellation") { flow.push(.review(.cancel(job))) }
                        .buttonStyle(CinemaButton())
                }
            }.panelRow()
        }
    }

    private func storageRow(_ title:String,_ detail:String) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:7) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(Light.quieter)
            }
            Spacer(minLength:7)
            Image(systemName:"chevron.right")
        }.panelRow().contentShape(.rect).multilineTextAlignment(.leading)
    }

    private struct Snapshot:Hashable { let area:HouseholdFlow.Area; let change:Int }
}

private struct LibraryShortcut<Label:View>:View {
    let room:ScreeningRoom
    let id:String
    @ViewBuilder let label:() -> Label
    @State private var opening = false
    @State private var errorText:String?
    var body:some View {
        Button { errorText = nil; opening = true } label:{
            HStack { label(); if opening { WaitIndicator(label:"Loading title") } }
        }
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
    @State private var results = CatalogState()
    @State private var filter = House.CatalogFilter.all
    @FocusState private var focused:Bool

    var body:some View {
        ServerPage("FileList") {
            HStack(spacing:12) {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(Light.quieter)
                    TextField("Film, show or IMDb ID",text:$query)
                        .accessibilityLabel("FileList title").focused($focused)
                        #if os(macOS)
                        .onChange(of:room.editSearch) { _,_ in focused = true }
                        .onKeyPress(.downArrow) {
                            focused = false
                            room.chooseResult += 1
                            return .handled
                        }
                        #endif
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled().onSubmit { focused = false }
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
            }.padding(.horizontal,20).padding(.top,10)
            Picker("Filter",selection:$filter) {
                ForEach(House.CatalogFilter.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
            }.pickerStyle(.menu).padding(.horizontal,15)
            CatalogSearch(room:room,phrase:query.trimmingCharacters(in:.whitespacesAndNewlines),previewWidth:350,
                          filter:filter,results:results,endEditing:{ focused = false }) { film in
                focused = false
                flow.push(.film(film))
            }
        }
    }
}

private struct RequestedTitle:View {
    let room:ScreeningRoom
    let flow:HouseholdFlow
    let preview:House.Film
    @State private var film:House.Film?
    @State private var capacity:House.Queue?
    @State private var season:String?
    @State private var problem:String?
    @State private var retry = 0

    var body:some View {
        ServerPage("FileList") {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    CatalogHeader(gallery:room.gallery,film:film ?? preview)
                    if let film {
                        if let id = film.available?.id, id.isServiceID {
                            LibraryShortcut(room:room,id:id) { Text("Open in library") }
                                .buttonStyle(CinemaButton(primary:true))
                        }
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
                                        Text(House.line(item.size,item.availability,item.spaceNeeded(capacity))).foregroundStyle(Light.blue)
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
                    } else if let problem {
                        RetryView(text:problem) { retry += 1 }
                    } else { WaitIndicator(label:"Checking versions") }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(20)
            }
        }
        .task(id:retry) {
            capacity = nil
            let latest = try? await flow.service.jobs()
            if !Task.isCancelled { capacity = latest }
        }
        .task(id:retry) {
            guard film == nil else { return }
            problem = nil
            do {
                let title = try await flow.service.details(preview.id)
                try Task.checkCancellation()
                season = title.seasons.first
                film = title
            } catch { if !Task.isCancelled { problem = HouseIssue.message(error) } }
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

    @State private var checking = 0
    @State private var requestFiles = false
    @State private var files:[House.Storage.Group]?
    @State private var submitted = false

    @ViewBuilder private func options(_ selection:House.Selection) -> some View {
        Text(selection.queue.capacity).foregroundStyle(Light.blue)
        if selection.fits {
            Button("Download to server") { submit(selection) }
                .buttonStyle(CinemaButton(primary:true)).disabled(flow.sending || submitted)
            if flow.sending { ProgressView("Adding to Downloads…") }
        } else {
            Text(selection.spaceNeeded ?? HouseIssue.noSpace.localizedDescription)
                .font(.headline)
            if selection.queue.can_manage_storage {
                if let files {
                    SpaceChoices(flow:flow,groups:files)
                } else {
                    Button("Make space…") { requestFiles = true; check() }
                        .buttonStyle(CinemaButton())
                }
            } else {
                Text("Choose a smaller version.").foregroundStyle(Light.quieter)
            }
        }
    }

    private func check() {
        choice = nil
        problem = nil
        files = nil
        checking += 1
    }

    var body:some View {
        ServerPage("Download to server") {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text(film.title).font(.marquee(31)).accessibilityAddTraits(.isHeader)
                    Text(House.line(copy.part,copy.format,copy.size)).font(.headline)
                    Text(copy.release).foregroundStyle(Light.quieter)
                    Text(House.line(copy.availability,contents?.summary))
                    Divider()
                    if let text = flow.receipt {
                        Label(text,systemImage:"checkmark.circle.fill").foregroundStyle(Light.blue)
                    }
                    if let problem { Text(problem) }
                    else if let choice { options(choice) }
                    else { ProgressView("Checking available space…") }
                    if !submitted && (choice?.fits == false || problem != nil) {
                        Button("Check space again",action:check).buttonStyle(CinemaButton(compact:true))
                    }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(21)
            }
        }
        .task(id:checking) {
            guard !submitted else { return }
            choice = nil
            problem = nil
            files = nil
            do {
                if requestFiles {
                    requestFiles = false
                    let latest = try await flow.service.spaceOptions(for:film,copy:copy)
                    guard !Task.isCancelled else { return }
                    files = latest.groups
                    choice = latest.choice
                } else {
                    let fresh = try await flow.service.review(film,copy)
                    if !Task.isCancelled { choice = fresh }
                }
            } catch { if !Task.isCancelled { problem = HouseIssue.message(error) } }
        }
        .task {
            contents = try? await flow.service.contents(film,copy)
        }
    }

    private func submit(_ selection:House.Selection) {
        guard !flow.sending, !submitted, problem == nil else { return }
        submitted = true
        flow.receipt = nil
        flow.send(to:.queue) {
            do { return try await flow.service.add(selection) }
            catch HouseIssue.noSpace {
                submitted = false
                throw HouseIssue.noSpace
            }
        } onFailure: { message in
            if !submitted { flow.failed = nil; check() }
            else { problem = message }
        }
    }
}

private struct SpaceChoices:View {
    let flow:HouseholdFlow
    let groups:[House.Storage.Group]

    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            if groups.isEmpty {
                Text("Choose a smaller version or check Downloads.")
            } else {
                Text("Select a title to review its files.").foregroundStyle(Light.quieter)
                ForEach(groups) { group in
                    Button {
                        flow.push(.manage(.stored(group)))
                    } label:{
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text(group.item.name).font(.headline)
                                Text(group.detail).font(.subheadline).foregroundStyle(Light.quieter)
                            }
                            Spacer()
                            Text(group.item.size).foregroundStyle(Light.blue)
                            Image(systemName:"chevron.right")
                        }.panelRow().contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ServerItem:View {
    let flow:HouseholdFlow
    let item:HouseholdFlow.Item
    @State private var found:House.Storage.Group?
    @State private var issue:String?
    @State private var retry = 0

    var body:some View {
        ServerPage("Manage on server") {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    if let found {
                        let file = found.item
                        Text(file.name).font(.marquee(31)).accessibilityAddTraits(.isHeader)
                        Text(House.line(found.detail,file.status)).foregroundStyle(Light.blue)
                        Text(file.availability)
                        if file.wholeTitle, let pinned = file.pinned {
                            Button(pinned ? "Unpin" : "Pin on server") { flow.push(.review(.pin(file,!pinned))) }
                                .buttonStyle(CinemaButton())
                        }
                        if !found.seasons.isEmpty {
                            ForEach(found.seasons) { season in
                                Button {
                                    flow.push(.manage(.stored(.init(item:season,seasons:[]))))
                                } label: {
                                    HStack {
                                        Text(House.line(season.scope,season.retry == true ? "Review removal" : nil))
                                        Spacer()
                                        Text(season.size)
                                        Image(systemName:"chevron.right")
                                    }.panelRow().contentShape(.rect)
                                }.buttonStyle(.plain)
                            }
                        }
                        if file.removable {
                            Divider()
                            if file.archiveEligible {
                                Button(file.kind == "series" ? "Archive whole series…" : "Archive…") {
                                    flow.push(.review(.archive(file)))
                                }.buttonStyle(CinemaButton())
                            }
                            Button(file.kind == "series" ? "Remove whole series…" : "Remove from server…",role:.destructive) {
                                flow.push(.review(.remove(file)))
                            }.buttonStyle(.bordered).tint(.red).controlSize(.large)
                        }
                    } else if let issue {
                        RetryView(text:issue) { retry += 1 }
                    } else { ProgressView("Checking the server…") }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(21)
            }
        }
        .task(id:retry) {
            do {
                issue = nil
                switch item {
                case .stored(let group): found = group
                case .library(let id):
                    let fresh = try await flow.service.group(for:id)
                    if !Task.isCancelled { found = fresh }
                }
            } catch { if !Task.isCancelled { issue = HouseIssue.message(error) } }
        }
    }
}

private struct ServerConfirmation:View {
    @Environment(\.dismiss) private var back
    let flow:HouseholdFlow
    let review:House.Review
    @State private var details:House.Confirmation?
    @State private var problem:String?
    @State private var submitted = false

    var body:some View {
        ServerPage("Review") {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let problem {
                        Text(problem)
                        Button("Back") { back() }.buttonStyle(CinemaButton(primary:true))
                    } else if let details {
                        Text(details.title).font(.marquee(31)).accessibilityAddTraits(.isHeader)
                        Text(details.detail).foregroundStyle(Light.blue)
                        ForEach(Array(details.notes.enumerated()),id:\.offset) { _,note in
                            Text(note).foregroundStyle(Light.quieter)
                        }
                        Divider()
                        if flow.sending {
                            ProgressView("Waiting for the server…")
                        } else {
                            Button(details.keep) { back() }.buttonStyle(CinemaButton(primary:true))
                            ForEach(Array(details.options.enumerated()),id:\.offset) { _,option in
                                if option.irreversible {
                                    Button(option.label,role:.destructive) { confirm(option) }
                                        .buttonStyle(.bordered).tint(.red).controlSize(.large)
                                } else {
                                    Button(option.label) { confirm(option) }.buttonStyle(CinemaButton())
                                }
                            }
                        }
                    } else { ProgressView("Checking the files…") }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(21)
            }
        }
        .task {
            guard !submitted else { return }
            do {
                let fresh = try await flow.service.prepare(review)
                if !Task.isCancelled { details = fresh }
            } catch { if !Task.isCancelled { problem = HouseIssue.message(error) } }
        }
    }

    private func confirm(_ value:House.Action) {
        guard !flow.sending, !submitted, problem == nil else { return }
        submitted = true
        flow.send(to:flow.area) {
            try await flow.service.perform(value)
        } onFailure: { problem = $0 }
    }
}
#endif
