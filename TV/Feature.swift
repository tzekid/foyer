import UIKit

@MainActor
final class Feature: Screen {
    var item: Title
    var order: EpisodeGuide?
    var startWithCast = false
    var onChange: ((Title) -> Void)?
    let library: Library
    let gallery: Gallery
    private var favoriteJob: Task<Void, Never>?
    private let actions = Plane()
    private let actors = Plane()
    private var people: [Control] = []
    private var shelf: Plane?
    private var selection: Command?
    private var changingVersion = false

    init(_ item: Title, library: Library, gallery: Gallery) {
        self.item = item
        self.library = library
        self.gallery = gallery
        super.init()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        draw()
    }

    private func draw() {
        resetStage()
        people.removeAll()
        shelf = nil
        selection = nil
        stage.titleArtwork(item,in:gallery)
        let info = stage.place(Plane(), 80, 0, 1050, 800)
        var y: CGFloat = 0
        if item.episode {
            info.line(item.headline + "   " + item.number, 0, 0, 945, 48, 34, weight: .semibold)
            y = 55
        }
        let name = info.fitted(item.Name, -2, y, 1010, item.Name.count > 23 ? 92 : 108, weight: .bold, title: true)
        y = name.frame.maxY + 10
        var line = item.parts.filter { $0 != item.number }.joined(separator:"   ")
        if item.offline { line += "    Catalog only" }
        let ends = FilmTime.ends(item.remaining)
        if !ends.isEmpty { line += "    Ends " + ends }
        if !line.isEmpty {
            info.line(line, 0, y, 1020, 46, 31, weight: .medium)
            y += 51
        }
        let facts = specifications()
        if !facts.isEmpty {
            info.line(facts, 0, y, 1080, 42, 30, color: Ink.muted)
            y += 54
        }
        if !item.descriptionLine.isEmpty {
            let plot = info.fitted(item.descriptionLine, 0, y + 15, 905, 34, lines: 4)
            y = plot.frame.maxY + 15
        }
        let starring = item.cast.prefix(3).map(\.Name).joined(separator: ", ")
        var by = item.director.map { "Directed by \($0). " } ?? ""
        if !starring.isEmpty { by += "With \(starring)." }
        if !by.isEmpty {
            let names = info.fitted(by, 0, y, 950, 30, lines: 2, color: Ink.muted)
            y = names.frame.maxY
        }
        info.frame.origin.y = max(80, 716 - y)
        stage.place(actions, 80, max(750, info.frame.origin.y + y + 33), 1700, 76)
        actions.subviews.forEach { $0.removeFromSuperview() }
        var x: CGFloat = 0
        @discardableResult
        func add(_ text: String, _ id: String, action: @escaping (Feature) -> Void) -> Command {
            let option = Command(text, id, .pill, size: 31) { [weak self] in if let self, !changingVersion { action(self) } }
            actions.place(option, x, 0, option.idealWidth, 71)
            x += option.idealWidth + 18
            return option
        }
        if item.play {
            let play = item.start > 0 ? "▶  Resume " + FilmTime.stamp(item.start) : "▶  Play"
            add(play, "Play") { $0.play() }
            if !item.cuts.isEmpty { add("Versions","Versions") { $0.chooseVersion() } }
            if item.start > 0 { add("Start over","Start over") { $0.play(at:0) } }
        }
        let cast = item.cast.filter { $0.Id?.isServiceID == true }
        if !cast.isEmpty {
            buildStrip(cast)
            add("Cast", "Cast") { page in page.focus(page.people.first) }
        }
        if item.episode, item.SeriesId != nil {
            if order == nil {
                add("All episodes","All episodes") { $0.show(Episodes($0.item,library:$0.library,gallery:$0.gallery)) }
            } else if order?.following?.id != item.id && item.play {
                add("Continue from here","Follow episode") { page in
                    page.order?.remember(page.item,shuffled:false,finished:false,chose:true,for:page.library.account)
                    page.onChange?(page.item)
                    _ = page.back()
                }
            }
        }
        if item.play {
            add("Options", "Title options") { $0.options() }
        } else {
            selection = add(item.UserData?.IsFavorite == true ? "♥  In favorites" : "♡  Favorite", "Favorite") { $0.toggleFavorite() }
        }
        if x < 1530 { add("Back", "Back") { _ = $0.back() } }
        if startWithCast,let first = people.first {
            preferred = first
            position(index:0)
            startWithCast = false
        } else { preferred = actions.subviews.first }
    }

