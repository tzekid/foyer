#if FOYER_HOUSEHOLD
import UIKit

/// Personal actions appear immediately. Resolve the server's own storage
/// scope with this viewer's credentials before offering shared changes.
final class ManageFiles:Screen {
    let service:House.Service
    let libraryID:String?
    private let titleInfo:Title?
    private let gallery:Gallery?
    private let personal:[(String,String,() -> Void)]
    private var root:House.Storage.Group?
    private var seasonID:String?
    private var problem:String?
    private var checking = false
    private var working = false
    private let list = HouseList()
    private let summary = Plane()
    private var selectedFile:House.File? {
        guard let seasonID else { return root?.item }
        return root?.seasons.first(where:{ $0.id == seasonID })
    }

    init(service:House.Service,root:House.Storage.Group? = nil,item:String? = nil) {
        self.service = service
        self.root = root
        libraryID = item
        titleInfo = nil
        gallery = nil
        personal = []
        super.init()
    }

    init(_ title:Title,library:Library,gallery:Gallery,personal:[(String,String,() -> Void)]) {
        self.service = library.household
        titleInfo = title
        self.gallery = gallery
        self.personal = personal
        libraryID = title.series || title.Type == "Movie" ? title.id : nil
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let titleInfo, let gallery { stage.titleArtwork(titleInfo,in:gallery) }
        else { stage.place(Tint.room(cool:true),0,0,1920,1080) }
        stage.place(Plane(),0,0,1920,1080).backgroundColor = UIColor(white:0,alpha:0.31)
        stage.place(Plane(),1010,0,910,1080).backgroundColor = UIColor(red:0.02,green:0.05,blue:0.07,alpha:0.86)
        stage.place(summary,80,0,850,985)
        stage.place(list,1058,85,800,910)
        load()
    }

    override var interceptBack:Bool { seasonID != nil }
    override func back() -> Bool {
        guard let season = seasonID else { return super.back() }
        seasonID = nil
        display(focusing:"Manage " + season)
        return true
    }

    override func serverChanged() { load() }

    private func load() {
        job?.cancel()
        let rootID = root?.id
        guard libraryID != nil || rootID != nil else { display(); return }
        checking = true
        problem = nil
        display()
        job = Task { [weak self,service,libraryID,titleInfo] in
            do {
                let latest:House.Storage.Group
                if let libraryID {
                    latest = try await service.group(for:libraryID)
                    if let titleInfo, latest.item.kind != (titleInfo.series ? "series" : "movie") {
                        throw HouseIssue.changed
                    }
                } else {
                    guard let entry = try await service.storage().groups.first(where:{ $0.id == rootID }) else {
                        throw HouseIssue.changed
                    }
                    latest = entry
                }
                let pending = await service.changing
                guard !Task.isCancelled, let self else { return }
                root = latest
                working = pending
                if selectedFile == nil { seasonID = nil }
            } catch {
                guard !Task.isCancelled, let self else { return }
                root = nil
                seasonID = nil
                if !personal.isEmpty, let reason = error as? HouseIssue,
                   reason == .denied || reason == .notManaged {
                    problem = nil
                } else { problem = HouseIssue.message(error) }
            }
            self?.checking = false
            self?.display()
        }
    }

