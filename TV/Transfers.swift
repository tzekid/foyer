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

extension Screen {
    func openLibraryItem(_ id:String, library:Library, gallery:Gallery, manage:((Screen, String) -> Void)? = nil) {
        job?.cancel()
        job = Task { [weak self] in
            do {
                let item = try await library.title(id)
                guard let self, !Task.isCancelled, viewIfLoaded?.window != nil else { return }
                if item.series {
                    let page = Episodes(item,library:library,gallery:gallery)
                    page.manage = manage
                    show(page)
                } else {
                    let page = Feature(item,library:library,gallery:gallery)
                    if !item.episode { page.manage = manage }
                    show(page)
                }
            } catch {
                if !Task.isCancelled { self?.alert(error) }
            }
        }
    }
}

/// A permanent row above the list lets the remote leave an empty or failed
/// queue. Network updates never take focus from it or remove a focused row.
final class Transfers: LibraryPage {
    private var service: House.Service { library.household }
    private let list = HouseList()
    private let storage = Command("Storage","Storage",.pill)
    private let find = Command("Search FileList","Search FileList",.pill)
    private let reload = Command("Refresh","Refresh downloads",.pill)
    private let info = Plane()
    private let scene = Picture()
    private var reading: Task<Void,Never>?
    private var details: Title?
    private let note = UILabel()
    private let manage = Command("Manage on server","Manage download",.pill,size:30)
    private lazy var bridge = stage.bridge(1065,433,38,558)
    private var queue: House.Queue?
    private var activeRow: House.Job?
    private var loading = false
    private var lastLoaded: ContinuousClock.Instant?
    private var autoUpdate: Task<Void,Never>?

    override var first: UIView? { find }
    override var pageBack: Bool { manage.isFocused || list.keys.contains(where:\.isFocused) }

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
        find.activate = { [weak self] in self?.shell?.browseCatalog() }
        storage.activate = { [weak self] in
            guard let self else { return }
            let space = StoragePage(service:service)
            space.changed = { [weak self] in self?.refresh() }
            show(space)
        }
        stage.place(list,68,431,993,560)
        stage.place(scene,1110,151,717,323)
        scene.round(18)
        stage.place(info,1110,487,722,340)
        stage.place(manage,1110,833,manage.idealWidth,74)
        manage.isHidden = true
        manage.activate = { [weak self] in
            guard let self, let id = activeRow?.available?.id else { return }
            manageTitle(id,from:self)
        }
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
    override func didUpdateFocus(in context:UIFocusUpdateContext,with coordinator:UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        if manage.isFocused {
            let index = queue?.jobs.firstIndex(where:{ $0.id == activeRow?.id })
            bridge.preferredFocusEnvironments = index.map { [list.keys[$0]] } ?? []
        } else {
            bridge.preferredFocusEnvironments = !manage.isHidden && list.keys.contains(where:\.isFocused) ? [manage] : []
        }
    }

    override func back() -> Bool {
        if manage.isFocused,let index = queue?.jobs.firstIndex(where:{ $0.id == activeRow?.id }) {
            focus(list.keys[index])
        } else { focus(find) }
        return true
    }

    func refresh(quiet:Bool = false) {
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
        let wasManaging = manage.isFocused || manage === shell?.preferred
        queue = update
        note.text = update.capacity
        if !update.can_manage_storage && storage.isFocused { focus(reload) }
        storage.isHidden = !update.can_manage_storage
        reload.frame.origin.x = (storage.isHidden ? find : storage).frame.maxX+24
        // A review can finish while this page is covered. The old row is
        // still the bar's return target, even though it no longer has focus.
        let focused = wasManaging ? 0 : list.keys.firstIndex { $0.isFocused || $0 === shell?.preferred }
        let previous = activeRow?.id
        list.reset()
        manage.isHidden = true
        info.subviews.forEach { $0.removeFromSuperview() }
        for item in update.jobs {
            list.row(item.name,"Download \(list.keys.count)",item.status,enter:{ [weak self] in
                self?.describe(item)
            }) { [weak self] in self?.choose(item) }
        }
        let row = focused.flatMap { index in
            update.jobs.firstIndex(where:{ $0.id == previous }) ?? (update.jobs.isEmpty ? nil : min(index,update.jobs.count-1))
        }
        if let selected = row.map({ update.jobs[$0] }) ?? update.jobs.first { describe(selected) }
        else {
            reading?.cancel()
            scene.clear()
            details = nil
            activeRow = nil
            info.line("Nothing downloading",0,10,716,70,44,weight:.bold)
            info.fitted("Use Search FileList to find a title for this server.",0,93,695,33,lines:3,color:Ink.muted)
        }
        if focused != nil {
            let target = row.map { list.keys[$0] } ?? find
            preferred = target
            shell?.preferred = target
            if shell?.navigation?.topViewController === shell { shell?.focus(target) }
        }
    }

