#if FOYER_HOUSEHOLD
import UIKit

@MainActor
final class HouseList: UIScrollView {
    private(set) var keys: [Command] = []
    private let step: CGFloat = 95
    private var end: CGFloat = 8

    func reset() {
        subviews.filter { $0 is Command || $0 is UILabel }.forEach { $0.removeFromSuperview() }
        keys = []
        end = 8
        contentOffset = .zero
        contentSize = .zero
    }

    @discardableResult
    func row(_ title: String, _ id: String, _ note: String?, enter: (() -> Void)? = nil,
             action: @escaping () -> Void) -> Command {
        let key = Command(title,id,.row,detail:note,size:32,action:action)
        place(key,12,end,bounds.width-24,80)
        end += step
        key.entered = { [weak self,weak key] in
            guard let self, let key else { return }
            let above: CGFloat = key === keys.first ? key.frame.minY : 6
            scrollRectToVisible(CGRect(x:0,y:key.frame.minY-above,width:bounds.width,height:key.frame.height+above+6),
                                animated:!UIAccessibility.isReduceMotionEnabled)
            enter?()
        }
        keys.append(key)
        contentSize = CGSize(width:bounds.width,height:end)
        return key
    }

    func heading(_ text: String) {
        if end > 8 { end += 10 }
        let label = line(text,16,end,bounds.width-32,46,28,weight:.medium,color:Ink.muted)
        label.accessibilityTraits.insert(.header)
        end += 54
        contentSize = CGSize(width:bounds.width,height:end)
    }
}

extension Screen {
    func openLibraryItem(_ id:String, library:Library, gallery:Gallery) {
        job?.cancel()
        job = Task { [weak self] in
            do {
                let item = try await library.title(id)
                guard let self, !Task.isCancelled, viewIfLoaded?.window != nil else { return }
                if item.series {
                    let page = Episodes(item,library:library,gallery:gallery)
                    show(page)
                } else {
                    let page = Feature(item,library:library,gallery:gallery)
                    show(page)
                }
            } catch {
                if !Task.isCancelled { self?.alert(error) }
            }
        }
    }
}

/// Keep server work and completed titles together. Focus follows an entry
/// across progress, a section change and a refresh, including on failure.
final class Transfers: LibraryPage {
    private typealias Row = House.Downloads.Row
    private var service: House.Service { library.household }
    private let list = HouseList()
    private let find = Command("Search FileList","Search FileList",.pill)
    private let server = Command("On server","On server",.pill,size:30)
    private let archive = Command("Archive","Archive",.pill,size:30)
    private let reload = Command("Refresh","Refresh downloads",.pill)
    private let info = Plane()
    private let scene = Picture()
    private let capacity = UILabel()
    private let track = Plane()
    private let used = Plane()
    private let note = UILabel()
    private weak var receipt: UIView?
    private let manage = Command("Manage on server","Manage download",.pill,size:30)
    private lazy var bridge = stage.bridge(1065,361,38,630)
    private lazy var toolbarGap = stage.bridge(68,319,993,32)
    private weak var lastAction: Command?
    private var snapshot:House.Downloads?
    private var rows:[Row] = []
    private var activeID:String?
    private var activeRow: Row? { rows.first(where:{ $0.id == activeID }) }
    private var needsRefresh = false
    private var loading = false
    private var again = false
    private var reading: Task<Void,Never>?
    private var fetch: Task<Void,Never>?
    private var details: Title?
    private var lastLoaded: ContinuousClock.Instant?
    private var autoUpdate: Task<Void,Never>?

