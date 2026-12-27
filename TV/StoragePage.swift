#if FOYER_HOUSEHOLD
import UIKit

@MainActor
final class StoragePage: Screen {
    let service:House.Service
    var changed:(() -> Void)?
    private let list = HouseList()
    private let info = Plane()
    private let note = UILabel()
    private let free = UILabel()
    private let bar = Plane()
    private let close = Command("Back","Back to downloads",.pill)
    private let local = Command("On server","On server",.pill)
    private let remote = Command("Archive","Archive",.pill)
    private let reload = Command("Refresh","Refresh storage",.pill)
    private var last:String?

    init(service:House.Service) {
        self.service = service
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool:true),0,0,1920,1080)
        stage.line("Server storage",80,76,860,92,72,weight:.bold,title:true)
        stage.place(free,1108,89,727,53)
        free.font = Ink.font(32,.semibold)
        free.textColor = Ink.chalk
        free.adjustsFontSizeToFitWidth = true
        free.minimumScaleFactor = 0.86
        let track = stage.place(Plane(),1110,148,720,10)
        track.backgroundColor = Ink.chalk.withAlphaComponent(0.16)
        track.round(5)
        track.place(bar,0,0,0,10)
        bar.backgroundColor = Ink.cool
        bar.round(5)
        var x:CGFloat = 80
        for button in [close,local,remote,reload] {
            stage.place(button,x,207,button.idealWidth,74)
            x += button.idealWidth+17
        }
        local.current = true
        close.activate = { [weak self] in _ = self?.back() }
        local.activate = { [weak self] in self?.selectArchive(false) }
        remote.activate = { [weak self] in self?.selectArchive(true) }
        reload.activate = { [weak self] in self?.load() }
        stage.place(note,80,302,1720,57)
        note.font = Ink.font(30,.medium)
        note.textColor = Ink.muted
        stage.place(list,68,375,976,640)
        stage.place(info,1110,382,730,622)
        preferred = close
        load()
    }

    private func selectArchive(_ value:Bool) {
        if remote.current != value {
            remote.current = value
            local.current = !value
            last = nil
            list.reset()
            info.subviews.forEach { $0.removeFromSuperview() }
        }
        load()
    }

    private func load() {
        job?.cancel()
        let cloud = remote.current
        note.text = cloud ? "Checking the archive…" : "Checking space…"
        job = Task { [weak self,service] in
            do {
                if cloud {
                    let archive = try await service.archive()
                    guard let self, !Task.isCancelled else { return }
                    showArchive(archive)
                } else {
                    let storage = try await service.storage()
                    guard let self, !Task.isCancelled else { return }
                    showFiles(storage)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if list.keys.contains(where:\.isFocused) { focus(reload) }
                list.reset()
                info.subviews.forEach { $0.removeFromSuperview() }
                free.text = nil
                bar.frame.size.width = 0
                note.text = HouseIssue.message(error)
            }
        }
    }

    private func replace<T:Identifiable>(_ entries:[T], row:(T,Int)->Void) where T.ID == String {
        let focused = list.keys.firstIndex { $0.isFocused || $0 === preferred }
        let target = entries.firstIndex { $0.id == last } ?? min(focused ?? 0,max(0,entries.count-1))
        list.reset()
        info.subviews.forEach { $0.removeFromSuperview() }
        for (index,item) in entries.enumerated() { row(item,index) }
        if !entries.isEmpty { list.keys[target].entered?() }
        if focused != nil {
            preferred = entries.isEmpty ? close : list.keys[target]
            if navigation?.topViewController === self { focus(preferred) }
        }
    }

    private func showFiles(_ storage:House.Storage) {
        free.text = storage.capacity
        bar.frame.size.width = 720 * min(1,max(0,storage.used_bytes / max(1,storage.total_bytes)))
        let groups = storage.groups
        note.text = groups.isEmpty ? "No titles on the server" : "Series totals include their seasons."
        replace(groups) { entry,index in
            let item = entry.item
            let label = item.parent == nil ? item.name : House.line(item.name,item.scope)
            list.row(label,"Stored \(index)",item.status,enter:{ [weak self] in
                self?.describe(item.id,name:item.title,line:House.line(item.year.map(String.init),entry.detail,item.size),
                               text:item.availability,gain:item.removable ? item.gain : nil)
            }) { [weak self] in
                guard let self else { return }
                let page = ManageFiles(service:service,root:entry)
                page.changed = { [weak self] in self?.updated() }
                show(page)
            }
        }
    }

    private func showArchive(_ archive:House.Archive) {
        let entries = archive.entries
        note.text = entries.isEmpty ? "No archived titles or active transfers" : "Archived titles and transfers"
        replace(entries) { item,index in
            list.row(item.name,"Archive \(index)",item.subtitle,enter:{ [weak self] in
                self?.describe(item.id,name:item.title,line:House.line(item.scope,item.destination,item.size),
                               text:item.explanation(archive.providers),gain:nil)
            }) { [weak self] in
                guard let self else { return }
                let page = ServerReview(service:service,review:.restore(item,archive.providers))
                page.changed = { [weak self] in self?.updated() }
                show(page)
            }
        }
    }

    private func updated() { load(); changed?() }

    private func describe(_ id:String,name:String,line:String,text:String,gain:String?) {
        last = id
        info.subviews.forEach { $0.removeFromSuperview() }
        let title = info.fitted(name,0,6,716,56,weight:.bold,title:true)
        let meta = info.fitted(line,0,title.frame.maxY+15,714,32,lines:2,color:Ink.muted)
        let note = info.fitted(text,0,meta.frame.maxY+38,687,33,lines:5)
        if let gain {
            info.fitted(gain + " can be freed",0,note.frame.maxY+25,714,32,weight:.semibold,color:Ink.cool)
        }
    }
}

