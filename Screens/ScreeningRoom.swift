import Foundation
import Observation

enum RoomSection: String, Hashable, CaseIterable {
    case watch = "Watch"
    case films = "Films"
    case shows = "Shows"
    case search = "Search"

    var icon: String {
        switch self {
        case .watch: "play.rectangle"
        case .films: "film"
        case .shows: "tv"
        case .search: "magnifyingglass"
        }
    }
}

/// A pushed episode detail replaces the series page in a Mac window.
@Observable final class EpisodeChoice {
    var id:String?
    // Keep the list interactive on Back while this route refreshes. These
    // values leave with the route and never cross a viewer boundary.
    var guide:EpisodeGuide?
    var series:Title?
}

struct Route: Hashable {
    let episodes:EpisodeChoice?
    let code: String
    let preview: Title?
    let person: Credit?
    init(_ title: Title) {
        code = title.id
        preview = title
        person = nil
        episodes = title.series ? EpisodeChoice() : nil
    }
    init(_ member: Credit) { code = member.Id ?? ""; person = member; preview = nil; episodes = nil }
    static func ==(a:Self,b:Self) -> Bool { a.code == b.code }
    func hash(into hasher:inout Hasher) { hasher.combine(code) }
}

struct Showing: Identifiable {
    let id = UUID()
    let item: Title
    let from: Int64?
    let order: EpisodeOrder?
    var copy: DeviceCopy?
}

@MainActor @Observable
final class ScreeningRoom {
    let library: Library
    let gallery: Gallery
    let copies: DeviceShelf
    var offlineOnly = false
    var showCopies = false
    var permitted = false

    func playCopy(_ copy: DeviceCopy, from: Int64? = nil) {
        guard now == nil else { return }
        now = Showing(item:copy.title,from:from,order:nil,copy:copy)
    }
    var id: String { library.account.id }
    var preferences: Preferences {
        didSet { preferences.save(for:library.account) }
    }
    var beforeSearch: RoomSection = .watch
    let shows = Shelves()
    let films = Shelves()
    var shuffleID: String?
    var section: RoomSection = .watch
    var path: [RoomSection:[Route]] = [:]
    var search = ""
    let lookup = LookupState()
    #if os(macOS)
    // Sound belongs to this viewer's window, including the next episode.
    var level:Double = 1
    var muted = false
    var chooseResult = 0
    var editSearch = 0
    #endif
    #if FOYER_HOUSEHOLD
    private let downloadsFlow: HouseholdFlow
    var transfers: HouseholdFlow?
    struct Message: Identifiable {
        let id = UUID()
        let text: String
    }
    var serverMessage: Message?

    func manage(_ item:Title) {
        guard item.series || item.Type == "Movie", transfers == nil else { return }
        downloads()
        // While a confirmed operation is in flight, show its progress.
        if !downloadsFlow.sending { transfers?.push(.manage(.library(item.id))) }
    }

    private func received(_ result:String,removed:String?, inventoryChanged:Bool) {
        if transfers == nil { serverMessage = Message(text:result) }
        if let removed {
            for tab in Array(path.keys) {
                path[tab]?.removeAll { $0.code == removed || $0.preview?.showID == removed }
            }
            films.remove(removed)
            shows.remove(removed)
            for note in LocalPlace.latest(library.account) where note.edition.item == removed {
                note.clear(for:library.account)
            }
        }
        if inventoryChanged {
            // Some managed folders have no corresponding Jellyfin ID.
            // Refresh their membership from the library, never by title.
            films.invalidate()
            shows.invalidate()
        }
        changes += 1
        refresh += 1
    }
    func downloads(search: String? = nil) {
        guard library.account.server.hasHousehold, transfers == nil, now == nil else { return }
        downloadsFlow.open(search)
        transfers = downloadsFlow
    }
    #endif
    var settings = false
    var now: Showing?
    var issue: String?
    var expire: (() -> Void)?
    var verify: (() -> Void)?

    func present(_ item: Title) {
        open(Route(item))
    }

    func open(_ route: Route) {
        guard route.code.isServiceID, path[section]?.last != route else { return }
        path[section,default:[]].append(route)
    }

    func start(_ item: Title, from: Int64? = nil, order: EpisodeOrder? = nil) {
        if item.play { now = Showing(item:item,from:from,order:order) }
        else { present(item) }
    }

    func report(_ error: Error) {
        if error as? Failure == .expired { expire?() }
        else if !Task.isCancelled { issue = Failure.message(error) }
    }

    private(set) var changes = 0
    var refresh = 0
    var watchVisit = 0
    var watchStale = false
    var watchChoice:String?
    #if os(macOS)
    var watchRow = ""
    var watchPoster:String?
    #endif

    func changed(_ item:Title, updated:Title? = nil) {
        let collection = item.series || item.episode ? shows : films
        collection.changed(item.showID,replacement:updated)
        changes += 1
        refresh += 1
    }

    init(_ library: Library) {
        self.library = library
        self.copies = DeviceShelf(library)
        self.gallery = Gallery(library)
        #if FOYER_HOUSEHOLD
        downloadsFlow = HouseholdFlow(library.household)
        #endif
        preferences = Preferences.forViewer(library.account)
        #if FOYER_HOUSEHOLD
        downloadsFlow.onReply = { [weak self] text,removed,changed in
            self?.received(text,removed:removed,inventoryChanged:changed)
        }
        #endif
    }
}
