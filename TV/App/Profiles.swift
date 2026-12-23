import UIKit

final class Profiles: Screen {
    private weak var scene: Television?
    init(_ scene: Television) {
        self.scene = scene
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let scene else { return }
        let title = Ink.text(68, .bold)
        title.text = "Who’s watching?"
        let mark = Threshold()
        let info = Ink.text(29, .medium, Ink.soft, lines: 4)
        let active = scene.cinema?.library.profile
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        info.text = [active?.name, active?.server.name, "Foyer Preview   ·   Build \(build)"].compactMap { $0 }.joined(separator: "\n")
        view.add(title, mark, info)
        title.box(145, 203, 830, 103)
        mark.box(143, 531, 155, 140)
        info.box(145, 680, 630, 178)
        let scroller = UIScrollView()
        scroller.box(890, 100, 914, 890)
        view.addSubview(scroller)
        var y: CGFloat = 66
        for account in scene.accounts {
            let item = Action(account.name + "  ·  " + account.server.name,
                              account.id == active?.id ? "checkmark.circle.fill" : "person.crop.circle")
            item.box(38, y, 693, 83)
            scroller.addSubview(item)
            if landing == nil || account.id == active?.id { landing = item }
            item.invoke = { [weak self, weak scene] in
                if account.id == active?.id { self?.back() }
                else { scene?.connect(account, check: true) }
            }
            let remove = Action("", "rectangle.portrait.and.arrow.right", id: "signOut")
            remove.accessibilityLabel = "Sign out \(account.name) on this TV"
            remove.box(764, y, 93, 83)
            remove.invoke = { [weak self] in self?.confirm(account) }
            scroller.addSubview(remove)
            y += 114
        }
        let add = Action("Add a profile", "plus", id: "addProfile")
        add.invoke = { [weak self, weak scene] in if let scene { self?.push(SignIn(scene)) } }
        if landing == nil { landing = add }
        add.box(38, y, 693, 83)
        let about = Action("About Foyer", "info.circle")
        about.box(38, y+114, 693, 83)
        about.invoke = { [weak self] in self?.push(Reading.notices()) }
        scroller.add(add, about)
        scroller.contentSize = CGSize(width: 914, height: y + 256)
        acceptBack = (navigationController?.viewControllers.count ?? 1) > 1
    }

    private func confirm(_ account: Account) {
        let prompt = UIAlertController(title: "Sign out \(account.name)?",
            message: "This removes the saved sign-in and any unsynced viewing progress for \(account.server.name) on this TV.",
            preferredStyle: .alert)
        let cancel = UIAlertAction(title: "Cancel", style: .cancel)
        prompt.addAction(cancel)
        prompt.preferredAction = cancel
        prompt.addAction(UIAlertAction(title: "Sign out", style: .destructive) { [weak self] _ in
            do { try self?.scene?.remove(account) }
            catch { self?.message("Couldn’t remove the sign-in", Problem.describe(error)) }
        })
        present(prompt, animated: true)
    }
}

final class Reading: Screen {
    private let heading, copy: String
    init(_ heading: String, _ copy: String) {
        self.heading = heading
        self.copy = copy
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        let title = Ink.text(62, .bold)
        title.text = heading
        title.box(225, 85, 1450, 94)
        let content = UITextView()
        content.text = copy
        content.isSelectable = true
        content.isScrollEnabled = true
        content.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        content.font = Ink.font(35)
        content.textColor = Ink.paper
        content.backgroundColor = .clear
        content.box(219, 213, 1470, 772)
        view.add(title, content)
        landing = content
    }

    static func notices() -> Reading {
        let directory = Bundle.main.resourceURL?.appending(path: "Licenses")
        let urls = directory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        let texts = urls.sorted {
            ($0.lastPathComponent == "Readme.txt" ? "" : $0.lastPathComponent) <
                ($1.lastPathComponent == "Readme.txt" ? "" : $1.lastPathComponent)
        }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        return Reading("About Foyer", texts.joined(separator: "\n\n"))
    }
}
