import UIKit

final class SearchResult: UICollectionViewCell {
    private let title = Ink.text(31, .semibold)
    private let context = Ink.text(26, .medium, Ink.soft)
    private let picture = Picture()
    private let icon = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Ink.panel
        layer.cornerRadius = 19
        layer.cornerCurve = .continuous
        picture.layer.cornerRadius = 12
        picture.layer.cornerCurve = .continuous
        contentView.add(picture, title, context, icon)
        icon.contentMode = .center
        isAccessibilityElement = true
        accessibilityTraits = [.button]
    }
    required init?(coder: NSCoder) { nil }

    func display(_ item: Title, cinema: Cinema) {
        title.text = item.title
        context.text = item.episode ? [item.SeriesName, item.code].words :
            [item.series ? "Series" : "Film", item.ProductionYear.map(String.init)].words
        icon.image = UIImage(systemName: item.episode ? "play.rectangle" : item.series ? "tv" : "film")
        picture.isHidden = item.art(true) == nil
        icon.isHidden = !picture.isHidden
        if !picture.isHidden { picture.load(item, from: cinema.images, width: 300, wide: true) }
        accessibilityIdentifier = "result." + item.id
        accessibilityLabel = item.spoken
        accessibilityHint = item.playable ? "Select to see details. Play Pause starts playback." : "Select to see episodes."
        decorate()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.box(11, 0, 88, bounds.height)
        picture.box(12, 12, 152, 100)
        let x: CGFloat = picture.isHidden ? 102 : 188
        title.box(x, 19, bounds.width - x - 24, 45)
        context.box(x, 66, bounds.width - x - 24, 37)
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        picture.cancel()
    }
    private func decorate() {
        backgroundColor = isFocused ? .white : Ink.panel
        title.textColor = isFocused ? .black : Ink.paper
        context.textColor = isFocused ? .darkGray : Ink.soft
        icon.tintColor = isFocused ? .black : Ink.soft
    }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations { self.decorate() }
    }
}

final class SearchPreview: UIView {
    private let picture = Picture()
    private let category = Ink.text(29, .semibold, Ink.light)
    private let title = Ink.text(54, .bold, lines: 2)
    private let story = Ink.text(30, .regular, Ink.soft, lines: 3)
    private let action = Ink.text(27, .medium)
    override init(frame: CGRect) {
        super.init(frame: frame)
        add(picture, category, title, story, action)
        picture.layer.cornerRadius = 22
        picture.layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { nil }

    func show(_ item: Title, cinema: Cinema) {
        let art = item.art(true)
        picture.isHidden = art == nil
        if art != nil { picture.load(item, from: cinema.images, width: 930, wide: true) }
        category.text = item.episode ? [item.SeriesName, item.code].words :
            [item.ProductionYear.map(String.init), item.Genres?.first].words
        title.text = item.title
        story.text = item.summary
        action.text = [item.action, item.remaining, item.ending].words
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        picture.box(0, 0, bounds.width, 383)
        let y: CGFloat = picture.isHidden ? 108 : 403
        category.box(0, y, bounds.width, 40)
        let h = min(132, ceil(title.sizeThatFits(CGSize(width: bounds.width, height: 153)).height))
        title.box(0, y+48, bounds.width, h)
        story.box(0, y+62+h, bounds.width, 115)
        action.box(0, y+75+h+(story.text?.isEmpty == false ? 126:0), bounds.width, 48)
    }
}
