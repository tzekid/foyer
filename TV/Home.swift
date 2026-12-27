import UIKit

@MainActor
final class Home: LibraryPage {
    private let stream = UIScrollView()
    private var shelves: [WatchLane] = []
    private var active = 0
    private var feed: Tonight?
    private var stale = false
    private var below: [WatchShelf] = []
    private var opening: Task<Void,Never>?
    private var undo: Title?
    private var undoRow = 0
    private var topGuide: UIFocusGuide?
    private var selected: WatchLane? { shelves.indices.contains(active) ? shelves[active] : nil }
    private var switchingShelf = false

    private var invitation:Task<Void,Never>?

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        listenForStarts()
    }

    override func viewWillDisappear(_ animated:Bool) {
        stopListening()
        super.viewWillDisappear(animated)
    }

    override func willMove(toParent parent:UIViewController?) {
        if parent == nil { stopListening() }
        super.willMove(toParent:parent)
    }

    func stopListening() {
        navigation?.remote?.release(self)
        invitation?.cancel()
        invitation = nil
    }

    private var visibleWatch:Bool {
        guard current, let shell, let stack = shell.navigation,
              stack.visibleViewController === shell, stack.isViewing(library),
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return false }
        return true
    }

    func listenForStarts() {
        guard visibleWatch,
              Preferences.forViewer(library.account).remoteMode == .start else { return }
        navigation?.remote?.atWatch(self) { [weak self] request in
            guard let self, invitation == nil else { return }
            invitation = Task { [weak self] in
                await self?.receive(request)
                if !Task.isCancelled { self?.invitation = nil }
            }
        }
    }

    private func receive(_ request:RemoteListener.Start) async {
        func acceptedItem() -> String? {
            guard !Task.isCancelled else { return nil }
            return request.firstItem(for:library.userID,
                                     allowed:Preferences.forViewer(library.account).remoteMode == .start,
                                     idle:visibleWatch && opening == nil)
        }
        guard let id = acceptedItem() else { return }
        do {
            try await library.verify()
            let chosen = try await library.version(id,fromRemote:true)
            guard acceptedItem() == id, !chosen.offline else { return }
            activate(chosen)
        } catch {
            guard acceptedItem() == id else { return }
            if error as? Failure == .expired { navigation?.expired() }
            else if error as? Failure == .refused { navigation?.restrictViewer() }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    #if FOYER_HOUSEHOLD
    override func serverChanged() { refresh() }
    #endif

    func refresh() {
        job?.cancel()
        if feed == nil { prepareShelves() }
        job = Task { [weak self, library] in
            do {
                let fresh = try await library.home()
                guard !Task.isCancelled, let self else { return }
                stale = false
                let later = feed != nil && active > 0
                if !later { apply(fresh,more:[]) }
                let more = try await library.browseAfter(fresh)
                guard !Task.isCancelled else { return }
                if later { apply(fresh,more:more) }
                else { addLower(fresh,more:more) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if (error as? Failure) == .expired { navigation?.expired(); return }
                if error as? Failure == .refused { navigation?.restrictViewer(); return }
                if feed == nil { status("Can’t open Watch", detail: Failure.message(error)) }
                else {
                    stale = true
                    if let key = shelves.first?.actions.subviews.first(where:{ $0.accessibilityIdentifier == "Refresh" }) as? Command {
                        key.name.text = "Out of date · Refresh"
                        key.accessibilityLabel = key.name.text
                        key.frame.size.width = key.idealWidth
                    }
                }
            }
        }
    }

    private func prepareShelves() {
        topGuide?.isEnabled = false
        resetStage()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.placeholder(93,172,1360,649)
        stage.placeholder(1478,172,442,649)
        for i in 0..<5 { stage.placeholder(93+CGFloat(i)*380,910,354,190) }
        stage.activity("Loading Watch",746,470)
    }

    private func status(_ text: String, detail: String? = nil) {
        shelves.removeAll()
        stream.subviews.compactMap { $0 as? WatchLane }.forEach { $0.removeFromSuperview() }
        topGuide?.isEnabled = false
        resetStage()
        stage.place(Tint.room(cool: true), 0, 0, 1920, 1080)
        stage.line("Foyer", 130, 414, 760, 49, 36, weight: .semibold, color: Ink.cool)
        let title = stage.fitted(text, 130, 480, 880, 78, weight: .bold, title: true)
        if let detail {
            stage.fitted(detail, 130, title.frame.maxY + 10, 815, 34, lines: 5)
            let retry = Command("Refresh", "Refresh") { [weak self] in self?.refresh() }
            stage.place(retry, 1040, 414, 750, 94)
            stage.place(Command("Change server", "Change server") { [weak self] in self?.navigation?.changeServer() },
                        1040, 524, 750, 94)
            focus(retry)
        }
    }

    private func apply(_ data: Tonight, more: [WatchShelf], restore: String? = nil) {
        let hidden = HiddenFromWatch.list(library.account)
        let rows = data.shelves(more:more,hidden:hidden)
        guard !data.picks.isEmpty || !rows.isEmpty else {
            feed = nil
            status("Nothing to watch yet",detail:"No films or series are available for \(library.account.viewer.Name) on \(library.account.name).")
            return
        }
        let previous = restore ?? selected?.title.showID
        let last = selected?.name
        feed = data
        below = more
        let restored = rows.firstIndex { row in row.items.contains { $0.showID == previous } }
        let old = rows.firstIndex { $0.name == last }
        active = restored ?? old ?? min(active,max(0,rows.count-1))
        if let undo {
            if !hidden.contains(undo.showID) { self.undo = nil }
            undoRow = min(undoRow,max(0,rows.count-1))
        }
        switchingShelf = true
        resetStage()
        shelves.forEach { $0.removeFromSuperview() }
        shelves.removeAll()
        stage.place(Tint.room(cool:active == 0),0,0,1920,1080)
        guard !rows.isEmpty else {
            let about = stage.fitted("Everything is hidden",97,392,1419,78,weight:.bold,title:true)
            stage.line("Your viewing history is still in Jellyfin.",100,about.frame.maxY+25,1420,68,35)
            let restore = Command("Show all again","Restore",.pill) { [weak self] in self?.restoreAll() }
            stage.place(restore,98,673,restore.idealWidth,78)
            topGuide?.isEnabled = false
            switchingShelf = false
            focus(restore)
            return
        }
        stage.place(stream,0,135,1920,925)
        stream.contentInsetAdjustmentBehavior = .never
        stream.showsVerticalScrollIndicator = false
        stream.isScrollEnabled = false
        if topGuide == nil { topGuide = stage.bridge(74,149,1768,44) }
        for row in rows { add(row,feed:data,selected:previous) }
        scroll()
        switchingShelf = false
        focus(selected?.card)
    }

    private func addLower(_ data: Tonight,more: [WatchShelf]) {
        below = more
        let rows = data.shelves(more:more,hidden:HiddenFromWatch.list(library.account))
        guard !shelves.isEmpty else {
            if !rows.isEmpty { apply(data,more:more) }
            return
        }
        // Never reorder the row under the remote, even if a late result
        // promotes its focused card into a different section. Keep every
        // visited row intact and append only titles that haven't appeared.
        let kept = active + 1
        let showing = Set(shelves.prefix(kept).flatMap { $0.cards.map(\.item.showID) })
        let remainder = rows.compactMap { row -> WatchShelf? in
            let items = row.items.filter { !showing.contains($0.showID) }
            guard !items.isEmpty else { return nil }
            return WatchShelf(name:row.name,subtitle:row.subtitle,items:items)
        }
        if shelves.dropFirst(kept).map({ $0.cards.map(\.item.id) }) == remainder.map({ $0.items.map(\.id) }) { return }
        for shelf in shelves.dropFirst(kept) { shelf.removeFromSuperview() }
        shelves = Array(shelves.prefix(kept))
        for row in remainder { add(row,feed:data,selected:nil) }
        scroll()
    }

    private func add(_ row: WatchShelf,feed: Tonight,selected: String?) {
        guard !row.items.isEmpty else { return }
        let lane = WatchLane(row,home:feed,gallery:gallery,selected:selected)
        lane.reduced = Preferences.forViewer(library.account).reducedMotion
        lane.onMove = { [weak self] shelf in
            guard let self,let i = shelves.firstIndex(where:{ $0 === shelf }) else { return }
            if active != i { active = i }
            actions(shelf)
        }
        lane.perform = { [weak self] title,secondary in
            if secondary { self?.open(title) }
            else { self?.activate(title) }
        }
        let y = (shelves.last?.frame.maxY ?? -28) + 32
        stream.place(lane,0,y,1920,lane.inset+745)
        shelves.append(lane)
        actions(lane)
    }

    private func scroll() {
        guard let current = selected,let bottom = shelves.last else { return }
        stream.contentSize = CGSize(width:1920,height:bottom.frame.minY+925)
        stream.contentOffset = CGPoint(x:0,y:max(0,current.frame.minY-4))
        for (i,lane) in shelves.enumerated() { lane.preload(abs(active-i)<=1) }
        topGuide?.isEnabled = active > 0
        if active > 0 {
            let targets = shelves[active-1].actions.subviews.compactMap { $0 as? Command }
            topGuide?.preferredFocusEnvironments = Array(targets.filter(\.isEnabled).prefix(1))
        }
    }

    private func actions(_ lane: WatchLane) {
        let details = lane.actions
        details.subviews.forEach { $0.removeFromSuperview() }
        let title = lane.title
        var x: CGFloat = 0
        func add(_ text: String,_ id: String,_ action: @escaping (Home) -> Void) {
            let identifier = lane.name.isEmpty || id == "Undo hide" ? id : title.id + "." + id
            let key = Command(text,identifier,.quiet,size:29) { [weak self] in if let self { action(self) } }
            details.place(key,x,0,key.idealWidth,72)
            x += key.idealWidth+4
        }
        add(title.series ? "About the series" : (title.episode ? "About the episode" : "About the film"),"About") { $0.open(title) }
        if title.episode { add("All episodes","All episodes") { $0.episodes(title) } }
        if title.episode || (title.series && (title.RecursiveItemCount ?? 0)>1) {
            add("Shuffle episodes","Shuffle episodes") { $0.episodes(title,entry:.shuffle) }
        }
        if title.start > 0 { add("Start over","Start over") { $0.activate(title,restart:true) } }
        add("Hide from Watch","Hide") { $0.hide(title) }
        if let undo, shelves.indices.contains(undoRow), shelves[undoRow] === lane { add("Undo hide","Undo hide") { $0.restore(undo) } }
        if lane.name.isEmpty { add(stale ? "Out of date · Refresh" : "Refresh","Refresh") { $0.refresh() } }
    }

    private func hide(_ item: Title) {
        guard let feed else { return }
        HiddenFromWatch.hide(item.showID,for:library.account)
        undo = item
        undoRow = active
        apply(feed,more:below)
    }

    private func restore(_ item: Title) {
        guard let feed else { return }
        HiddenFromWatch.show(item.showID,for:library.account)
        undo = nil
        apply(feed,more:below,restore:item.showID)
    }

    private func restoreAll() {
        HiddenFromWatch.restore(library.account)
        undo = nil
        if let feed { apply(feed,more:below) }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        guard !switchingShelf,let next = context.nextFocusedView,
              let i = shelves.firstIndex(where:{ next.isDescendant(of:$0) }) else { return }
        let was = context.previouslyFocusedView.flatMap { view in shelves.firstIndex { view.isDescendant(of:$0) } }
        active = i
        if was != i {
            if navigation?.reduceMotion == true { scroll() }
            else {
                coordinator.addCoordinatedAnimations({ [weak self] in self?.scroll() },completion:nil)
            }
        }
    }

    override func playPause() -> Bool {
        guard let key = selected?.card,key.isFocused else { return false }
        activate(key.item,playSeries:true)
        return true
    }

    private func activate(_ item: Title, restart: Bool = false, playSeries: Bool = false) {
        guard item.play || (playSeries && item.series) else { open(item); return }
        let player = Player(item, at: restart ? 0 : nil, library: library, gallery: gallery)
        player.onReturn = { [weak self] in self?.refresh() }
        show(player)
    }

    private func open(_ item: Title) {
        guard opening == nil, current else { return }
        opening = Task { [weak self, library] in
            guard let self else { return }
            defer { opening = nil }
            do {
                let result = try await library.title(item.id)
                guard !Task.isCancelled, current else { return }
                self.details(result)
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? Failure) == .expired { navigation?.expired(); return }
                if current { alert(error) }
            }
        }
    }

    override var first: UIView? { selected?.card ?? preferred }

    override func update(_ changed: Title) {
        undo = nil
        refresh()
    }
}
