import UIKit

final class Detail: Screen {
    private let cinema: Cinema
    private var item: Title
    private let stage = Stage()
    private let category = Ink.text(30, .semibold, Ink.light)
    private let headline = Ink.text(82, .bold, lines: 2)
    private let facts = Ink.text(31, .medium, Ink.paper)
    private let story = Ink.text(32, .regular, Ink.soft, lines: 3)
    private let play = Action("Play", "play.fill", id: "play")
    private let restart = Action("Start over", "arrow.counterclockwise", id: "restart")
    private let favorite = Action("Favorite", "heart", id: "favorite")
    private let more = Action("Synopsis", "text.alignleft", id: "synopsis")
    private let seasons = Action("Seasons", "square.stack", id: "seasons")
    private let episodes: Episodes
    private let status = Ink.text(30, .medium, Ink.soft, lines: 2)
    private var stories = [Title]()
    private var chosenSeason: Int?
    private var refresh: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var failed = false
    private var suggestion: Title? {
        guard item.series else { return item.playable ? item : nil }
        let regular = stories.filter { $0.ParentIndexNumber != 0 }
        let candidates = regular.isEmpty ? stories : regular
        let inProgress = candidates.filter { $0.position > 0 && $0.duration > 0 }
        let recent = inProgress.max { ($0.UserData?.LastPlayedDate ?? "") < ($1.UserData?.LastPlayedDate ?? "") }
        return recent ?? candidates.first(where: { !$0.watched }) ?? candidates.first
    }
    private var seasonIDs: [Int] { Set(stories.map { $0.ParentIndexNumber ?? 0 }).sorted() }