    override var first: UIView? { find }
    override var pageBack: Bool { archive.current || manage.isFocused || list.keys.contains(where:\.isFocused) }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.line("Downloads",80,137,965,82,66,weight:.bold,title:true)
        stage.place(find,80,237,find.idealWidth,76)
        stage.place(server,find.frame.maxX+20,237,server.idealWidth,76)
        stage.place(archive,server.frame.maxX+12,237,archive.idealWidth,76)
        stage.place(reload,find.frame.maxX+20,237,reload.idealWidth,76)
        showModes(false)
        reload.activate = { [weak self] in self?.refresh() }
        find.activate = { [weak self] in self?.shell?.browseCatalog() }
        server.activate = { [weak self] in self?.chooseArchive(false) }
        archive.activate = { [weak self] in self?.chooseArchive(true) }
        stage.place(list,68,353,993,633)
        stage.place(capacity,1110,150,720,53)
        capacity.font = Ink.font(32,.semibold)
        capacity.textColor = Ink.chalk
        capacity.adjustsFontSizeToFitWidth = true
        stage.place(track,1110,215,717,10).backgroundColor = .white.withAlphaComponent(0.13)
        track.round(5)
        track.place(used,0,0,0,10).backgroundColor = Ink.cool
        track.isHidden = true
        stage.place(note,1110,238,727,86)
        note.numberOfLines = 2
        note.font = Ink.font(28,.medium)
        note.textColor = Ink.muted
        stage.place(scene,1110,336,717,279)
        scene.round(16)
        stage.place(info,1110,631,722,346)
        stage.place(manage,1110,918,manage.idealWidth,71)
        manage.isHidden = true
        manage.activate = { [weak self] in
            guard let self, !needsRefresh, let row = activeRow, snapshot?.queue.can_manage_storage == true else { return }
            if let id = row.libraryID { show(ManageFiles(service:service,item:id)) }
        }
        preferred = find
        refresh()
    }

    private func showModes(_ allowed:Bool) {
        if !allowed {
            if archive.isFocused || server.isFocused { focus(reload) }
            archive.current = false
        }
        server.current = !archive.current
        server.isHidden = !allowed
        archive.isHidden = !allowed
        reload.frame.origin.x = (allowed ? archive : find).frame.maxX+20
    }

    // A delayed reply shares the reserve note’s space. Refresh can update
    // the capacity and the underlying note without obscuring the selection.
    func showReceipt(_ title:String, _ text:String) {
        receipt?.removeFromSuperview()
        note.isHidden = true
        let box = stage.place(Plane(),1110,232,727,100)
        receipt = box
        box.isUserInteractionEnabled = false
        let subject = box.line(title,0,0,727,36,28,weight:.semibold)
        subject.lineBreakMode = .byTruncatingMiddle
        subject.isAccessibilityElement = false
        let result = box.fitted(text,0,36,727,26,lines:2,weight:.medium,color:Ink.cool)
        result.accessibilityIdentifier = "Server result text"
        result.accessibilityLabel = title + ". " + text
        Task { [weak self,weak box] in
            try? await Task.sleep(for:.seconds(6))
            guard let self, let box, box === receipt else { return }
            box.removeFromSuperview()
            note.isHidden = false
        }
    }

    private func chooseArchive(_ active:Bool) {
        guard active != archive.current, !archive.isHidden else { return }
        archive.current = active
        server.current = !active
        clearRows()
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !loading && (lastLoaded.map { .now - $0 > .seconds(8) } ?? true) { refresh() }
        autoUpdate?.cancel()
        autoUpdate = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(5)) } catch { break }
                guard let self, current else { break }
                if needsRefresh || snapshot?.updating == true || snapshot?.warning != nil,
                   presentedViewController == nil { refresh(quiet:true) }
            }
        }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        autoUpdate?.cancel()
    }
    override func didUpdateFocus(in context:UIFocusUpdateContext,with coordinator:UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        updateBridge()
    }

    private func updateBridge() {
        // Up from the full-width row should undo Down from any toolbar action.
        let inList = list.keys.contains(where:\.isFocused)
        if let action = [find,server,archive,reload].first(where:\.isFocused) {
            lastAction = action
            toolbarGap.preferredFocusEnvironments = list.keys.first.map { [$0] } ?? []
        } else if inList {
            let previous = lastAction ?? find
            toolbarGap.preferredFocusEnvironments = [previous.isHidden ? find : previous]
        } else {
            toolbarGap.preferredFocusEnvironments = []
        }
        if manage.isFocused {
            let index = rows.firstIndex(where:{ $0.id == activeID })
            if let index, list.keys.indices.contains(index) {
                bridge.preferredFocusEnvironments = [list.keys[index]]
            } else {
                bridge.preferredFocusEnvironments = []
            }
        } else {
            bridge.preferredFocusEnvironments = !manage.isHidden && inList ? [manage] : []
        }
    }

    override func back() -> Bool {
        if manage.isFocused,let index = rows.firstIndex(where:{ $0.id == activeID }) {
            focus(list.keys[index])
        } else if archive.current && !list.keys.contains(where:\.isFocused) {
            chooseArchive(false)
            focus(server)
        } else { focus(lastAction.flatMap { $0.isHidden ? nil : $0 } ?? find) }
        return true
    }

    func refresh(quiet:Bool = false) {
        guard !loading else { if !quiet { again = true }; return }
        loading = true
        let cloud = archive.current
        let previous = quiet && !needsRefresh ? snapshot : nil
        if !quiet { note.text = "Checking the server…" }
        fetch = Task { [weak self,service] in
            defer {
                self?.loading = false
                if let self, again { again = false; refresh() }
            }
            do {
                let fresh = try await service.downloads(archive:cloud,previous:previous)
                guard let self, !Task.isCancelled, archive.current == cloud else { return }
                if quiet && !current { return }
                if !fresh.queue.can_manage_storage { archive.current = false }
                draw(fresh)
                lastLoaded = .now
            } catch {
                guard let self, !Task.isCancelled else { return }
                guard archive.current == cloud else { return }
                if case HouseIssue.unavailable = error, snapshot != nil {
                    needsRefresh = true
                    if manage.isFocused { _ = back() }
                    manage.isHidden = true
                    if let activeRow { render(activeRow) }
                    note.text = "Showing the last update. Retrying…"
                    updateBridge()
                    return
                }
                if pageBack { focus(reload) }
                showModes(false)
                clearRows()
                capacity.text = nil
                track.isHidden = true
                note.text = HouseIssue.message(error)
            }
        }
    }

    override func serverChanged() {
        lastLoaded = nil
        if current { refresh() }
    }

    private func clearRows() {
        reading?.cancel()
        snapshot = nil
        needsRefresh = false
        details = nil
        rows = []
        activeID = nil
        manage.isHidden = true
        list.reset()
        info.subviews.forEach { $0.removeFromSuperview() }
        scene.clear()
        updateBridge()
    }

    private func draw(_ next:House.Downloads) {
        defer { updateBridge() }
        let admin = next.queue.can_manage_storage
        showModes(admin)
        capacity.text = next.queue.capacity
        if let storage = next.storage {
            note.text = House.bytes(storage.free_bytes) + " free of " + House.bytes(storage.total_bytes) + " including reserves"
            track.isHidden = false
            used.frame.size.width = 717 * min(1,max(0,storage.used_bytes / max(storage.total_bytes,1)))
        } else {
            note.text = nil
            track.isHidden = true
        }
        if archive.current { note.text = "Archived titles and transfers" }
        if let warning = next.warning { note.text = warning }
        let wasManaging = manage.isFocused || manage === shell?.preferred
        let held = list.keys.firstIndex { $0.isFocused || $0 === shell?.preferred }
        let newRows = next.sections.flatMap(\.rows)
        let same = newRows.map(\.id) == rows.map(\.id)
            && next.sections.map(\.id) == snapshot?.sections.map(\.id)
            && next.sections.map({ $0.rows.count }) == snapshot?.sections.map({ $0.rows.count })
        rows = newRows
        snapshot = next
        needsRefresh = false
        if same {
            for (key,row) in zip(list.keys,rows) {
                guard key.note.text != row.status || key.name.text != row.name else { continue }
                key.note.text = row.status
                key.name.text = row.name
                key.accessibilityValue = row.status
                key.accessibilityLabel = row.name
                key.setNeedsLayout()
            }
        } else {
            let origin = list.contentOffset.y
            list.reset()
            for section in next.sections {
                list.heading(section.name + "   ·   " + String(section.rows.count))
                for row in section.rows {
                    let id = row.id
                    list.row(row.name,"Download \(list.keys.count)",row.status,enter:{ [weak self] in
                        self?.describe(id)
                    }) { [weak self] in
                        guard let self,let current = rows.first(where:{ $0.id == id }) else { return }
                        choose(current)
                    }
                }
            }
            list.contentOffset.y = min(origin,max(0,list.contentSize.height-list.bounds.height))
        }
        guard !rows.isEmpty else {
            if wasManaging || held != nil { focus(find) }
            activeID = nil
            reading?.cancel()
            manage.isHidden = true
            scene.clear()
            info.subviews.forEach { $0.removeFromSuperview() }
            info.frame.origin.y = 444
            info.fitted(archive.current ? "Nothing archived" : "No downloads",0,0,716,47,weight:.bold,title:true)
            return
        }
        let index = rows.firstIndex { $0.id == activeID } ?? min(held ?? 0,rows.count-1)
        describe(rows[index].id)
        if (!same && held != nil) || (wasManaging && manage.isHidden) {
            let key = list.keys[index]
            preferred = key
            if shell?.current === self {
                shell?.preferred = key
                if current { focus(key) }
            }
        }
    }

    private func describe(_ id:String) {
        guard let row = rows.first(where:{ $0.id == id }) else { return }
        activeID = id
        manage.isHidden = needsRefresh || snapshot?.queue.can_manage_storage != true || row.libraryID == nil
        reading?.cancel()
        if details?.id != row.libraryID || row.libraryID == nil { scene.clear(); details = nil }
        render(row)
        guard let item = row.libraryID, details == nil else { return }
        reading = Task { [weak self,library] in
            do {
                try await Task.sleep(for:.milliseconds(160))
                let title = try await library.title(item)
                guard !Task.isCancelled, let self, activeID == id, let current = activeRow,
                      current.libraryID == title.id else { return }
                details = title
                if let image = title.landscape {
                    scene.display(image,in:gallery,width:1040)
                }
                render(current)
            } catch {
                if !Task.isCancelled, error as? Failure == .expired { self?.navigation?.expired() }
            }
        }
    }

    private func render(_ row:Row) {
        info.subviews.forEach { $0.removeFromSuperview() }
        let art = details?.landscape != nil
        info.frame.origin.y = art ? 626 : 417
        let title = info.fitted(details?.Name ?? row.name,0,6,716,art ? 48 : 56,lines:2,weight:.bold,title:true)
        var y = title.frame.maxY+14
        let sub:String
        let text:String
        if row.libraryID != nil {
            sub = House.line(details?.line,row.group?.item.size)
            text = details.flatMap { $0.descriptionLine.isEmpty ? nil : $0.descriptionLine } ?? "Select to open in your library."
        } else if let file = row.group {
            sub = House.line(file.detail,file.item.status)
            text = file.needsReview ? "Removal stopped. Select to review the remaining files." : file.item.availability + " Select to manage."
        } else if case .archived(let transfer) = row, let archive = snapshot?.archive {
            sub = House.line(transfer.destination, transfer.subtitle)
            text = transfer.explanation(archive.providers)
        } else if let job = row.job {
            if !job.changing {
                let rail = info.place(Plane(),0,y+7,700,10)
                rail.backgroundColor = .white.withAlphaComponent(0.20)
                rail.round(5)
                rail.place(UIView(),0,0,7*job.progress,10).backgroundColor = Ink.cool
                y += 38
            }
            sub = job.detail
            if job.needsReview { text = "Review the interrupted removal under Needs attention, or refresh to check the server." }
            else if job.changing { text = "The server is updating this download." }
            else if job.progress < 100 && snapshot?.queue.can_cancel_downloads == true {
                text = "Select to review cancellation."
            } else { text = "This title will appear in your library after the import finishes." }
        } else { return }
        if !sub.isEmpty {
            let line = info.fitted(sub,0,y,710,29,lines:art ? 1 : 2,weight:.medium,color:Ink.cool)
            y = line.frame.maxY+14
        }
        let room = manage.isHidden ? 971 : 900
        let lines = max(1,min(6,Int((CGFloat(room) - info.frame.minY - y)/38)))
        info.fitted(needsRefresh ? "Select to check the server again." : text,0,y,710,31,lines:lines,color:Ink.chalk)
    }

    private func choose(_ row:Row) {
        guard !needsRefresh else { refresh(); return }
        if let id = row.libraryID {
            openLibraryItem(id,library:library,gallery:gallery)
        } else if let group = row.group {
            show(ManageFiles(service:service,root:group))
        } else if case .archived(let transfer) = row, let archive = snapshot?.archive {
            show(ServerReview(service:service,review:.restore(transfer,archive.providers)))
        } else if let item = row.job {
            guard !item.changing, item.progress < 100, snapshot?.queue.can_cancel_downloads == true else {
                refresh()
                return
            }
            show(ServerReview(service:service,review:.cancel(item)))
        }
    }
}
#endif
