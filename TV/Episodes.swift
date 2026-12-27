import UIKit

@MainActor
final class Episodes: Screen, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    let library: Library
    #if FOYER_HOUSEHOLD
    var showID:String { series.showID }
    override func serverChanged() {
        requested = chosen?.id
        load()
    }

    private func options() {
        let favorite = series.UserData?.IsFavorite == true ? "Remove from favorites" : "Add to favorites"
        show(ManageFiles(series,library:library,gallery:gallery,personal:[
            (favorite,"Favorite",{ [weak self] in self?.favoriteSeries() })
        ]))
    }

    #endif

    private var updatingFavorite = false

    private func seriesAction() -> Command {
        #if FOYER_HOUSEHOLD
        if library.account.server.hasHousehold {
            return Command("Options","Title options",.pill,size:28) { [weak self] in self?.options() }
        }
        #endif
        let favorite = series.UserData?.IsFavorite == true
        let button = Command(favorite ? "Unfavorite" : "Favorite","Title options",.pill,size:28) { [weak self] in
            self?.favoriteSeries()
        }
        button.accessibilityLabel = favorite ? "Remove from favorites" : "Add to favorites"
        return button
    }

    private func favoriteSeries() {
        guard !updatingFavorite else { return }
        updatingFavorite = true
        let title = series
        Task { [weak self,library] in
            defer { self?.updatingFavorite = false }
            do {
                let fresh = try await library.favorite(title,value:title.UserData?.IsFavorite != true)
                guard let self, series.id == fresh.id else { return }
                series = fresh
                (navigation?.viewControllers.first(where:{ $0 is Sections }) as? Sections)?.update(fresh)
                showSide()
                focus(side.subviews.first { $0.accessibilityIdentifier == "Title options" })
            } catch { self?.alert(error) }
        }
    }
    let gallery: Gallery
    private var series: Title
    private var guide: EpisodeGuide?
    private var requested: String?
    private var position = 0
    private var entry: Entry
    private var reloadWhenVisible = false
    private let side = Plane()
    private let list = Plane()
    private let heading = UILabel()
    private let count = UILabel()
    private var seasons = [Command]()
    private var shuffle: Command?
    private var go: Command?
    private var choices: Deal?
    private var lastControl: UIView?
    private lazy var crossing = stage.bridge(661,64,78,950)
    private lazy var flow = UICollectionViewFlowLayout()
    private lazy var grid = UICollectionView(frame:.zero,collectionViewLayout:flow)
    private var loadingDetail: Task<Void,Never>?

    enum Entry { case browse, shuffle }
    init(_ item: Title, library: Library, gallery: Gallery, entry: Entry = .browse) {
        self.series = item
        self.requested = item.episode ? item.id : nil
        self.library = library
        self.gallery = gallery
        self.entry = entry
        super.init()
    }

    override var interceptBack: Bool { true }
    private var chosen: Title? {
        guard let guide,guide.episodes.indices.contains(position) else { return nil }
        return guide.episodes[position]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(),0,0,1920,1080)
        let rule = stage.place(UIView(),704,0,2,1080)
        rule.backgroundColor = Ink.warm.withAlphaComponent(0.31)
        stage.place(side,78,72,568,940)
        stage.place(list,753,54,1090,966)
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        flow.scrollDirection = .vertical
        grid.contentInsetAdjustmentBehavior = .never
        grid.backgroundColor = .clear
        grid.showsVerticalScrollIndicator = false
        grid.remembersLastFocusedIndexPath = false
        grid.dataSource = self
        grid.delegate = self
        grid.accessibilityIdentifier = "Episodes"
        grid.register(EpisodeCell.self,forCellWithReuseIdentifier:EpisodeCell.reuse)
        heading.textColor = Ink.chalk
        heading.font = Ink.font(39,.bold)
        count.textAlignment = .right
        count.textColor = Ink.muted
        count.font = Ink.font(30,.medium)
        count.accessibilityIdentifier = "Episode position"
        load()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if reloadWhenVisible { reloadWhenVisible = false; load() }
    }

    private func load() {
        job?.cancel()
        if guide == nil {
            showSide()
            list.subviews.forEach { $0.removeFromSuperview() }
            heading.text = "Episodes"
            list.place(heading,31,0,752,62)
            list.activity("Loading episodes",993,4)
            for i in 0..<7 { list.placeholder(24,78 + CGFloat(i)*126,1030,108) }
        }
        let id = series.showID
        job = Task { [weak self,library,series] in
            do {
                async let run = library.guide(id)
                let title = series.series ? series : try await library.title(id)
                guard title.series else { throw Failure.missing }
                let loaded = try await run
                guard !Task.isCancelled, let self else { return }
                let returning = preferred?.accessibilityIdentifier
                self.series = title
                guide = loaded
                position = loaded.position(requested) ?? loaded.position(loaded.following?.id) ?? 0
                requested = nil
                showSide()
                if loaded.episodes.isEmpty {
                    message("No episodes here yet",note:"Check this series in Jellyfin, then try again.")
                    return
                }
                list.subviews.forEach { $0.removeFromSuperview() }
                list.place(heading,31,0,752,62)
                list.place(count,778,4,270,58)
                list.place(grid,0,69,1090,898)
                grid.reloadData()
                land(position)
                if let returning, let control = side.subviews.first(where:{ $0.accessibilityIdentifier == returning }) {
                    focus(control)
                }
                let action = entry
                entry = .browse
                if action == .shuffle { deal() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if error as? Failure == .expired { navigation?.expired(); return }
                if guide == nil { message("Can’t load episodes",note:Failure.message(error)) }
                else { alert(error) }
            }
        }
    }

    private func message(_ text: String, note: String? = nil) {
        list.subviews.forEach { $0.removeFromSuperview() }
        list.fitted(text,46,242,956,73,weight:.bold,title:true)
        if let note {
            list.fitted(note,49,421,895,36,lines:4,color:Ink.muted)
            let retry = Command("Try again","Try again",.pill) { [weak self] in self?.load() }
            list.place(retry,49,658,retry.idealWidth,74)
            focus(retry)
        }
        let back = Command("Back","Back",.pill) { [weak self] in _ = self?.back() }
        list.place(back,note == nil ? 49 : 280,658,back.idealWidth,74)
        if note == nil { focus(back) }
    }

    private func showSide() {
        side.subviews.forEach { $0.removeFromSuperview() }
        seasons.removeAll()
        go = nil
        shuffle = nil
        lastControl = nil
        var y: CGFloat = 88
        if let hero = series.landscape ?? series.poster {
            let picture = side.place(Picture(),0,5,565,258)
            picture.round(12)
            picture.display(hero,in:gallery,width:1040)
            y = 282
        }
        let title = side.fitted(series.headline,-1,y,568,series.headline.count > 23 ? 63 : 76,weight:.bold,title:true)
        y = title.frame.maxY+7
        var summary: [String] = []
        if series.UserData?.IsFavorite == true { summary.append("♥  Favorite") }
        if let year = series.ProductionYear { summary.append(String(year)) }
        if let guide {
            if guide.seasons.count > 1 { summary.append("\(guide.seasons.count) seasons") }
            summary.append(guide.episodes.count == 1 ? "One episode" : "\(guide.episodes.count) episodes")
        }
        if !summary.isEmpty {
            side.line(summary.joined(separator:"   "),0,y,568,48,30,weight:.semibold)
            y += 52
        }
        let people = series.cast.filter { $0.Id?.isServiceID == true }
        let many = (guide?.seasons.count ?? 0) > 1
        let controlsY: CGFloat = many ? 701 : 815
        var wide:CGFloat = 565
        if guide != nil, series.series {
            let key = seriesAction()
            wide -= key.idealWidth + 18
            side.place(key,wide+18,controlsY-85,key.idealWidth,68)
        }
        let infoY = controlsY - (people.isEmpty && wide == 565 ? 12 : 89)
        if series.series, !series.descriptionLine.isEmpty {
            let height = max(0,infoY-y-12)
            let lines = max(1,min(6,Int(height/37)))
            let story = side.fitted(series.descriptionLine,0,y,565,30,lines:lines)
            story.frame.size.height = min(height,story.frame.height)
        }
        guard let guide, !guide.episodes.isEmpty else { return }
        if !people.isEmpty {
            let cast = Command("Cast & crew","Series cast",.row,detail:wide == 565 ? people.first?.Name : nil,size:29) { [weak self] in
                guard let self else { return }
                let detail = Feature(series,library:library,gallery:gallery)
                detail.startWithCast = true
                show(detail)
            }
            side.place(cast,0,controlsY-85,wide,68)
        }
        var x: CGFloat = 0
        if guide.canShuffle {
            let key = Command("Shuffle episodes","Shuffle episodes",.pill,size:30) { [weak self] in self?.deal() }
            var configuration = UIImage.SymbolConfiguration(pointSize:25,weight:.semibold)
            configuration = configuration.applying(UIImage.SymbolConfiguration(scale:.medium))
            key.name.text = "    Shuffle episodes"
            let symbol = UIImageView(image:UIImage(systemName:"shuffle",withConfiguration:configuration))
            symbol.contentMode = .scaleAspectFit
            key.place(symbol,22,17,30,34)
            side.place(key,0,controlsY,321,70)
            shuffle = key
            x = 333
        }
        if let target = guide.following,guide.episodes.count > 1 {
            let label = target.number.isEmpty ? "Up next" : "Go to " + target.number
            let key = Command(label,"Next in order",.pill,size:28) { [weak self] in
                if let i = guide.position(target.id) { self?.land(i) }
            }
            key.name.adjustsFontSizeToFitWidth = true
            key.name.minimumScaleFactor = 0.81
            side.place(key,x,controlsY,x == 0 ? min(key.idealWidth,565) : 565-x,70)
            go = key
        }
        if !many { return }
        let menu = side.place(UIScrollView(),0,789,566,155)
        menu.showsVerticalScrollIndicator = false
        menu.contentSize = CGSize(width:566,height:CGFloat((guide.seasons.count+1)/2)*78)
        for (i,season) in guide.seasons.enumerated() {
            let key = Command(season.name,"Season \(i+1)",.row,detail:String(season.count),size:28)
            key.name.adjustsFontSizeToFitWidth = true
            key.name.minimumScaleFactor = 0.77
            menu.place(key,CGFloat(i%2)*287,CGFloat(i/2)*78,277,66)
            key.activate = { [weak self] in self?.land(guide.jump(season)) }
            key.entered = { [weak self,weak menu,weak key] in
                guard let self, let key else { return }
                menu?.scrollRectToVisible(key.frame,animated:navigation?.reduceMotion != true)
                if chosen?.ParentIndexNumber != season.number { move(guide.jump(season),with:nil) }
            }
            seasons.append(key)
        }
    }

    private func cell(_ i: Int) -> EpisodeCell? {
        grid.cellForItem(at:IndexPath(item:i,section:0)) as? EpisodeCell
    }

    private func land(_ index: Int) {
        guard let guide,guide.episodes.indices.contains(index) else { return }
        move(index,with:nil)
        focus(cell(position)?.primary ?? grid)
    }

    private func move(_ row: Int, with animator: UIFocusAnimationCoordinator?) {
        guard let guide,guide.episodes.indices.contains(row) else { return }
        let old = position
        if row != old { loadingDetail?.cancel() }
        position = row
        let episode = guide.episodes[row]
        let season = guide.seasons.first { $0.number == episode.ParentIndexNumber }
        heading.text = guide.seasons.count > 1 ? season?.name : "Episodes"
        count.text = "\(row+1) of \(guide.episodes.count)"
        for (i,key) in seasons.enumerated() {
            key.current = guide.seasons[i].number == episode.ParentIndexNumber
        }
        let target = CGFloat(min(max(0, guide.episodes.count-7), max(0,row-3))) * EpisodeCell.brief
        let change = { [self] in
            if row != old { cell(old)?.setExpanded(false) }
            cell(row)?.setExpanded(true)
            flow.invalidateLayout()
            grid.layoutIfNeeded()
            grid.contentOffset = CGPoint(x:0,y:target)
            grid.layoutIfNeeded()
        }
        if let animator,navigation?.reduceMotion != true {
            animator.addCoordinatedAnimations(change,completion:nil)
        } else { UIView.performWithoutAnimation(change) }
        crossing.preferredFocusEnvironments = [lastControl ?? shuffle ?? go ?? side]
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        guide?.episodes.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt path: IndexPath) -> CGSize {
        CGSize(width:1090,height:path.item == position ? EpisodeCell.full : EpisodeCell.brief)
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let row = grid.dequeueReusableCell(withReuseIdentifier:EpisodeCell.reuse,for:path) as! EpisodeCell
        if let guide {
            let item = guide.episodes[path.item]
            row.display(item,gallery:gallery,expanded:path.item == position,following:guide.following?.id == item.id)
            row.moved = { [weak self] item,coordinator in
                guard let self, let index = self.guide?.position(item.id),index != position else { return }
                move(index,with:coordinator)
            }
            row.launch = { [weak self] item,information in
                if information { self?.about(item) } else { self?.play(item) }
            }
        }
        return row
    }

    func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        chosen == nil ? nil : IndexPath(item:position,section:0)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        guard choices == nil,let next = context.nextFocusedView else { return }
        if next.isDescendant(of:side) {
            lastControl = next
            crossing.preferredFocusEnvironments = [cell(position)?.primary ?? grid]
        } else if next.isDescendant(of:list) {
            crossing.preferredFocusEnvironments = [lastControl ?? shuffle ?? go ?? side]
        }
    }

    override func back() -> Bool {
        if choices != nil { closeDeal(); return true }
        if guide?.episodes.isEmpty == false, preferred?.isDescendant(of:side) == true { land(position); return true }
        job?.cancel()
        loadingDetail?.cancel()
        return super.back()
    }

    override func playPause() -> Bool {
        if let offer = choices { offer.accept(); return true }
        guard let chosen,chosen.play else { return false }
        play(chosen)
        return true
    }

    private func about(_ episode: Title) {
        loadingDetail?.cancel()
        loadingDetail = Task { [weak self,library] in
            do {
                let fresh = try await library.title(episode.id)
                guard !Task.isCancelled,let self,navigation?.topViewController === self,chosen?.id == fresh.id else { return }
                let detail = Feature(fresh,library:library,gallery:gallery)
                detail.order = guide
                detail.onChange = { [weak self] item in
                    self?.requested = item.id
                    self?.reloadWhenVisible = true
                    (self?.navigation?.viewControllers.first as? Sections)?.update(item)
                }
                show(detail)
            } catch { if !Task.isCancelled { self?.alert(error) } }
        }
    }

    private func play(_ item: Title, queue: [Title]? = nil) {
        guard let guide,navigation?.topViewController === self else { return }
        loadingDetail?.cancel()
        let player = Player(item,at:nil,library:library,gallery:gallery)
        player.order = EpisodeOrder(guide:guide,queue:queue)
        player.onReturn = { [weak self,weak player] in
            guard let self else { return }
            requested = player?.returnEpisodeID
            (navigation?.viewControllers.first as? Sections)?.update(item)
            load()
        }
        show(player)
    }

    private func deal() {
        guard choices == nil,let guide,guide.canShuffle else { return }
        loadingDetail?.cancel()
        let sheet = Deal(guide,gallery:gallery)
        choices = sheet
        list.isHidden = true
        side.isUserInteractionEnabled = false
        crossing.isEnabled = false
        sheet.play = { [weak self] queue in
            guard let self,let first = queue.first else { return }
            closeDeal()
            play(first,queue:queue)
        }
        sheet.returnToPlay = { [weak self,weak sheet] in self?.focus(sheet?.start) }
        sheet.cancel = { [weak self] in self?.closeDeal() }
        stage.place(sheet,754,51,1092,970)
        focus(sheet.start)
    }

    private func closeDeal() {
        choices?.removeFromSuperview()
        choices = nil
        list.isHidden = false
        side.isUserInteractionEnabled = true
        crossing.isEnabled = true
        focus(shuffle ?? cell(position)?.primary ?? grid)
    }
}