    override func playPause() -> Bool {
        guard item.play, !changingVersion else { return false }
        play()
        return true
    }

    private func play(at ticks: Int64? = nil) {
        let player = Player(item, at: ticks, library: library, gallery: gallery)
        if let order { player.order = EpisodeOrder(guide:order,queue:nil) }
        player.onReturn = { [weak self] in
            guard let self else { return }
            job = Task { [weak self, library, item] in
                guard let fresh = try? await library.title(item.id), !Task.isCancelled, let self, self.item.id == item.id else { return }
                self.item = fresh
                onChange?(fresh)
                draw()
                focus(actions.subviews.first)
            }
        }
        show(player)
    }

    private func options() {
        guard favoriteJob == nil else { return }
        let favorite = item.UserData?.IsFavorite == true ? "Remove from favorites" : "Add to favorites"
        let status = item.UserData?.seen == true ? "Mark as unwatched" : "Mark as watched"
        #if FOYER_HOUSEHOLD
        if library.account.server.hasHousehold && !item.episode {
            show(ManageFiles(item,library:library,gallery:gallery,personal:[
                (favorite,"Favorite",{ [weak self] in self?.toggleFavorite() }),
                (status,"Seen",{ [weak self] in self?.toggleSeen() })
            ]))
            return
        }
        #endif
        let dialog = UIAlertController(title:item.Name, message:nil, preferredStyle:.actionSheet)
        dialog.addAction(UIAlertAction(title:favorite, style:.default) { [weak self] _ in
            self?.toggleFavorite()
        })
        dialog.addAction(UIAlertAction(title:status, style:.default) { [weak self] _ in
            self?.toggleSeen()
        })
        let cancel = UIAlertAction(title:"Cancel", style:.cancel)
        dialog.addAction(cancel)
        dialog.preferredAction = cancel
        present(dialog,animated:true)
    }

    private func chooseVersion() {
        guard favoriteJob == nil else { return }
        let dialog = UIAlertController(title:"Choose a version",message:item.Name,preferredStyle:.actionSheet)
        for cut in item.cuts {
            let label = (cut.id == item.id ? "✓  " : "") + cut.description
            let action = UIAlertAction(title:label, style:.default) { [weak self] _ in
                self?.changeVersion(to:cut)
            }
            dialog.addAction(action)
        }
        dialog.addAction(UIAlertAction(title:"Cancel",style:.cancel))
        present(dialog,animated:true)
    }

    private func changeVersion(to cut:Cut) {
        guard cut.id != item.id else { return }
        job?.cancel()
        changingVersion = true
        let spinner = UIActivityIndicatorView(style:.large)
        stage.place(spinner,910,470,100,100)
        spinner.startAnimating()
        job = Task { [weak self,library] in
            defer {
                spinner.removeFromSuperview()
                self?.changingVersion = false
            }
            do {
                let fresh = try await library.version(cut.id)
                guard let self, !Task.isCancelled else { return }
                item = fresh
                draw()
                focus(actions.subviews.first)
            } catch {
                if !Task.isCancelled { self?.alert(error) }
            }
        }
    }

