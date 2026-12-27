import UIKit

final class WatchCard: Control {
    let item: Title
    private let picture = Picture()
    private let gallery: Gallery
    private var loaded = false
    private let inset = Picture()
    private var sideBySide = false
    private let shade = Tint([.clear, Ink.dark.withAlphaComponent(0.35), .black.withAlphaComponent(0.89)],
                             at: [0.1, 0.53, 1])
    private let story = Plane()
    private let caption = Plane()
    private let name: UILabel
    private let foot: UILabel
    private let play: UILabel
    private var active = false

    init(_ item: Title, reason: String, gallery: Gallery, secondary: Bool = false) {
        self.gallery = gallery
        sideBySide = (secondary || item.landscape == nil) && item.poster != nil && !item.episode
        self.item = item
        name = UILabel()
        foot = UILabel()
        play = UILabel()
        super.init("watch." + item.id, label: item.headline)
        accessibilityValue = [reason, item.start > 0 ? "\(FilmTime.length(item.remaining)) left" : item.line]
            .joined(separator: ", ")
        clipsToBounds = true
        round(8)
        backgroundColor = UIColor(red: 0.062, green: 0.125, blue: 0.168, alpha: 1)
        addSubview(picture)
        addSubview(shade)
        addSubview(story)
        addSubview(caption)
        if sideBySide {
            backgroundColor = UIColor(red:0.18,green:0.105,blue:0.078,alpha:1)
            inset.contentMode = .scaleAspectFit
            addSubview(inset)
        }
        name.text = item.headline
        name.font = Ink.font(32, .bold, title:true)
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.79
        name.lineBreakMode = .byTruncatingTail
        name.textColor = Ink.chalk
        name.numberOfLines = 4
        caption.addSubview(name)
        foot.text = item.episode ? item.number : (item.start > 0 ? FilmTime.length(item.remaining) + " left" : item.Genres?.first)
        foot.font = Ink.font(28, .medium)
        foot.textColor = Ink.muted
        caption.addSubview(foot)
        let space: CGFloat = sideBySide ? 420 : 814
        story.line(reason, 44, 0, space, 43, 30, weight: .semibold)
        let fontSize: CGFloat = item.headline.count > 23 ? 72 : 86
        let headline = story.fitted(item.headline,41,46,space+9,sideBySide ? 61 : fontSize,lines:sideBySide ? 3 : 2,weight:.bold,title:true)
        let note = item.descriptionLine.isEmpty && reason != item.line && item.remaining > 0
            ? item.line : item.descriptionLine
        let description = story.fitted(note,44,headline.frame.maxY+12,space-10,sideBySide ? 30 : 32,lines:sideBySide ? 4 : 3)
        let y = description.frame.maxY + 25
        let verb = secondary ? "Open" : (item.start > 0 ? "Resume" : (item.series ? "Episodes" : item.offline ? "Details" : "Play"))
        let width: CGFloat = verb == "Play" ? 166 : 224
        story.place(play, 44, y, width, 66)
        play.text = (item.play && !secondary ? "▶  " : "") + verb
        play.font = Ink.font(30, .bold)
        play.textAlignment = .center
        play.clipsToBounds = true
        play.round(33)
        var x = 44 + width + 24
        if !sideBySide && item.start > 0 && item.duration > 0 {
            let bar = story.place(UIView(), x, y + 29, 171, 8)
            bar.round(4)
            bar.backgroundColor = UIColor(white: 1, alpha: 0.38)
            let seen = bar.place(UIView(), 0, 0, max(5, 171 * item.fraction), 8)
            seen.backgroundColor = Ink.chalk
            seen.round(4)
            x += 193
        }
        var when = item.offline ? "Catalog only" : reason == item.line ? "" : item.line
        if item.remaining > 0 {
            when = FilmTime.length(item.remaining) + (item.start > 0 ? " left" : "")
            let end = FilmTime.ends(item.remaining)
            if !end.isEmpty { when += ", ends " + end }
        }
        if sideBySide && item.series,let number = item.RecursiveItemCount {
            when = number == 1 ? "1 episode" : "\(number) episodes"
        }
        let noteLabel = story.line(when,sideBySide ? 44 : x,sideBySide ? y+68 : y,sideBySide ? space : max(0,874-x),
                                  sideBySide ? 49 : 66,29,weight:.medium)
        noteLabel.adjustsFontSizeToFitWidth = true
        noteLabel.minimumScaleFactor = 0.84
        story.bounds.size = CGSize(width:912,height:y + (sideBySide ? 116 : 66))
        layout(open: false)
        paint()
    }

    func prepare(_ near: Bool) {
        guard loaded != near else { return }
        loaded = near
        let image = sideBySide ? item.poster : item.landscape
        let fallback = near ? item.primary : nil
        picture.display(near ? image : nil,in:gallery,width:sideBySide ? 680 : 1210,fallback:fallback)
        if sideBySide { inset.display(near ? image : nil,in:gallery,width:680) }
    }

    func layout(open: Bool) {
        inset.alpha = open ? 1 : 0
        picture.alpha = open && sideBySide ? 0.07 : 1
        active = open
        story.alpha = open ? 1 : 0
        caption.alpha = open ? 0 : 1
        shade.shade.colors = [UIColor.clear.cgColor,
                              UIColor.black.withAlphaComponent(open ? 0.54 : 0.15).cgColor,
                              UIColor.black.withAlphaComponent(0.92).cgColor]
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        picture.frame = CGRect(x: (w - 1174)/2, y: 0, width: 1174, height: h)
        shade.frame = bounds
        if sideBySide {
            picture.frame = bounds
            inset.frame = CGRect(x:39,y:37,width:366,height:h-74)
        }
        story.frame.origin = sideBySide ? CGPoint(x:394,y:max(19,(h-story.bounds.height)/2)) :
                                          CGPoint(x:0,y:h-40-story.bounds.height)
        let width = max(80, w - 30)
        let height = ceil(name.sizeThatFits(CGSize(width: width, height: 190)).height)
        let next: CGFloat = (foot.text ?? "").isEmpty ? 0 : 38
        name.frame = CGRect(x: 15, y: 0, width: width, height: height)
        foot.frame = CGRect(x: 15, y: height + 4, width: width, height: next)
        caption.frame = CGRect(x: 0, y: h - 22 - height - next, width: w, height: height + next)
    }

    override func paint() {
        layer.borderWidth = isFocused ? 5 : 0
        layer.borderColor = Ink.chalk.cgColor
        play.backgroundColor = isFocused ? Ink.chalk : UIColor(white: 1, alpha: 0.18)
        play.textColor = isFocused ? Ink.dark : Ink.chalk
    }
}
