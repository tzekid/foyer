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

struct Route: Hashable {
    let code: String
    let preview: Title?
    let person: Credit?
    init(_ title: Title) { code = title.id; preview = title; person = nil }
    init(_ member: Credit) { code = member.Id ?? ""; person = member; preview = nil }
    static func ==(a:Self,b:Self) -> Bool { a.code == b.code }
    func hash(into hasher:inout Hasher) { hasher.combine(code) }
}

struct Showing: Identifiable {
    let id = UUID()
    let item: Title
    let from: Int64?
    let order: EpisodeOrder?
}

@MainActor @Observable
final class ScreeningRoom {
    let library: Library
    let gallery: Gallery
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
    #if FOYER_HOUSEHOLD
    private let downloadsFlow: HouseholdFlow
    var transfers: HouseholdFlow?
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

    func changed(_ item:Title, updated:Title? = nil) {
        let collection = item.series || item.episode ? shows : films
        collection.changed(item.showID,replacement:updated)
        changes += 1
        refresh += 1
    }

    init(_ library: Library) {
        self.library = library
        self.gallery = Gallery(library)
        #if FOYER_HOUSEHOLD
        downloadsFlow = HouseholdFlow(library.household)
        #endif
        preferences = Preferences.forViewer(library.account)
    }
}