final class ManageFiles:Screen {
    let service:House.Service
    var changed:(() -> Void)?
    private let libraryID:String?
    private var root:House.Storage.Group?
    private let list = HouseList()
    private let summary = Plane()
    private let close = Command("Back","Back from storage options",.pill)
    private let retry = Command("Refresh","Refresh storage options",.pill)
    private lazy var route = stage.bridge(76,166,1754,25)
    private var seasonID:String?

    private func guide() {
        let focused = preferred?.isDescendant(of:list) == true
        route.preferredFocusEnvironments = focused ? [close] : list.keys.first.map { [$0] } ?? []
    }

    override func didUpdateFocus(in context:UIFocusUpdateContext,with coordinator:UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in:context,with:coordinator)
        guide()
    }
    private var selectedFile:House.File? {
        guard let seasonID else { return root?.item }
        return root?.seasons.first(where:{ $0.id == seasonID })
    }

    init(service:House.Service,root:House.Storage.Group) {
        self.service = service
        self.root = root
        self.libraryID = nil
        super.init()
    }

    init(service:House.Service,item:String) {
        self.service = service
        self.libraryID = item
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(),0,0,1920,1080)
        stage.place(close,80,85,close.idealWidth,71)
        stage.place(retry,close.frame.maxX+18,85,retry.idealWidth,71)
        close.activate = { [weak self] in _ = self?.back() }
        retry.activate = { [weak self] in self?.load() }
        stage.place(summary,80,225,746,766)
        stage.place(list,908,204,928,802)
        preferred = close
        if let root { display(root) }
        else { load() }
    }

    override var interceptBack:Bool { seasonID != nil }

    override func back() -> Bool {
        guard let seasonID, let root else { return super.back() }
        self.seasonID = nil
        display(root)
        focus(list.keys.first(where: { $0.accessibilityIdentifier == "Manage " + seasonID }) ?? close)
        return true
    }

    private func load() {
        job?.cancel()
        let id = root?.id
        if list.keys.contains(where:\.isFocused) { focus(close) }
        preferred = close
        list.reset()
        guide()
        message("Checking the server…")
        job = Task { [weak self,service,libraryID] in
            do {
                let latest:House.Storage.Group?
                if let libraryID { latest = try await service.group(for:libraryID) }
                else { latest = try await service.storage().groups.first(where:{ $0.id == id }) }
                guard let self, !Task.isCancelled else { return }
                guard let latest, id == nil || latest.id == id else {
                    seasonID = nil
                    updateBackKey()
                    message("This title is no longer on the server.")
                    return
                }
                root = latest
                if selectedFile == nil { seasonID = nil }
                display(latest)
            } catch {
                guard !Task.isCancelled, let self else { return }
                seasonID = nil
                updateBackKey()
                message(HouseIssue.message(error))
            }
        }
    }

    private func message(_ text:String) {
        summary.subviews.forEach { $0.removeFromSuperview() }
        summary.fitted(text,0,0,715,43,lines:6,weight:.semibold)
    }

    private func display(_ group:House.Storage.Group) {
        guard let file = selectedFile else { return }
        defer { guide() }
        updateBackKey()
        summary.subviews.forEach { $0.removeFromSuperview() }
        list.reset()
        let title = summary.fitted(file.name,0,2,730,65,lines:3,weight:.bold,title:true)
        let line = summary.fitted(House.line(file.scope,file.status),0,title.frame.maxY+20,730,32,lines:2,color:Ink.cool)
        let info = summary.fitted(file.availability,0,line.frame.maxY+39,704,34,lines:6)
        if file.removable {
            summary.fitted(file.gain + " can be freed",0,info.frame.maxY+24,710,31,color:Ink.muted)
        }
        if file.wholeTitle, let pinned = file.pinned {
            list.row(pinned ? "Unpin" : "Pin on server","Pin title",pinned ? "Pinned" : nil) { [weak self] in
                self?.present(.pin(file,!pinned))
            }
        }
        if seasonID == nil {
            for season in group.seasons {
                list.row(season.scope,"Manage " + season.id,season.size) { [weak self] in
                    guard let self else { return }
                    seasonID = season.id
                    display(group)
                    focus(close)
                }
            }
        }
        let scope = file.kind == "series" ? "whole series" : file.kind == "season" ? file.scope : nil
        if file.archiveEligible {
            list.row("Archive" + (scope.map { " " + $0 } ?? "…"),"Archive item",file.gain) { [weak self] in
                self?.present(.archive(file))
            }
        }
        if file.removable {
            let text = scope.map { "Remove " + $0 + " from server" } ?? "Remove from server"
            list.row(text,"Remove item",nil) { [weak self] in self?.present(.remove(file)) }
        }
    }

    private func present(_ review:House.Review) {
        let screen = ServerReview(service:service,review:review)
        screen.changed = { [weak self,changed] in changed?(); self?.load() }
        show(screen)
    }
}

/// A preview comes from the current viewer's server. Only a second, explicit
/// choice submits the short-lived token. The safe action always has first focus.
final class ServerReview: Screen {
    let service: House.Service
    let review: House.Review
    var changed: (() -> Void)?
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
        content.line("Checking the files…",0,70,1520,77,52)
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
                Task { [weak self,service,changed] in
                    let result:String
                    do { result = try await service.perform(action) }
                    catch { result = HouseIssue.message(error) }
                    self?.status(result)
                    changed?()
                }
            }
        }
    }

    private func status(_ text:String) {
        content.subviews.forEach { $0.removeFromSuperview() }
        content.fitted(text,0,228,1630,57,lines:4,weight:.bold,title:true)
        close.name.text = "Back"
        close.accessibilityLabel = close.name.text
    }
}
#endif
