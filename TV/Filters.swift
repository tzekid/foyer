import UIKit

@MainActor
final class Filters: Plane {
    private(set) var draft: Selection
    var change: ((Selection) -> Void)?
    var commit: (() -> Void)?
    var cancel: (() -> Void)?
    var jump: ((String) -> Void)?
    private let shows: Bool
    private let heading = UILabel()
    private let descriptionLine = UILabel()
    private let apply = Command("Show results", "Show results", .pill, size: 29)
    private let panel = Plane()
    private var choices: [(Command, (Selection) -> Bool)] = []
    private var letters: [(Command, String)] = []
    private var titles: [Title] = []
    private(set) var first: UIView?
    private var y: CGFloat = 0

    init(_ initial: Selection, shows: Bool) {
        draft = initial
        self.shows = shows
        super.init()
        backgroundColor = UIColor(white: 0.1, alpha: 0.31)
        round(32)
        place(heading, 58, 0, 724, 80)
        heading.font = Ink.font(71, .bold, title: true)
        heading.textColor = Ink.chalk
        place(descriptionLine, 58, 83, 728, 42)
        descriptionLine.font = Ink.font(28)
        descriptionLine.textColor = Ink.muted
        place(panel, 0, 136, 848, 680)
        apply.activate = { [weak self] in self?.commit?() }
        place(apply, 58, 824, 310, 68)
        let clear = Command("Clear", "Clear filters", .quiet, size: 29) { [weak self] in
            self?.choose(Selection())
        }
        let close = Command("Cancel", "Cancel filters", .quiet, size: 29) { [weak self] in self?.cancel?() }
        place(clear, 385, 824, 144, 68)
        place(close, 550, 824, 171, 68)
    }

    private func row(_ name: String) -> UIScrollView {
        panel.line(name, 58, y, 745, 38, 27, weight: .medium, color: Ink.muted)
        let scroll = panel.place(UIScrollView(), 50, y+37, 746, 67)
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.isDirectionalLockEnabled = true
        scroll.accessibilityIdentifier = name
        y += 112
        return scroll
    }

    private func button(_ name: String, on row: UIScrollView, small: Bool = false) -> Command {
        let control = Command(name, name, .pill, size: 27)
        let width: CGFloat = small ? 65 : min(475, max(98, control.idealWidth - 14))
        let x = row.contentSize.width + 8
        row.place(control, x, 4, width, 59)
        row.contentSize = CGSize(width: x + width + 5, height: 67)
        if first == nil { first = control }
        return control
    }

    private func options<T: Equatable>(_ name: String, _ path: WritableKeyPath<Selection, T>,
                                       _ values: [(String,T)], reset: T) {
        guard !values.isEmpty else { return }
        let scroll = row(name)
        for (caption,value) in values {
            let item = button(caption, on: scroll)
            choices.append((item, { $0[keyPath:path] == value }))
            item.activate = { [weak self] in
                guard let self else { return }
                var new = draft
                new[keyPath:path] = draft[keyPath:path] == value ? reset : value
                choose(new)
            }
        }
    }

    func options(_ all: [Title]) {
        let previous = panel.subviews.compactMap { $0 as? UIScrollView }
            .flatMap(\.subviews).first { $0.isFocused }?.accessibilityIdentifier
        first = nil
        choices = []
        letters = []
        panel.subviews.forEach { $0.removeFromSuperview() }
        titles = all
        y = 0
        let genres = all.reduce(into: [String:Int]()) { table, movie in
            for name in movie.Genres ?? [] where !name.isEmpty { table[name, default: 0] += 1 }
        }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        options("Genre", \.genre, genres.map { ("\($0.key)  \($0.value)", $0.key) }, reset: nil)
        let timed = !shows && all.contains(where: { $0.duration > 0 })
        if timed {
            options("Length", \.length, [("Up to 30 min", 30), ("An hour", 60), ("Up to 90 min", 90),
                                        ("Two hours", 120)], reset: nil)
        }
        var status = Selection.Status.allCases.filter { $0 != .available && $0 != .all }
        if all.contains(where: \.offline) { status.insert(.available, at: 0) }
        options("In your library", \.status, status.map { ($0.rawValue, $0) }, reset: .all)
        let years = Set(all.compactMap { $0.ProductionYear.map { $0 / 10 * 10 } }).sorted()
        options("Released", \.decade, years.map { ("\($0)s", $0) }, reset: nil)
        let orders = Selection.Order.allCases.filter { timed || $0 != .shortest }
        options("Sort by", \.order, orders.map { ($0.rawValue, $0) }, reset: .title)
        let alphabet = Set(all.compactMap(\.initial)).sorted()
        if alphabet.count > 1 {
            let scroll = row("Go to a letter")
            for letter in alphabet {
                let key = button(letter, on: scroll, small: true)
                letters.append((key,letter))
                key.activate = { [weak self] in
                    guard let self else { return }
                    if draft.order != .title { draft.order = .title; change?(draft) }
                    jump?(letter)
                }
            }
        }
        refresh()
        if let previous {
            let controls = choices.map(\.0) + letters.map(\.0)
            if let focus = controls.first(where: { $0.accessibilityIdentifier == previous }) {
                first = focus
                setNeedsFocusUpdate()
            }
        }
    }

    private func choose(_ next: Selection) {
        draft = next
        refresh()
        change?(next)
    }

    private func refresh() {
        for (button,selected) in choices { button.current = selected(draft) }
        var plain = draft
        plain.order = .title
        let alphabet = Set(plain.apply(titles).compactMap(\.initial))
        for (key,letter) in letters {
            key.isEnabled = alphabet.contains(letter)
            key.alpha = key.isEnabled ? 1 : 0.35
        }
        descriptionLine.text = plain == Selection() ? "Your entire library" : plain.labels.dropLast().joined(separator: "  ·  ")
    }

    func found(_ count: Int, complete: Bool) {
        let noun = shows ? (count == 1 ? "show" : "shows") : (count == 1 ? "film" : "films")
        let total = "\(count) \(noun)"
        heading.text = complete ? total : "\(total) so far"
        apply.name.text = count == 0 ? "Clear filters" : "Show \(total)"
        apply.accessibilityLabel = apply.name.text
        apply.activate = { [weak self] in
            if count == 0 { self?.choose(Selection()) }
            self?.commit?()
        }
    }
}

extension Title {
    var initial: String? {
        let first = (SortName ?? Name).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines).first
        guard let first else { return nil }
        return first.isNumber ? "#" : first.uppercased()
    }
}