    private func display(focusing wanted:String? = nil) {
        updateBackKey()
        let previous = wanted ?? list.keys.first(where:\.isFocused)?.accessibilityIdentifier ?? preferred?.accessibilityIdentifier
        let file = selectedFile
        summary.subviews.forEach { $0.removeFromSuperview() }
        list.reset()
        let name = titleInfo?.headline ?? file?.name ?? "Server files"
        let heading = summary.fitted(name,0,0,833,85,lines:3,weight:.bold,title:true)
        let scope = seasonID == nil ? root?.detail : file?.scope
        let meta = House.line(titleInfo?.line,file.map { House.line(scope,$0.status) })
        let line = summary.fitted(meta,0,heading.frame.maxY+16,828,31,lines:2,weight:.medium,color:Ink.cool)
        let message = problem ?? file?.availability ?? titleInfo?.descriptionLine ?? ""
        let note = summary.fitted(message,0,line.frame.maxY+24,798,33,lines:6)
        summary.frame.origin.y = max(90,900-note.frame.maxY)
        if seasonID == nil {
            for (text,id,action) in personal {
                list.row(text,id,nil) { [weak self] in
                    guard self?.back() == true else { return }
                    action()
                }
            }
        }
        if checking { list.heading("Checking server files…") }
        else if problem != nil {
            list.row("Refresh","Refresh storage options",nil) { [weak self] in self?.load() }
        } else if working {
            list.heading("Waiting for the server…")
        } else if let file {
            serverActions(file)
        }
        if list.keys.isEmpty {
            list.row("Back","Back from storage options",nil) { [weak self] in _ = self?.back() }
        }
        let target = list.keys.first(where:{ $0.accessibilityIdentifier == previous }) ?? list.keys.first
        preferred = target
        if navigation?.topViewController === self { focus(target) }
    }

    private func serverActions(_ file:House.File) {
        list.heading(House.line(seasonID == nil ? "On this server" : file.scope,file.size))
        if seasonID == nil, let seasons = root?.seasons {
            for season in seasons {
                list.row(season.scope,"Manage " + season.id,season.retry == true ? "Review removal" : season.size) { [weak self] in
                    self?.seasonID = season.id
                    self?.display()
                }
            }
        }
        if file.wholeTitle, let pinned = file.pinned {
            list.row(pinned ? "Unpin" : "Pin on server","Pin title",pinned ? "Pinned" : nil) { [weak self] in
                self?.present(.pin(file,!pinned))
            }
        }
        let scope = file.kind == "series" ? " whole series" : seasonID == nil ? "" : " " + file.scope
        if file.archiveEligible {
            list.row("Archive" + scope + "…","Archive item",nil) { [weak self] in self?.present(.archive(file)) }
        }
        if file.removable {
            let title = file.retry == true ? "Review removal…" : "Remove" + scope + " from server…"
            list.row(title,"Remove item",file.gain) { [weak self] in self?.present(.remove(file)) }
        }
    }

    private func present(_ review:House.Review) {
        let page = ServerReview(service:service,review:review)
        page.titleID = libraryID
        show(page)
    }
}

extension CinemaStack {

    fileprivate func announce(_ title:String, _ text:String) {
        view.viewWithTag(7514)?.removeFromSuperview()
        UIAccessibility.post(notification:.announcement,argument:title + ". " + text)
        if let page = (topViewController as? Sections)?.current as? Transfers {
            page.showReceipt(title,text)
            return
        }
        let card = UIView()
        card.tag = 7514
        card.backgroundColor = UIColor(white:0.06,alpha:0.94)
        card.layer.cornerRadius = 24
        card.accessibilityIdentifier = "Server result"
        let label = UILabel()
        label.numberOfLines = 3
        label.textColor = Ink.chalk
        label.font = Ink.font(30,.semibold)
        label.text = title + "\n" + text
        label.accessibilityIdentifier = "Server result text"
        let size = label.sizeThatFits(CGSize(width:720,height:200))
        // In the file manager, the first available season has focus on
        // the right. Keep the receipt on the opposite side.
        let left = topViewController is ManageFiles
        card.frame = CGRect(x:left ? 80 : view.bounds.width-size.width-156,y:128,
                            width:size.width+80,height:size.height+44)
        card.isUserInteractionEnabled = false
        label.frame = card.bounds.insetBy(dx:40,dy:22)
        card.addSubview(label)
        view.addSubview(card)
        let reduced = reduceMotion
        Task { [weak card] in
            try? await Task.sleep(for:.seconds(6))
            if reduced { card?.removeFromSuperview(); return }
            UIView.animate(withDuration:0.3,animations:{ card?.alpha = 0 }) { _ in card?.removeFromSuperview() }
        }
    }

}
/// A preview comes from the current viewer's server. Only a second, explicit
/// choice submits the short-lived token. The safe action always has first focus.
final class ServerReview: Screen {
    let service: House.Service
    let review: House.Review
    var titleID:String?
    private var didSubmit = false
    private let content = Plane()
    private let close = Command("Back","Keep",.pill)

