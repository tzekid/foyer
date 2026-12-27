import UIKit

@MainActor
final class Captions: Plane {
    private let label = UILabel()
    private var shade = true
    var text: String {
        get { label.text ?? "" }
        set {
            guard newValue != label.text else { return }
            label.text = newValue
            setNeedsLayout()
        }
    }

    override init() {
        super.init()
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 4
        label.minimumScaleFactor = 0.67
        label.adjustsFontSizeToFitWidth = true
        label.shadowColor = .black
        label.shadowOffset = CGSize(width: 2, height: 3)
        label.round(8)
        label.clipsToBounds = true
        addSubview(label)
        isUserInteractionEnabled = false
    }

    func apply(_ value: Preferences, scale: CGFloat = 1) {
        label.font = Ink.font(value.size.points * scale, .semibold)
        shade = value.shade
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.isHidden = text.isEmpty
        guard !text.isEmpty else { return }
        let size = label.sizeThatFits(CGSize(width: bounds.width - 44, height: .greatestFiniteMagnitude))
        let width = min(bounds.width, ceil(size.width)+42)
        let height = min(bounds.height, ceil(size.height)+16)
        label.backgroundColor = shade ? .black.withAlphaComponent(0.7) : .clear
        label.frame = CGRect(x:(bounds.width-width)/2, y:bounds.height-height, width:width, height:height)
    }
}

final class PreferencesPage: LibraryPage {
    enum Part: String, CaseIterable {
        case captions = "Subtitles", audio = "Sound", movement = "Motion", viewer = "Who’s watching"
        case server = "Server", episode = "After an episode", remote = "TV remote", about = "About Foyer"
    }

    private lazy var value = Preferences.forViewer(library.account)
    private let detail = Plane()
    private var currentPart = Part.captions
    private var rows: [Part:Command] = [:]
    private var choices: [(Command, () -> Bool)] = []
    private var selectedButton: Command?
    private lazy var crossing = stage.bridge(996, 142, 49, 845)
    private var inPanel = false {
        didSet {
            if inPanel, let row = first { crossing.preferredFocusEnvironments = [row] }
            else { crossing.preferredFocusEnvironments = [detail] }
        }
    }
    private let preview = Captions()
    private let image = Picture()
    private var probe: Task<Void,Never>?
    private var signOut = false