    private func specifications() -> String {
        let cut = item.cuts.first { $0.id == item.id }
        let streams = item.MediaSources?.first(where: { $0.Id == item.id })?.MediaStreams ?? item.MediaStreams ?? []
        let video = streams.first(where: { $0.Type == "Video" })
        let quality = video?.Width.map { $0 >= 3600 ? "4K" : ($0 >= 1200 ? "HD" : "SD") }
        let voice = streams.first(where: { $0.Type == "Audio" && $0.IsDefault == true }) ?? streams.first(where: { $0.Type == "Audio" })
        let language = voice?.Language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0.uppercased() }
        let captions = streams.contains { $0.Type == "Subtitle" } ? "Subtitles" : nil
        let rating = item.CommunityRating.flatMap { $0 > 0 ? String(format: "Community %.1f/10", $0) : nil }
        let favorite = item.UserData?.IsFavorite == true ? "♥  Favorite" : nil
        let seen = item.UserData?.seen == true ? "✓  Watched" : nil
        return [favorite,seen,cut?.name, quality, language, captions, rating].compactMap { $0 }.joined(separator: "    ")
    }

    private func toggleSeen() {
        guard favoriteJob == nil else { return }
        let value = item.UserData?.seen != true
        favoriteJob = Task { [weak self,library,item] in
            defer { self?.favoriteJob = nil }
            do {
                let fresh = try await library.markSeen(item,value:value)
                guard !Task.isCancelled,let self else { return }
                if value { order?.remember(item,shuffled:false,finished:true,for:library.account,receipt:fresh.UserData) }
                if let note = LocalPlace.latest(library.account).first(where:{ $0.edition.item == item.id }) {
                    note.clear(for:library.account)
                }
                self.item = fresh
                onChange?(fresh)
                draw()
                focus(actions.subviews.first { $0.accessibilityIdentifier == "Title options" })
            } catch { self?.alert(error) }
        }
    }

    private func toggleFavorite() {
        guard favoriteJob == nil else { return }
        let value = item.UserData?.IsFavorite != true
        favoriteJob = Task { [weak self, library, item] in
            defer { self?.favoriteJob = nil }
            do {
                let fresh = try await library.favorite(item, value: value)
                guard let self, !Task.isCancelled else { return }
                self.item = fresh
                onChange?(fresh)
                if item.play {
                    draw()
                    focus(actions.subviews.first { $0.accessibilityIdentifier == "Title options" })
                    return
                }
                let text = fresh.UserData?.IsFavorite == true ? "♥  In favorites" : "♡  Favorite"
                selection?.name.text = text
                selection?.accessibilityLabel = text
            } catch { self?.alert(error) }
        }
    }

    private func buildStrip(_ credits: [Credit]) {
        let rail = stage.place(Plane(), 78, 938, 1764, 278)
        shelf = rail
        rail.line("Cast", 2, 0, 440, 53, 34, weight: .semibold)
        rail.clipsToBounds = true
        rail.place(actors, 0, 62, CGFloat(credits.count) * 461, 209)
        actors.subviews.forEach { $0.removeFromSuperview() }
        people = credits.enumerated().map { index, credit in
            let key = Portrait(credit, gallery: gallery)
            key.entered = { [weak self] in self?.position(index: index) }
            key.activate = { [weak self] in self?.inspect(credit) }
            actors.place(key, CGFloat(index) * 461, 0, 443, 205)
            return key
        }
    }

    private func position(index: Int?) {
        guard let shelf else { return }
        let x = index.map { max(0, min(actors.bounds.width - 1776, CGFloat(max(0, $0 - 1)) * 461)) } ?? 0
        let y: CGFloat = index == nil ? 938 : 708
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2, delay: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            shelf.frame.origin.y = y
            self.actors.frame.origin.x = -x
            self.actions.frame.origin.y = y - 164
            for child in self.stage.subviews where child !== shelf && child !== self.actions && child is Plane && !(child is Tint) {
                child.transform = CGAffineTransform(translationX: 0, y: y - 938)
            }
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let view = context.nextFocusedView, view.isDescendant(of: actions) { position(index: nil) }
    }

    private func inspect(_ person: Credit) {
        show(Profile(person, source: item, library: library, gallery: gallery))
    }
}

final class Portrait: Control {
    let person: Credit

    init(_ person: Credit, gallery: Gallery) {
        self.person = person
        super.init("cast." + (person.Id ?? person.Name), label: person.Name)
        accessibilityValue = person.Role
        backgroundColor = UIColor(white: 1, alpha: 0.09)
        round(14)
        clipsToBounds = true
        let snap = place(Picture(), 12, 12, 137, 181)
        snap.round(9)
        snap.display(person.portrait, in: gallery, width: 320)
        line(person.Name, 166, 25, 268, 87, 32, weight: .bold, lines: 2)
        line(person.Role ?? "", 166, 110, 266, 72, 28, color: Ink.muted, lines: 2)
        paint()
    }

    override func paint() {
        layer.borderWidth = isFocused ? 5 : 0
        layer.borderColor = Ink.chalk.cgColor
    }
}

extension Screen {
    func alert(_ error: Error) {
        guard navigation?.topViewController === self || (self as? LibraryPage)?.current == true else { return }
        if (error as? Failure) == .expired { navigation?.expired(); return }
        let dialog = UIAlertController(title: "Couldn’t finish", message: Failure.message(error), preferredStyle: .alert)
        dialog.addAction(UIAlertAction(title: "OK", style: .cancel))
        present(dialog, animated: true)
    }
}