    private func describe(_ item:House.Job) {
        activeRow = item
        manage.isHidden = queue?.can_manage_storage != true || item.available?.id.isServiceID != true || item.changing
        reading?.cancel()
        info.subviews.forEach { $0.removeFromSuperview() }
        if let id = item.available?.id, id.isServiceID, !item.changing {
            if let details, details.id == id { render(details,job:item); return }
            scene.clear()
            details = nil
            render(nil,job:item)
            reading = Task { [weak self,library] in
                do {
                    try await Task.sleep(for:.milliseconds(160))
                    let title = try await library.title(id)
                    guard !Task.isCancelled, let self, activeRow?.available?.id == title.id else { return }
                    details = title
                    if let image = title.landscape {
                        scene.display(image,in:gallery,width:1040)
                    }
                    render(title,job:item)
                } catch {
                    if !Task.isCancelled, error as? Failure == .expired { self?.navigation?.expired() }
                }
            }
            return
        }
        scene.clear()
        details = nil
        info.frame.origin.y = 424
        let title = info.fitted(item.name,0,9,711,53,lines:2,weight:.bold,title:true)
        let y = title.frame.maxY + 31
        let rail = info.place(Plane(),0,y,700,10)
        rail.backgroundColor = .white.withAlphaComponent(0.20)
        rail.round(5)
        rail.place(UIView(),0,0,7*item.progress,10).backgroundColor = Ink.cool
        info.line(item.detail,0,y+35,711,55,33,weight:.medium)
        let action: String
        if item.changing { action = "The server is updating this download." }
        else if item.progress < 100 && !item.changing && queue?.can_cancel_downloads == true {
            action = "Select to review cancellation."
        } else { action = "Check again when the server finishes importing the title." }
        info.fitted(action,0,y+111,698,31,lines:3,color:Ink.muted)
    }

    private func render(_ film:Title?,job item:House.Job) {
        info.frame.origin.y = film?.landscape == nil ? 390 : 487
        info.subviews.forEach { $0.removeFromSuperview() }
        let title = info.fitted(film?.Name ?? item.name,0,7,710,51,lines:2,weight:.bold,title:true)
        let meta = info.fitted(film?.line ?? "In your library",0,title.frame.maxY+14,710,30,lines:1,weight:.medium,color:Ink.cool)
        if let overview = film?.Overview, !overview.isEmpty {
            info.fitted(overview,0,meta.frame.maxY+19,706,31,lines:3,color:Ink.chalk)
        } else {
            info.fitted("Select to open in your library.",0,meta.frame.maxY+19,706,31,lines:2,color:Ink.muted)
        }
    }

    private func manageTitle(_ id:String, from sender:Screen) {
        guard queue?.can_manage_storage == true else { return }
        let page = ManageFiles(service:service,item:id)
        page.changed = { [weak self] in self?.refresh() }
        sender.show(page)
    }

    private func choose(_ item:House.Job) {
        if let id = item.available?.id, id.isServiceID {
            var options:((Screen, String) -> Void)?
            if queue?.can_manage_storage == true, !item.changing {
                options = { [weak self] page, selected in self?.manageTitle(selected,from:page) }
            }
            openLibraryItem(id,library:library,gallery:gallery,manage:options)
            return
        }
        guard !loading, !item.changing, item.progress < 100, queue?.can_cancel_downloads == true else {
            refresh()
            return
        }
        let review = ServerReview(service:service,review:.cancel(item))
        review.changed = { [weak self] in self?.refresh() }
        show(review)
    }
}
#endif
