import UIKit

final class SignIn: Screen, UITextFieldDelegate {
    private weak var scene: Television?
    private let titleLine = Ink.text(65, .bold)
    private let intro = Ink.text(33, .medium, Ink.soft, lines: 3)
    private let host = UITextField()
    private let username = UITextField()
    private let password = UITextField()
    private let code = Ink.text(108, .bold)
    private let submit = Action("Continue", "arrow.right", id: "connect")
    private let alternate = Action("Use name and password", id: "method")
    private let profiles = Action("Choose a profile", "person.2")
    private let note = Ink.text(28, .medium, Ink.light, lines: 3)
    private var api: Connection?
    private var info: Connection.Info?
    private var step: Step = .address
    private var work: Task<Void, Never>?
    private enum Step { case address, quick, password }

    init(_ scene: Television, previous: Server? = nil, note reason: String? = nil) {
        self.scene = scene
        super.init(nibName: nil, bundle: nil)
        host.text = previous?.url.absoluteString
        note.text = reason
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        let wash = Shade([UIColor(red: 0.21, green: 0.095, blue: 0.105, alpha: 1), Ink.canvas],
                         stops: [0, 0.62])
        wash.frame = view.bounds
        wash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let mark = Threshold()
        let word = Ink.text(76, .bold)
        word.text = "Foyer"
        view.add(wash, mark, word, titleLine, intro, host, username, password, code, submit, alternate, profiles, note)
        mark.box(265, 290, 330, 322)
        word.textAlignment = .center
        word.box(160, 648, 540, 100)
        setup(host, "Server address", type: .URL)
        setup(username, "Username", type: .default)
        setup(password, "Password", type: .default)
        password.isSecureTextEntry = true
        password.textContentType = .password
        username.textContentType = .username
        code.accessibilityIdentifier = "accountCode"
        code.font = .monospacedDigitSystemFont(ofSize: 106, weight: .bold)
        titleLine.box(807, 186, 982, 95)
        intro.box(811, 303, 890, 132)
        host.box(810, 464, 907, 78)
        username.box(810, 444, 907, 78)
        password.box(810, 555, 907, 78)
        code.box(807, 444, 923, 124)
        note.box(812, 885, 906, 124)
        profiles.box(810, 690, 365, 72)
        submit.primary = true
        submit.invoke = { [weak self] in self?.proceed() }
        alternate.invoke = { [weak self] in
            guard let self else { return }
            if step == .quick { presentStep(.password) } else { startQuick() }
        }
        profiles.invoke = { [weak self] in self?.scene?.profiles() }
        presentStep(.address, clear: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if step == .address { focus(host) }
    }

    private func setup(_ field: UITextField, _ hint: String, type: UIKeyboardType) {
        field.placeholder = hint
        field.clipsToBounds = true
        field.layer.cornerRadius = 39
        field.layer.cornerCurve = .continuous
        field.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        field.accessibilityLabel = hint
        field.accessibilityIdentifier = hint
        field.keyboardType = type
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .done
        field.delegate = self
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard presentedViewController == nil else { return }
        if textField === username { focus(password) }
        else { focus(submit) }
    }

    private func presentStep(_ choice: Step, clear: Bool = true) {
        work?.cancel()
        step = choice
        acceptBack = step != .address || (navigationController?.viewControllers.count ?? 1) > 1
        submit.isEnabled = true
        if clear { note.text = nil }
        host.isHidden = step != .address
        code.isHidden = step != .quick
        alternate.isHidden = step == .address
        password.isHidden = step != .password
        username.isHidden = password.isHidden
        profiles.isHidden = step != .address || scene?.accounts.isEmpty != false
        submit.isHidden = step == .quick
        switch step {
        case .address:
            api = nil
            info = nil
            password.text = nil
            titleLine.text = "Connect to Jellyfin"
            intro.text = "Use the address you open in a browser. At home it might look like 192.168.1.10:8096."
            submit.name("Continue", "arrow.right")
            submit.box(810, 583, 305, 76)
            focus(host)
        case .quick:
            titleLine.text = "Quick Connect"
            intro.text = "On a phone or computer signed in to \(api?.server.name ?? "Jellyfin"), open your profile, choose Quick Connect and enter this code."
            code.text = "…"
            alternate.name("Use name and password")
            alternate.box(810, 635, 500, 76)
            focus(alternate)
        case .password:
            titleLine.text = "Sign in to Jellyfin"
            intro.text = api?.server.url.absoluteString
            submit.name("Sign in", "arrow.right")
            submit.box(810, 688, 907, 76)
            alternate.name("Quick Connect")
            alternate.box(810, 790, 907, 76)
            focus(username)
        }
    }

    private func proceed() {
        guard submit.isEnabled else { return }
        if step == .address {
            do {
                let server = try Server(host.text ?? "")
                if server.unencrypted {
                    let alert = UIAlertController(title: "Unencrypted connection",
                        message: "Other people on this network may see your login and what you watch. Only continue if you trust this network and the server at \(server.name).",
                        preferredStyle: .alert)
                    let cancel = UIAlertAction(title: "Go back", style: .cancel)
                    alert.addAction(cancel)
                    alert.addAction(UIAlertAction(title: "Continue on this network", style: .default) { [weak self] _ in
                        self?.connect(server)
                    })
                    alert.preferredAction = cancel
                    present(alert, animated: true)
                } else { connect(server) }
            } catch { note.text = Problem.describe(error) }
        } else if let api, let info {
            guard let name = username.text?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
                note.text = "Enter your Jellyfin username."
                focus(username)
                return
            }
            let secret = password.text ?? ""
            submit.isEnabled = false
            note.text = "Signing in…"
            work = Task { [weak self] in
                do {
                    let account = try await api.signIn(to: info, name: name, password: secret)
                    try Task.checkCancellation()
                    try self?.scene?.save(account)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.submit.isEnabled = true
                    self?.note.text = Problem.describe(error)
                    self?.password.text = nil
                }
            }
        }
    }

