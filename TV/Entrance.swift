import UIKit

final class EntranceScreen: Screen, UITextFieldDelegate {
    private let server = UITextField()
    private let user = UITextField()
    private let password = UITextField()
    private let panel = Plane()
    private let message = UILabel()
    private var goBack: (() -> Void)?
    private var fields: [UIView] = []
    private var follow: [UITextField:UIView] = [:]
    private var attempt: UUID?
    private var working: Entrance?

    override func viewDidLoad() {
        super.viewDidLoad()
        setup(server, "Server address", type: .URL)
        setup(user, "Username", type: .default)
        setup(password, "Password", type: .default)
        password.isSecureTextEntry = true
        user.textContentType = .username
        password.textContentType = .password
        address()
    }

    private func setup(_ field: UITextField, _ name: String, type: UIKeyboardType) {
        field.delegate = self
        field.accessibilityLabel = name
        field.accessibilityIdentifier = name
        field.placeholder = name
        field.keyboardType = type
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.font = Ink.font(35, .medium)
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard let target = follow[textField] else { return }
        Task { @MainActor [weak self, weak target] in
            guard let self, let target, target.isDescendant(of: panel) else { return }
            focus(target)
        }
    }

    override var interceptBack: Bool { goBack != nil }

    override func back() -> Bool {
        if let goBack { goBack(); return true }
        return super.back()
    }

    private func button(_ name: String, _ id: String, detail: String? = nil,
                        _ onPress: @escaping (EntranceScreen) -> Void) -> Command {
        Command(name, id, detail: detail) { [weak self] in
            if let self { onPress(self) }
        }
    }

    private func draw(_ heading: String, caption: String = "Foyer", explanation: String,
                      code: String? = nil, error: Error? = nil, actions: [UIView],
                      target: UIView? = nil, previous: (() -> Void)? = nil) {
        job?.cancel()
        attempt = nil
        goBack = previous
        updateBackKey()
        follow = [:]
        resetStage()
        panel.subviews.forEach { $0.removeFromSuperview() }
        stage.place(Tint.room(), 0, 0, 1920, 1080)
        let words = stage.place(Plane(), 130, 0, 805, 800)
        words.line(caption, 0, 0, 805, 45, 34, weight: .medium, color: Ink.warm)
        let title = words.fitted(heading, 0, 56, 805, 98, lines: 3, weight: .bold, title: true)
        let note = words.fitted(explanation, 0, title.frame.maxY + 18, 788, 35, lines: 6)
        var height = note.frame.maxY
        if let code {
            let digits = words.line(code, 0, height + 12, 805, 148, 105, weight: .bold)
            digits.font = .monospacedDigitSystemFont(ofSize: 106, weight: .bold)
            digits.accessibilityIdentifier = "Quick Connect code"
            digits.accessibilityLabel = code.filter(\.isNumber).map(String.init).joined(separator: " ")
            digits.adjustsFontSizeToFitWidth = true
            height = digits.frame.maxY
        }
        if let error {
            let label = words.fitted(Failure.message(error), 0, height + 22, 787, 33,
                                     lines: 6, weight: .semibold, color: Ink.warm)
            label.accessibilityIdentifier = "Connection problem"
            height = label.frame.maxY
        }
        words.frame = CGRect(x: 130, y: (1080 - height)/2, width: 805, height: height)
        fields = actions
        let total = CGFloat(actions.count) * 112 - 16
        stage.place(panel, 1035, (1080 - total) / 2, 745, total)
        for (i, element) in actions.enumerated() {
            panel.place(element, 0, CGFloat(i)*112, 745, 96)
            if let field = element as? UITextField, i+1 < actions.count { follow[field] = actions[i+1] }
        }
        focus(target ?? actions.first)
    }

    private func perform(_ action: @escaping @MainActor (EntranceScreen, UUID) async -> Void) {
        let token = UUID()
        attempt = token
        job = Task { [weak self] in
            guard let self, valid(token) else { return }
            await action(self, token)
        }
    }

    private func valid(_ token: UUID) -> Bool {
        !Task.isCancelled && attempt == token && navigationController?.topViewController === self
    }

    func address(error: Error? = nil) {
        loadViewIfNeeded()
        working = nil
        password.text = ""
        var actions: [UIView] = [server, button("Connect", "Connect") { $0.connect() }]
        if navigation?.access != nil { actions.append(button("Cancel", "Cancel") { _ = $0.back() }) }
        draw("Server address", explanation: "Enter the address you use to open Jellyfin. You can also use a local address at home.",
             error: error, actions: actions)
    }

    private func connect() {
        do {
            let candidate = try Server(server.text ?? "")
            if candidate.unencrypted {
                draw("Connect at home?", caption: candidate.display,
                     explanation: "This connection isn’t encrypted. Other people on the network could see your sign-in and what you watch. Continue only on a network you trust.",
                     actions: [button("Edit address", "Edit address") { $0.address() },
                               button("Connect anyway", "Continue locally") { $0.visit(candidate) }],
                     previous: { [weak self] in self?.address() })
            } else { visit(candidate) }
        } catch { address(error: error) }
    }