    init(_ item: Title, cinema: Cinema) {
        self.item = item
        self.cinema = cinema
        episodes = Episodes(cinema)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.add(stage, category, headline, facts, story, play, restart, favorite, more, seasons, episodes, status)
        headline.minimumScaleFactor = 0.62
        headline.adjustsFontSizeToFitWidth = true
        play.primary = true
        play.invoke = { [weak self] in self?.begin() }
        restart.invoke = { [weak self] in self?.begin(restart: true) }
        favorite.invoke = { [weak self] in self?.toggleFavorite() }
        more.invoke = { [weak self] in
            if let self { push(Reading(item.title, item.summary)) }
        }
        episodes.open = { [weak self] title in
            guard let self else { return }
            cinema.open(title, on: self)
        }
        episodes.play = { [weak self] title in self?.playEpisode(title) }
        seasons.invoke = { [weak self] in self?.chooseSeason() }
        render()
        landing = play.isHidden ? favorite : play
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if item.series { loadStories() }
        let id = item.id
        refresh?.cancel()
        refresh = Task { [weak self, library = cinema.library, history = cinema.history] in
            await history.flush()
            do {
                let current = try await library.title(id)
                guard let self, !Task.isCancelled else { return }
                item = current
                render()
            } catch {
                guard !Task.isCancelled, let self else { return }
                _ = cinema.handle(error)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        stage.frame = view.bounds
        let show = item.series
        let high: CGFloat = show ? 100 : 225
        let titleHeight = min(196, ceil(headline.sizeThatFits(CGSize(width: 1150, height: 202)).height))
        category.box(90, high, 1050, 49)
        headline.box(86, high + 53, 1150, titleHeight)
        let base = high + titleHeight + 64
        facts.box(90, base, 1180, 48)
        story.box(90, base + 63, 986, show ? 83 : 126)
        var x: CGFloat = 90
        let y = base + (show ? 177 : 230)
        for action in [play, restart, seasons, favorite, more] where !action.isHidden {
            let ideal = (action.label as NSString).size(withAttributes: [.font: Ink.font(28, .bold)]).width
            let width = min(556, max(182, ceil(ideal)+102))
            action.box(x, y, width, 80)
            x += width + 29
        }
        status.box(90, y + 97, 1210, 90)
        episodes.box(70, 680, 1780, 344)
    }

    private func render() {
        stage.show(item, in: cinema)
        category.text = item.episode ? [item.SeriesName, item.code].words :
            (item.series ? "Series" : item.Genres?.first ?? "Film")
        headline.text = item.title
        story.text = item.summary
        story.numberOfLines = item.series ? 2 : 3
        facts.text = [item.ProductionYear.map(String.init), item.OfficialRating,
                      item.series ? nil : item.remaining, item.ending, item.watched ? "Watched" : nil].words
        favorite.name(item.saved ? "Saved" : "Favorite", item.saved ? "heart.fill" : "heart")
        favorite.accessibilityLabel = item.saved ? "Remove from favorites" : "Add to favorites"
        more.isHidden = item.summary.isEmpty ||
            story.sizeThatFits(CGSize(width: 986, height: 2400)).height < (item.series ? 83 : 126) &&
            (item.summary as NSString).boundingRect(with: CGSize(width: 986, height: 2400),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: story.font as Any], context: nil).height < (item.series ? 83 : 126)
        episodes.isHidden = stories.isEmpty
        seasons.isHidden = seasonIDs.count < 2
        if let chosenSeason { seasons.name(seasonName(chosenSeason), "square.stack") }
        restart.isHidden = (suggestion?.position ?? 0) <= 0 || (suggestion?.duration ?? 0) <= 0
        if let suggestion {
            play.isHidden = false
            let action = item.series ? (suggestion.position > 0 && suggestion.duration > 0 ? "Resume " : "Play ") + (suggestion.code ?? "episode") : suggestion.action
            play.name(action, "play.fill")
        } else if failed {
            play.isHidden = false
            play.name("Try again", "arrow.clockwise")
        } else {
            play.isHidden = true
            if !item.series { status.text = "This item isn’t available for playback." }
        }
        view.setNeedsLayout()
    }

    private func loadStories() {
        loading?.cancel()
        let first = stories.isEmpty
        if first { status.text = "Loading episodes…" }
        failed = false
        loading = Task { [weak self, library = cinema.library, history = cinema.history, id = item.id] in
            await history.flush()
            do {
                let result = try await library.episodes(of: id)
                guard let self, !Task.isCancelled else { return }
                stories = result
                status.text = result.isEmpty ? "No episodes are available on this server yet." : nil
                let current = chosenSeason.flatMap { seasonIDs.contains($0) ? $0 : nil }
                displaySeason(current ?? suggestion?.ParentIndexNumber ?? seasonIDs.first ?? 0)
                render()
                if first && !play.isHidden && presentedViewController == nil { focus(play) }
            } catch {
                guard let self, !Task.isCancelled, !cinema.handle(error) else { return }
                status.text = Problem.describe(error)
                failed = first
                render()
                if first { focus(play) }
            }
        }
    }
    private func seasonName(_ number: Int) -> String {
        stories.first(where: { ($0.ParentIndexNumber ?? 0) == number })?.SeasonName ??
            (number == 0 ? "Specials" : "Season \(number)")
    }
    private func displaySeason(_ number: Int) {
        chosenSeason = number
        let rows = stories.filter { ($0.ParentIndexNumber ?? 0) == number }
        episodes.show(rows, title: seasonIDs.count > 1 ? seasonName(number) : "Episodes", preferred: suggestion?.id)
        seasons.name(seasonName(number), "square.stack")
    }
    private func chooseSeason() {
        let prompt = UIAlertController(title: item.title, message: nil, preferredStyle: .actionSheet)
        for season in seasonIDs {
            let action = UIAlertAction(title: seasonName(season), style: .default) { [weak self] _ in
                self?.displaySeason(season)
                self?.episodes.enter()
            }
            prompt.addAction(action)
            if chosenSeason == season { prompt.preferredAction = action }
        }
        prompt.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(prompt, animated: true)
    }
    private func playEpisode(_ title: Title, restart: Bool = false) {
        let rest = stories.firstIndex(where: { $0.id == title.id }).map { Array(stories.dropFirst($0 + 1)) } ?? []
        cinema.play(title, on: self, restart: restart, queue: rest)
    }
    private func begin(restart: Bool = false) {
        if let suggestion { playEpisode(suggestion, restart: restart) }
        else if failed { loadStories() }
    }

    private func toggleFavorite() {
        guard favorite.isEnabled else { return }
        favorite.isEnabled = false
        Task { [weak self, item, library = cinema.library] in
            defer { self?.favorite.isEnabled = true }
            do {
                try await library.favorite(item, set: !item.saved)
                let updated = try await library.title(item.id)
                self?.item = updated
                self?.render()
                self?.cinema.changed?()
            } catch {
                guard let self, !cinema.handle(error) else { return }
                message("Couldn’t update favorites", Problem.describe(error))
            }
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .playPause }) { begin() }
        else { super.pressesEnded(presses, with: event) }
    }
}
