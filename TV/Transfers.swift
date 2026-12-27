#if FOYER_HOUSEHOLD
import UIKit

@MainActor
final class HouseList: UIScrollView {
    private(set) var keys: [Command] = []
    private var step: CGFloat { 95 }

    func reset() {
        for key in keys { key.removeFromSuperview() }
        keys = []
        contentOffset = .zero
        contentSize = .zero
    }

    @discardableResult
    func row(_ title: String, _ id: String, _ note: String?, enter: (() -> Void)? = nil,
             action: @escaping () -> Void) -> Command {
        let key = Command(title,id,.row,detail:note,size:32,action:action)
        place(key,12,8 + CGFloat(keys.count)*step,bounds.width-24,80)
        key.entered = { [weak self,weak key] in
            guard let self, let key else { return }
            scrollRectToVisible(key.frame.insetBy(dx:0,dy:-6),animated:!UIAccessibility.isReduceMotionEnabled)
            enter?()
        }
        keys.append(key)
        contentSize = CGSize(width:bounds.width,height:step*CGFloat(keys.count))
        return key
    }
}

@MainActor
final class HouseArt: Plane {
    private var request: Task<Void,Never>?
    private weak var cover: UIImageView?

    func display(_ film:House.Film, in gallery:Gallery) {
        request?.cancel()
        subviews.forEach { $0.removeFromSuperview() }
        let name = fitted(film.title,0,0,bounds.width,60,weight:.bold,title:true)
        var y = name.frame.maxY + 10
        let details = fitted(film.facts,0,y,bounds.width,30,lines:2,color:Ink.muted)
        y = details.frame.maxY + 28
        let image = place(UIImageView(),0,y,283,425)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        image.round(16)
        cover = image
        let hasImage = film.poster != nil
        let left:CGFloat = hasImage ? 315 : 0
        let width = bounds.width - left
        var position = y
        if let source = film.poster {
            image.backgroundColor = Ink.cool.withAlphaComponent(0.13)
            request = Task { [weak self,weak image] in
                let poster = await gallery.poster(source)
                guard !Task.isCancelled, let self, let image, image === cover else { return }
                if let poster { image.image = UIImage(cgImage:poster) }
                else {
                    var copy = film
                    copy.poster = nil
                    display(copy,in:gallery)
                }
            }
        }
        func add(_ text:String?, size:CGFloat = 29, lines:Int = 2, color:UIColor = Ink.muted) {
            guard let text, !text.isEmpty, position < bounds.height-size else { return }
            let count = min(lines,max(1,Int((bounds.height-position)/(size * 1.25))))
            let caption = fitted(text, left, position, width, size, lines:count, color:color)
            position = caption.frame.maxY + 19
        }
        add(film.scores, size:29,lines:2,color:Ink.cool)
        add(film.overview,size:32,lines:hasImage ? 7 : 10,color:Ink.chalk)
        if let directors = film.directors, !directors.isEmpty { add("Directed by " + directors) }
        if let cast = film.cast, !cast.isEmpty { add("With " + cast, lines:3) }
    }
}

extension Screen {
    func openLibraryItem(_ id:String, library:Library, gallery:Gallery) {
        job?.cancel()
        job = Task { [weak self] in
            do {
                let item = try await library.title(id)
                guard let self, !Task.isCancelled, viewIfLoaded?.window != nil else { return }
                if item.series { show(Episodes(item,library:library,gallery:gallery)) }
                else { show(Feature(item,library:library,gallery:gallery)) }
            } catch {
                if !Task.isCancelled { self?.alert(error) }
            }
        }
    }
}

/// A permanent row above the list lets the remote leave an empty or failed
/// queue. Network updates never take focus from it or remove a focused row.
final class Transfers: LibraryPage {
    private lazy var service = House.Service(library)
    private let list = HouseList()
    private let storage = Command("Storage","Storage",.pill)
    private let find = Command("Search FileList","Search FileList",.pill)
    private let reload = Command("Refresh","Refresh downloads",.pill)
    private let info = Plane()
    private let note = UILabel()
    private var queue: House.Queue?
    private var activeRow: House.Job?
    private var loading = false
    private var lastLoaded: ContinuousClock.Instant?
    private var autoUpdate: Task<Void,Never>?

