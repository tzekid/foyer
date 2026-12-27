#if FOYER_HOUSEHOLD
import UIKit

@MainActor
final class StoragePage: Screen {
    let service: House.Service
    var changed: (() -> Void)?
    private let list = HouseList()
    private let info = Plane()
    private let note = UILabel()
    private let close = Command("Back","Back to downloads",.pill)
    private let reload = Command("Refresh","Refresh storage",.pill)
    private var last: String?

    init(service:House.Service) {
        self.service = service
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(),0,0,1920,1080)
        stage.line("Server storage",80,76,1080,99,74,weight:.bold,title:true)
        stage.place(note,80,185,1730,50)
        note.font = Ink.font(32,.medium)
        note.textColor = Ink.muted
        stage.place(close,80,268,close.idealWidth,76)
        stage.place(reload,close.frame.maxX+24,268,reload.idealWidth,76)
        stage.place(list,68,379,1024,634)
        stage.place(info,1130,384,720,590)
        close.activate = { [weak self] in _ = self?.back() }
        reload.activate = { [weak self] in self?.load() }
        preferred = close
        load()
    }

    private func load() {
        job?.cancel()
        note.text = "Checking space…"
        job = Task { [weak self,service] in
            do {
                let storage = try await service.storage()
                guard let self, !Task.isCancelled else { return }
                note.text = storage.capacity
                let visiting = list.keys.contains { $0.isFocused || $0 === preferred }
                let old = last
                list.reset()
                for file in storage.items {
                    list.row(file.title,"Stored \(list.keys.count)",file.status,enter:{ [weak self] in
                        self?.describe(file)
                    }) { [weak self] in
                        guard let self else { return }
                        guard file.removable else {
                            describe(file)
                            UIAccessibility.post(notification:.announcement,argument:file.problem ?? file.status)
                            return
                        }
                        let review = RemovalPage(service:service) { try await service.preview(file) }
                        review.changed = { [weak self] in self?.changed?(); self?.load() }
                        show(review)
                    }
                }
                if let first = storage.items.first { describe(first) }
                else {
                    info.subviews.forEach { $0.removeFromSuperview() }
                    info.line("No stored titles",0,10,682,57,38)
                }
                if visiting {
                    preferred = storage.items.firstIndex(where:{ $0.id == old }).map { list.keys[$0] } ?? close
                    if navigation?.topViewController === self { focus(preferred) }
                }
            } catch {
                if !Task.isCancelled { self?.note.text = HouseIssue.message(error) }
            }
        }
    }

    private func describe(_ file: House.File) {
        info.subviews.forEach { $0.removeFromSuperview() }
        last = file.id
        let title = info.fitted(file.title,0,6,685,51,weight:.bold,title:true)
        let meta = info.fitted(House.line(file.scope,file.status),0,title.frame.maxY+15,680,32,lines:2,color:Ink.muted)
        let next = file.removable
            ? "Select to review what would be removed. You can free " + House.bytes(file.reclaimable_bytes) + "."
            : file.problem ?? (file.pinned == true ? "This title is pinned." : "This title is protected.")
        info.fitted(next,0,meta.frame.maxY+36,677,36,lines:5)
    }
}

/// A preview comes from the current viewer's server. Only a second, explicit
/// choice submits the short-lived token. The safe action always has first focus.
final class RemovalPage: Screen {
    let service: House.Service
    let preview: () async throws -> House.Removal
    var changed: (() -> Void)?
    private var submitting = false
    private var didSubmit = false
    private let content = Plane()
    private let close = Command("Back","Keep",.pill)

    init(service:House.Service,preview:@escaping () async throws -> House.Removal) {
        self.service = service
        self.preview = preview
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
        job = Task { [weak self,preview] in
            do {
                let review = try await preview()
                guard let self, !Task.isCancelled else { return }
                draw(review)
            } catch {
                if !Task.isCancelled { self?.status(HouseIssue.message(error)) }
            }
        }
    }

    private func draw(_ operation:House.Removal) {
        content.subviews.forEach { $0.removeFromSuperview() }
        let title = content.fitted(operation.preview.title,0,0,1590,70,weight:.bold,title:true)
        let text = content.fitted(operation.detail,0,title.frame.maxY+19,1630,36,lines:2,color:Ink.muted)
        let list = content.place(UIScrollView(),0,text.frame.maxY+31,1630,703-text.frame.maxY-31)
        let message = operation.cancel ? "Cancelling removes the unfinished download." :
            "This removes files from the server for everyone. You can’t undo it."
        let details = list.fitted(([message]+operation.preview.notes).joined(separator:"\n"),0,0,1580,37,lines:0)
        list.contentSize = CGSize(width:1600,height:details.frame.height+15)
        close.name.text = operation.keep
        close.accessibilityLabel = operation.keep
        // Never offer a destructive choice after cutting off part of the preview.
        if details.frame.height > list.bounds.height {
            list.isHidden = true
            content.fitted("The full review doesn’t fit here. Use Jellyfin to check all affected files.",0,
                           text.frame.maxY+44,1540,38,lines:3)
            return
        }
        let remove = Command(operation.action,"Confirm removal",.row,size:31)
        stage.place(remove,602,877,545,76)
        remove.activate = { [weak self,weak remove] in
            guard let self, !submitting, !didSubmit else { return }
            submitting = true
            didSubmit = true
            focus(close)
            remove?.removeFromSuperview()
            status("Waiting for the server…")
            job = Task { [weak self,service] in
                do {
                    let result = try await service.confirm(operation)
                    if !Task.isCancelled { self?.status(result) }
                } catch {
                    if !Task.isCancelled { self?.status(HouseIssue.message(error)) }
                }
                self?.submitting = false
                self?.changed?()
            }
        }
    }

    private func status(_ text: String) {
        content.subviews.forEach { $0.removeFromSuperview() }
        content.fitted(text,0,236,1630,57,lines:4,weight:.bold,title:true)
        close.name.text = "Back"
        close.accessibilityLabel = "Back"
    }
}
#endif