    init(service:House.Service,review:House.Review) {
        self.service = service
        self.review = review
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(),0,0,1920,1080)
        stage.place(content,100,103,1700,715)
        let subject = content.fitted(review.subject,0,150,1630,43,lines:3,weight:.semibold,color:Ink.cool)
        content.activity("Checking files",0,subject.frame.maxY+35)
        stage.place(close,100,877,454,76)
        preferred = close
        close.activate = { [weak self] in _ = self?.back() }
        job = Task { [weak self,service,review] in
            do {
                let confirmation = try await service.prepare(review)
                guard let self, !Task.isCancelled else { return }
                draw(confirmation)
            } catch {
                if !Task.isCancelled { self?.status(HouseIssue.message(error)) }
            }
        }
    }

    private func draw(_ operation:House.Confirmation) {
        content.subviews.forEach { $0.removeFromSuperview() }
        let title = content.fitted(operation.title,0,0,1590,70,lines:0,weight:.bold,title:true)
        let text = content.fitted(operation.detail,0,title.frame.maxY+19,1630,36,lines:0,color:Ink.muted)
        let details = content.fitted(operation.notes.joined(separator:"\n"),0,text.frame.maxY+31,1580,37,lines:0)
        close.name.text = operation.keep
        close.accessibilityLabel = operation.keep
        guard details.frame.maxY <= content.bounds.height else {
            status("The full review doesn’t fit here. Use Jellyfin to check all affected files.")
            return
        }
        let options = stage.place(Plane(),599,877,1220,76)
        var x:CGFloat = 0
        for action in operation.options {
            let button = Command(action.label,action.irreversible ? "Confirm removal" : action.label,.pill,size:31)
            options.place(button,x,0,button.idealWidth,76)
            x += button.idealWidth+20
            button.activate = { [weak self,weak options] in
                guard let self, !didSubmit else { return }
                didSubmit = true
                focus(close)
                options?.removeFromSuperview()
                status("Waiting for the server. You can go back while it finishes.")
                // Leaving this screen must neither cancel nor repeat an approved change.
                let stack = navigation
                let sender = stack?.viewControllers.dropLast().last as? ManageFiles
                let item = titleID
                let scope = review
                Task { [weak self,weak stack,weak sender,service] in
                    let result:String
                    let success:Bool
                    do { result = try await service.perform(action); success = true }
                    catch { result = HouseIssue.message(error); success = false }
                    guard let stack, stack.access?.household === service else { return }
                    if let self, stack.topViewController === self { status(result) }
                    else { stack.announce(scope.subject,result) }
                    // If the viewer has moved on, remove only routes belonging
                    // to the deleted title. Never truncate a newer stack.
                    if success, case .remove(let file) = scope, file.wholeTitle {
                        let pages = stack.viewControllers.filter { page in
                            if page === sender { return false }
                            guard let item else { return true }
                            if let film = page as? Feature { return film.item.showID != item }
                            if let series = page as? Episodes { return series.showID != item }
                            if let options = page as? ManageFiles { return options.libraryID != item }
                            return true
                        }
                        if pages.count != stack.viewControllers.count, !pages.isEmpty {
                            stack.setViewControllers(pages,animated:false)
                        }
                    }
                    // Also reconcile an ambiguous response. Never repeat a write.
                    for page in stack.viewControllers.compactMap({ $0 as? Screen }) {
                        // A pin only affects file management. Keep the viewer's
                        // search, movie wall and selected episode in place.
                        if case .pin = scope {
                            (page as? Sections)?.downloadsChanged()
                            (page as? ManageFiles)?.serverChanged()
                        } else { page.serverChanged() }
                    }
                }
            }
        }
    }

    private func status(_ text:String) {
        content.subviews.forEach { $0.removeFromSuperview() }
        let subject = content.fitted(review.subject,0,150,1630,43,lines:3,weight:.semibold,color:Ink.cool)
        content.fitted(text,0,subject.frame.maxY+35,1630,57,lines:4,weight:.bold,title:true)
        close.name.text = "Back"
        close.accessibilityLabel = close.name.text
    }
}
#endif