    override var first: UIView? { find }
    override var pageBack: Bool { list.keys.contains(where:\.isFocused) }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.line("Downloads",80,151,1114,84,66,weight:.bold,title:true)
        stage.place(note,80,237,1730,50)
        note.font = Ink.font(32,.medium)
        note.textColor = Ink.muted
        stage.place(find,80,315,find.idealWidth,76)
        stage.place(storage,find.frame.maxX+24,315,storage.idealWidth,76)
        stage.place(reload,storage.frame.maxX+24,315,reload.idealWidth,76)
        storage.isHidden = true
        reload.activate = { [weak self] in self?.refresh() }
        find.activate = { [weak self] in
            guard let self else { return }
            let search = FileSearch(library,gallery:gallery,query:"")
            search.changed = { [weak self] in self?.refresh() }
            show(search)
        }
        storage.activate = { [weak self] in
            guard let self else { return }
            let space = StoragePage(service:service)
            space.changed = { [weak self] in self?.refresh() }
            show(space)
        }
        stage.place(list,68,431,993,560)
        stage.place(info,1110,424,722,564)
        preferred = find
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let lastLoaded, ContinuousClock.now-lastLoaded > .seconds(8) { refresh() }
        autoUpdate?.cancel()
        autoUpdate = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(12)) } catch { break }
                guard let self, current else { break }
                if queue?.jobs.contains(where: { $0.available == nil }) == true,
                   !pageBack, presentedViewController == nil { refresh(quiet:true) }
            }
        }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        autoUpdate?.cancel()
    }
    override func back() -> Bool { focus(find); return true }

    private func refresh(quiet:Bool = false) {
        guard !loading else { return }
        loading = true
        if !quiet { note.text = "Checking the server…" }
        job = Task { [weak self,service] in
            defer { self?.loading = false }
            do {
                let update = try await service.jobs()
                guard let self, !Task.isCancelled else { return }
                if quiet && pageBack { return }
                draw(update)
                lastLoaded = .now
            } catch {
                if !Task.isCancelled { self?.note.text = HouseIssue.message(error) }
            }
        }
    }

    private func draw(_ update:House.Queue) {
        queue = update
        note.text = update.capacity
        if !update.can_manage_storage && storage.isFocused { focus(reload) }
        storage.isHidden = !update.can_manage_storage
        reload.frame.origin.x = (storage.isHidden ? find : storage).frame.maxX+24
        // A review can finish while this page is covered. The old row is
        // still the bar's return target, even though it no longer has focus.
        let focused = list.keys.firstIndex { $0.isFocused || $0 === shell?.preferred }
        let previous = activeRow?.id
        list.reset()
        info.subviews.forEach { $0.removeFromSuperview() }
        for item in update.jobs {
            list.row(item.name,"Download \(list.keys.count)",item.status,enter:{ [weak self] in
                self?.describe(item)
            }) { [weak self] in self?.choose(item) }
        }
        if let top = update.jobs.first { describe(top) }
        else {
            activeRow = nil
            info.line("Nothing downloading",0,10,716,70,44,weight:.bold)
            info.fitted("Use Search FileList to find a title for this server.",0,93,695,33,lines:3,color:Ink.muted)
        }
        if let focused {
            let at = update.jobs.firstIndex(where: { $0.id == previous }) ?? min(focused,update.jobs.count-1)
            let target = at < 0 ? find : list.keys[at]
            preferred = target
            shell?.preferred = target
            if shell?.navigation?.topViewController === shell { shell?.focus(target) }
        }
    }

    private func describe(_ item:House.Job) {
        activeRow = item
        info.subviews.forEach { $0.removeFromSuperview() }
        let title = info.fitted(item.name,0,9,711,53,weight:.bold,title:true)
        let y = title.frame.maxY + 31
        let rail = info.place(Plane(),0,y,700,10)
        rail.backgroundColor = .white.withAlphaComponent(0.20)
        rail.round(5)
        rail.place(UIView(),0,0,7*item.progress,10).backgroundColor = Ink.cool
        info.line(item.detail,0,y+35,711,55,33,weight:.medium)
        let action: String
        if item.available != nil { action = "Select to open in your library." }
        else if item.progress < 100 && !item.changing && queue?.can_cancel_downloads == true {
            action = "Select to review cancellation."
        } else { action = "Check again when the server finishes importing the title." }
        info.fitted(action,0,y+111,698,31,lines:3,color:Ink.muted)
    }

    private func choose(_ item:House.Job) {
        if let id = item.available?.id, id.isServiceID {
            openLibraryItem(id,library:library,gallery:gallery)
            return
        }
        guard !loading, !item.changing, item.progress < 100, queue?.can_cancel_downloads == true else {
            refresh()
            return
        }
        let review = RemovalPage(service:service) { [service] in try await service.preview(item) }
        review.changed = { [weak self] in self?.refresh() }
        show(review)
    }
}
#endif