    private func connect(_ server: Server) {
        let api = Connection(server)
        self.api = api
        submit.isEnabled = false
        acceptBack = true
        note.text = "Connecting…"
        work = Task { [weak self] in
            do {
                let info = try await api.info()
                let enabled: Bool = (try? await api.request("QuickConnect/Enabled")) ?? false
                guard !Task.isCancelled, let self else { return }
                self.info = info
                if enabled { startQuick() }
                else { presentStep(.password); alternate.isHidden = true }
            } catch {
                guard !Task.isCancelled, let self else { return }
                presentStep(.address)
                note.text = Problem.describe(error)
            }
        }
    }

    private func startQuick() {
        guard let api, let info else { return }
        presentStep(.quick)
        work = Task { [weak self] in
            do {
                let approval = try await api.begin()
                try Task.checkCancellation()
                self?.code.text = approval.Code
                self?.code.accessibilityLabel = approval.Code.map(String.init).joined(separator: ", ")
                for _ in 0..<90 {
                    try await Task.sleep(for: .seconds(2))
                    if try await api.authorized(approval) {
                        let account = try await api.signIn(to: info, secret: approval.Secret)
                        try Task.checkCancellation()
                        try self?.scene?.save(account)
                        return
                    }
                }
                self?.presentStep(.password)
                self?.note.text = "Foyer stopped waiting. Choose Quick Connect for a new code."
            } catch {
                guard !Task.isCancelled else { return }
                self?.presentStep(.password)
                if let problem = error as? Problem, problem == .changed || problem == .vault {
                    self?.presentStep(.address)
                    self?.note.text = problem.explanation
                } else {
                    self?.note.text = "Quick Connect is unavailable. Use your name and password."
                }
            }
        }
    }

    override func back() {
        if step != .address || api != nil { presentStep(.address) }
        else { super.back() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if view.window == nil { work?.cancel() }
    }
}

final class Threshold: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.scaleBy(x: bounds.width / 100, y: bounds.height / 100)
        context.setFillColor(Ink.signal.cgColor)
        context.fill(CGRect(x: 15, y: 7, width: 56, height: 75))
        let light = UIBezierPath()
        light.move(to: CGPoint(x: 41, y: 24))
        for p in [(71, 7), (71, 82), (99, 95), (41, 82)] {
            light.addLine(to: CGPoint(x: p.0, y: p.1))
        }
        light.close()
        Ink.paper.setFill()
        light.fill()
    }
}
