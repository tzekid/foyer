import Foundation
import Observation

@MainActor @Observable
final class Shelves {
    private(set) var all: [Title] = []
    private(set) var titles: [Title] = []
    private(set) var genres: [String] = []
    private(set) var decades: [Int] = []
    private(set) var letters: [(String,String)] = []
    private(set) var total: Int?
    private(set) var complete = false
    private(set) var problem: String?
    // A favorite or playback change affects a title, not the whole index.
    // Keep invalidations for tabs that aren't currently on screen.
    private var pending: Set<String> = []
    var filters = Selection() { didSet { if filters != oldValue { apply() } } }
    var selected: String?
    var leading: String?
    @ObservationIgnored private var positions: [String:Int] = [:]
    var currentIndex: Int { selected.flatMap { positions[$0] } ?? 0 }
    var current: Title? { titles.isEmpty ? nil : titles[currentIndex] }
    private var loading = 0

    func select(_ title:Title) { selected = title.id }

    private func apply() {
        titles = filters.apply(all)
        positions = Dictionary(uniqueKeysWithValues: titles.enumerated().map { ($0.element.id, $0.offset) })
        if selected.flatMap({ positions[$0] }) == nil { selected = titles.first?.id }
        if leading.flatMap({ positions[$0] }) == nil { leading = nil }
        letters = []
        if filters.order == .title {
            var used = Set<String>()
            for title in titles {
                let initial = (title.SortName ?? title.Name).trimmingCharacters(in:.whitespacesAndNewlines).prefix(1)
                let letter = initial.first?.isLetter == true ? initial.uppercased() : "#"
                if used.insert(letter).inserted { letters.append((letter,title.id)) }
            }
        }
    }

    private func populate(_ entries:[Title]) {
        all = entries
        genres = Set(entries.flatMap{ $0.Genres ?? [] }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        decades = Set(entries.compactMap { $0.ProductionYear.map { $0/10*10 } }).sorted(by:>)
        apply()
    }

    #if FOYER_HOUSEHOLD
    func invalidate() {
        loading += 1
        complete = false
        total = nil
    }

    func remove(_ id:String) {
        guard all.contains(where:{ $0.id == id }) else { return }
        let index = currentIndex
        pending.remove(id)
        populate(all.filter { $0.id != id })
        total = all.count
        if !titles.isEmpty { selected = titles[min(index,titles.count-1)].id }
    }
    #endif

    func changed(_ id: String, replacement: Title? = nil) {
        guard let index = all.firstIndex(where:{ $0.id == id }) else { return }
        guard let replacement, replacement.id == id else {
            pending.insert(id)
            return
        }
        // Keep the compact catalog entry and the server's sorting fields.
        all[index].UserData = replacement.UserData
        all[index].localTime = replacement.localTime
        pending.remove(id)
        apply()
    }

    private func reconcile(_ room:ScreeningRoom) async {
        let request = loading
        for id in pending {
            do {
                let item = try await room.library.title(id)
                guard !Task.isCancelled, request == loading, pending.contains(id) else { return }
                changed(id,replacement:item)
            } catch {
                guard !Task.isCancelled, request == loading else { return }
                if error as? Failure == .expired { room.report(error); return }
                if error as? Failure == .missing {
                    pending.remove(id)
                    all.removeAll { $0.id == id }
                    total = all.count
                    apply()
                }
            }
        }
    }

    func load(_ room:ScreeningRoom,shows:Bool,reload:Bool=false) async {
        if complete && !reload {
            await reconcile(room)
            return
        }
        loading += 1
        let request = loading
        complete = false
        problem = nil
        var entries: [Title] = []
        var keys = Set<String>()
        var offset = 0
        do {
            while !Task.isCancelled {
                let page = try await room.library.page(shows:shows,offset:offset,limit:160)
                guard !Task.isCancelled, request == loading else { return }
                if let count = page.TotalRecordCount { total = count }
                if page.Items.isEmpty { break }
                let previous = entries.count
                entries.append(contentsOf:page.Items.filter { keys.insert($0.id).inserted })
                guard entries.count > previous else { throw Failure.invalid }
                offset += page.Items.count
                if all.isEmpty { populate(entries) }
                if let total, total > 0, offset >= total { break }
                if (total ?? 0) <= 0, page.Items.count < 160 { break }
                await Task.yield()
            }
            guard !Task.isCancelled, request == loading else { return }
            populate(entries)
            total = entries.count
            complete = true
            await reconcile(room)
        } catch {
            guard !Task.isCancelled,request == loading else { return }
            if error as? Failure == .expired { room.report(error) }
            else { problem = Failure.message(error) }
        }
    }
}

extension ScreeningRoom {
    func back() {
        if path[section]?.isEmpty == false { path[section]?.removeLast() }
        else if section == .search { section = beforeSearch }
    }

    func toSearch() {
        if section != .search { beforeSearch = section }
        section = .search
        path[.search] = []
    }
}

extension ScreeningRoom {
    func chooseShuffle(_ series:Title) {
        guard series.series else { return }
        shuffleID = series.id
        present(series)
    }
}

extension Credit {
    init(person:Title) {
        Id = person.id
        Name = person.Name
        Type = "Actor"
        Role = nil
        PrimaryImageTag = person.ImageTags?["Primary"]
    }
}