    override var first: UIView? { rows[currentPart] }
    override var pageBack: Bool { inPanel || signOut }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(cool: true), 0, 0, 1920, 1080)
        let line = stage.place(UIView(), 1060, 0, 3, 1080)
        line.backgroundColor = Ink.cool.withAlphaComponent(0.24)
        stage.place(detail, 1120, 132, 720, 885)
        for (index,part) in Part.allCases.enumerated() {
            let item = Command(part.rawValue, part.rawValue, .row, size: 33)
            item.entered = { [weak self] in self?.display(part) }
            item.activate = { [weak self] in
                guard let self else { return }
                focus(selectedButton ?? choices.first?.0)
            }
            stage.place(item, 79, 156 + CGFloat(index)*103, 912, 85)
            rows[part] = item
        }
        job = Task { [weak self,library] in
            guard let feed = try? await library.home(), !Task.isCancelled, let self else { return }
            if let art = feed.picks.compactMap(\.landscape).first { image.display(art, in: gallery, width: 1200) }
        }
        display(.captions)
        preferred = first
    }

    override func back() -> Bool {
        if signOut { display(.viewer) }
        focus(first)
        return true
    }

    private func refresh() {
        let name = value.captions == "server" ? "Jellyfin" : Preferences.name(value.captions, default:"Off")
        let labels: [Part:String] = [
            .captions:name + ", " + value.size.rawValue.lowercased(),
            .audio:Preferences.name(value.audio, default:"Jellyfin"),
            .episode:value.continueSeries ? "Play next after 10s" : "Ask each time",
            .movement:value.reducedMotion || UIAccessibility.isReduceMotionEnabled ? "Reduced" : "Standard",
            .remote:value.remoteMode.rawValue,
            .viewer:library.account.viewer.Name, .server:library.account.name, .about:version
        ]
        for (part,item) in rows {
            item.note.text = labels[part]
            item.accessibilityValue = labels[part]
            item.setNeedsLayout()
        }
        for (button,selected) in choices { button.current = selected() }
        preview.apply(value, scale: 0.57)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let release = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "Version \(release) (\(build))"
    }

    private func row<T: Equatable>(_ name: String, _ path: WritableKeyPath<Preferences,T>,
                                    _ values: [(String,T)], at top: CGFloat) {
        detail.line(name, 0, top, 720, 45, 28, weight:.medium, color:Ink.muted)
        let scroll = detail.place(UIScrollView(), -6, top+45, 738, 78)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        var x: CGFloat = 6
        for (caption, choice) in values {
            let key = Command(caption, name + " " + caption, .pill, size:29)
            key.entered = { [weak self] in self?.inPanel = true }
            key.activate = { [weak self,weak key] in
                guard let self else { return }
                value[keyPath:path] = choice
                value.save(for:library.account)
                if currentPart == .remote { navigation?.remote?.disconnect() }
                selectedButton = key
                refresh()
            }
            choices.append((key, { [weak self] in self?.value[keyPath:path] == choice }))
            scroll.place(key, x, 4, key.idealWidth, 67)
            if value[keyPath:path] == choice && selectedButton == nil { selectedButton = key }
            x += key.idealWidth + 12
        }
        scroll.contentSize = CGSize(width:x, height:78)
    }

    private func button(_ name: String, at y: CGFloat, action: @escaping (PreferencesPage) -> Void) {
        let key = Command(name, name, .row) { [weak self] in if let self { action(self) } }
        key.entered = { [weak self] in self?.inPanel = true }
        detail.place(key, 0, y, 708, 84)
        if selectedButton == nil { selectedButton = key }
    }

    private func display(_ part: Part) {
        probe?.cancel()
        choices = []
        currentPart = part
        selectedButton = nil
        inPanel = false
        signOut = false
        detail.subviews.forEach { $0.removeFromSuperview() }
        detail.line(part.rawValue, 0, 0, 720, 92, 75, weight: .bold, title: true)
        let languages = Preferences.languages.map { (Preferences.name($0, default:""), $0) }
        switch part {
        case .captions:
            detail.place(image, 0, 106, 716, 326)
            image.backgroundColor = Ink.dark
            image.round(14)
            preview.text = "We made it just in time."
            detail.place(preview, 21, 221, 674, 181)
            row("Language when available", \.captions, [("Jellyfin","server"),("Off","")] + languages, at:452)
            row("Text size", \.size, Preferences.CaptionSize.allCases.map { ($0.rawValue,$0) }, at:592)
            row("Background", \.shade, [("Dark",true),("None",false)], at:732)
        case .audio:
            detail.fitted("Use the track remembered by Jellyfin, or choose a preferred language for this TV.",0,132,695,36,lines:4)
            row("Preferred audio", \.audio, [("Jellyfin","")] + languages, at:349)
            detail.fitted("During playback, pause and choose Sound and subtitles to switch tracks for that title.",0,535,683,32,lines:5,color:Ink.muted)
        case .movement:
            detail.fitted("Reduce movement when browsing and opening titles. Foyer also follows Reduce Motion on your Apple TV.",0,132,699,36,lines:5)
            row("Motion in Foyer", \.reducedMotion, [("Standard",false),("Reduced",true)], at:405)
        case .viewer:
            detail.fitted(library.account.viewer.Name,0,123,705,56,weight:.semibold)
            detail.fitted("Progress, favorites and preferences belong to this viewer.",0,289,697,33,lines:4)
            button("Switch viewer", at:505) { $0.navigation?.changeViewer() }
            button("Sign out", at:611) { $0.confirm() }
            if !HiddenFromWatch.list(library.account).isEmpty {
                button("Restore hidden titles", at:717) { page in
                    HiddenFromWatch.restore(page.library.account)
                    page.shell?.reloadWatch()
                    page.display(.viewer)
                    page.focus(page.selectedButton)
                }
            }
        case .server:
            detail.fitted(library.account.name,0,120,717,54,weight:.semibold)
            detail.fitted(library.account.server.display,0,287,706,30,lines:3,color:Ink.muted)
            let result = detail.line("",0,439,705,50,31,weight:.medium,color:Ink.cool)
            button("Check connection", at:528) { $0.probe(result) }
            button("Change server", at:640) { $0.navigation?.changeServer() }
        case .episode:
            detail.fitted("Choose what happens when the credits end. You can always cancel with Back.",0,132,695,36,lines:4)
            row("Next episode", \.continueSeries, [("Ask each time",false),("Play after 10s",true)], at:349)
            detail.fitted("Shuffle follows the order you previewed. Foyer keeps your usual episode ready on this TV.",0,535,683,32,lines:5,color:Ink.muted)
        case .remote:
            detail.fitted("Let devices signed in as \(library.account.viewer.Name) pause, resume, seek or stop a video on this TV.",0,118,701,34,lines:5)
            row("Allow control", \.remoteMode, Preferences.RemoteMode.allCases.map { ($0.rawValue,$0) }, at:337)
            detail.fitted("Start and control also lets a device start a film or episode when this TV is on Watch. On iPhone or Mac, open a title and choose Play on TV.",0,516,702,32,lines:7,color:Ink.muted)
        case .about:
            detail.fitted(version,0,137,702,41)
            detail.fitted("Foyer plays films and episodes from your Jellyfin library. Your server keeps your place.",0,238,689,34,lines:5)
            button("Open source licenses", at:534) { $0.show(LicenseList()) }
        }
        refresh()
    }

    private func confirm() {
        detail.subviews.forEach { $0.removeFromSuperview() }
        selectedButton = nil
        signOut = true
        detail.fitted("Sign out on this TV?",0,55,696,69,weight:.bold,title:true)
        detail.fitted("Your viewing history and favorites will stay on the server.",0,303,702,35,lines:4)
        button("Keep watching", at:536) { $0.display(.viewer); $0.focus($0.first) }
        button("Sign out on this TV", at:641) { page in
            do { try page.navigation?.signOut() }
            catch { page.alert(error) }
        }
        focus(selectedButton)
    }

    private func probe(_ label: UILabel) {
        probe?.cancel()
        label.text = "Checking…"
        probe = Task { [weak self,library] in
            do {
                try await library.verify()
                if !Task.isCancelled { label.text = "Connected" }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? Failure == .expired, self?.current == true { self?.navigation?.expired() }
                else { label.text = Failure.message(error) }
            }
        }
    }
}