    private func visit(_ address: Server, expecting: String? = nil) {
        draw("Connecting…", caption: address.display, explanation: "Checking your Jellyfin server.",
             actions: [button("Cancel", "Cancel") { $0.address() }],
             previous: { [weak self] in self?.address() })
        perform { page, id in
            do {
                let info = try await Entrance.visit(address, expecting: expecting)
                guard page.valid(id) else { return }
                page.working = info
                page.offer(info)
            } catch {
                if page.valid(id) { page.address(error: error) }
            }
        }
    }

    private func offer(_ login: Entrance) {
        draw("Sign in", caption: login.name, explanation: "Checking for Quick Connect…",
             actions: [button("Use a password", "Use password") { $0.credentials(login) },
                       button("Back", "Back") { $0.address() }],
             previous: { [weak self] in self?.address() })
        perform { page, id in
            do {
                let code = try await login.quickConnect()
                guard page.valid(id) else { return }
                if let code { page.display(code, on: login) }
                else { page.credentials(login) }
            } catch {
                if page.valid(id) { page.retry(login, error: error) }
            }
        }
    }

    private func display(_ challenge: Code, on login: Entrance) {
        let value = challenge.Code
        let readable = String(value.prefix(value.count/2)) + " " + String(value.suffix(value.count - value.count/2))
        draw("Quick Connect", caption: login.name,
             explanation: "On a device signed in to \(login.name), open Jellyfin settings. Choose Quick Connect and enter this code.",
             code: readable, actions: [button("Use a password", "Use password") { $0.credentials(login) },
                                       button("Back", "Back") { $0.address() }],
             previous: { [weak self] in self?.address() })
        perform { page, id in
            do {
                var misses = 0
                for _ in 0..<58 {
                    try await Task.sleep(for: .seconds(2))
                    guard page.valid(id) else { return }
                    do {
                        if let account = try await login.check(challenge) {
                            try page.finish(account, token:id)
                            return
                        }
                        misses = 0
                    } catch let failure as Failure where [.offline,.unavailable,.busy].contains(failure) && misses < 2 {
                        misses += 1
                    }
                }
                if page.valid(id) { page.retry(login, error: nil) }
            } catch {
                if page.valid(id) { page.retry(login, error: (error as? Failure) == .missing ? nil : error) }
            }
        }
    }

    private func retry(_ login: Entrance, error: Error?) {
        draw(error == nil ? "That code expired" : "Couldn’t sign in", caption: login.name,
             explanation: "Get a new code or use your Jellyfin password.", error: error,
             actions: [button("Get a new code", "New code") { $0.offer(login) },
                       button("Use a password", "Use password") { $0.credentials(login) },
                       button("Back", "Back") { $0.address() }],
             previous: { [weak self] in self?.address() })
    }

    private func credentials(_ login: Entrance, error: Error? = nil) {
        password.text = ""
        draw("Sign in to\n\(login.name)", caption: login.connection.server.display,
             explanation: "Use the same username and password you use in Jellyfin.", error: error,
             actions: [user, password, button("Sign in", "Sign in") { $0.passwordSignIn(login) },
                       button("Back", "Back") { $0.address() }],
             target: error == nil ? user : password, previous: { [weak self] in self?.address() })
    }

    private func passwordSignIn(_ login: Entrance) {
        let name = (user.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { focus(user); return }
        let secret = password.text ?? ""
        password.text = ""
        draw("Signing in…", caption: login.name, explanation: "Opening your library.",
             actions: [button("Cancel", "Cancel") { $0.credentials(login) }],
             previous: { [weak self] in self?.credentials(login) })
        perform { page, id in
            do {
                let account = try await login.signIn(name: name, password: secret)
                try page.finish(account, token: id)
            } catch {
                if page.valid(id) { page.credentials(login, error: error) }
            }
        }
    }

    private func finish(_ account: Account, token: UUID) throws {
        guard valid(token), let navigation else {
            Task { await account.library().signOut() }
            return
        }
        do { try navigation.enter(account, save: true) }
        catch {
            Task { await account.library().signOut() }
            throw error
        }
    }

    func again(_ previous: Account) {
        loadViewIfNeeded()
        server.text = previous.server.display
        user.text = previous.viewer.Name
        visit(previous.server, expecting: previous.serverID)
    }

    func restricted(_ account: Account) {
        loadViewIfNeeded()
        server.text = account.server.display
        draw("Viewing isn’t available", caption:account.name, explanation:Failure.accessMessage,
             actions:[button("Try again","Try again") { $0.restore(account) },
                      button("Switch viewer","Switch viewer") { $0.again(account) },
                      button("Change server","Change server") { $0.address() }])
    }

    func restore(_ account: Account) {
        loadViewIfNeeded()
        server.text = account.server.display
        // A Select meant to launch Foyer must never activate Change server.
        job?.cancel()
        goBack = nil
        updateBackKey()
        resetStage()
        stage.place(ViewerCheck(),0,0,1920,1080)
        perform { page, id in
            do {
                try await account.library().verify()
                guard page.valid(id) else { return }
                try page.navigation?.enter(account, save: false)
            } catch {
                guard page.valid(id) else { return }
                if (error as? Failure) == .expired { page.again(account); return }
                if (error as? Failure) == .refused { page.restricted(account); return }
                page.draw("Can’t open your library", caption: account.name, explanation: account.server.display, error: error,
                          actions: [page.button("Try again", "Try again") { $0.restore(account) },
                                    page.button("Change server", "Change server") { $0.address() }])
            }
        }
    }
}