final class LicenseList: Screen {
    override func viewDidLoad() {
        super.viewDidLoad()
        stage.place(Tint.room(),0,0,1920,1080)
        stage.line("Open source licenses",80,66,1560,90,66,weight:.bold,title:true)
        let list = stage.place(UIScrollView(),74,185,769,794)
        list.contentInsetAdjustmentBehavior = .never
        let pages = stage.place(UIScrollView(),927,174,910,815)
        pages.contentInsetAdjustmentBehavior = .never
        let text = pages.place(UILabel(),0,5,883,0)
        text.numberOfLines = 0
        text.font = Ink.font(27)
        text.textColor = Ink.chalk
        let files = Bundle.main.urls(forResourcesWithExtension:"txt",subdirectory:"Licenses") ?? []
        var y: CGFloat = 6
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let link = Command(file.deletingPathExtension().lastPathComponent,file.lastPathComponent,.row)
            link.entered = {
                text.text = try? String(contentsOf:file,encoding:.utf8)
                text.frame.size.height = text.sizeThatFits(CGSize(width:883,height:CGFloat.greatestFiniteMagnitude)).height
                pages.contentSize = CGSize(width:910,height:text.frame.height+42)
                pages.contentOffset = .zero
            }
            list.place(link,4,y,752,82)
            if preferred == nil { preferred = link }
            y += 95
        }
        list.contentSize = CGSize(width:769,height:y)
    }
}
