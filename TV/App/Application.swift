import UIKit

@main final class App: UIResponder, UIApplicationDelegate {}

@MainActor final class Cinema {
    let library: Library
    let history: ViewingHistory
    let images: Images
    weak var scene: Television?
    var changed: (() -> Void)?
    private var playback: Decoder?

    func renderer() throws -> Decoder {
        if let playback { return playback }
        let created = try Decoder()
        playback = created
        return created
    }

    init(_ account: Account, in scene: Television) {
        library = Library(account)
        history = ViewingHistory(library)
        images = Images(library.api)
        self.scene = scene
    }

    func close(forget: Bool) {
        changed = nil
        playback?.stop()
        playback = nil
        if forget { history.clear() }
        library.api.cancel()
        Task { await images.clear() }
    }

    func handle(_ error: Error) -> Bool {
        guard let scene, scene.cinema === self else { return true }
        if let problem = error as? Problem, problem == .expired || problem == .changed {
            scene.reconnect(problem)
            return true
        }
        return false
    }

    func open(_ item: Title, on sender: Screen) {
        sender.push(Detail(item, cinema: self))
    }
    func play(_ item: Title, on sender: Screen, restart: Bool = false, queue: [Title] = []) {
        guard item.playable else { open(item, on: sender); return }
        guard sender.presentedViewController == nil else { return }
        let player = Player(item, cinema: self, restart: restart, queue: queue)
        player.modalPresentationStyle = .fullScreen
        sender.present(player, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

final class Television: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var cinema: Cinema?
    private(set) var accounts: [Account] = []

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        self.window = window
        launch()
        window.makeKeyAndVisible()
    }

    func launch() {
        do {
            accounts = try Vault.read()
            if accounts.count == 1, let account = accounts.first {
                connect(account, check: true)
            } else if accounts.isEmpty {
                show(SignIn(self))
            } else { show(Profiles(self)) }
        } catch { blocked(error) }
    }

    private var replacement: UIViewController?
    private var transferringFocus = false

    func show(_ root: UIViewController) {
        replacement = root
        guard !transferringFocus, let window else { return }
        // A 401 can arrive while a detail push is transferring focus. Coalesce
        // changes until the transition ends so a loading page cannot win a race
        // against the final destination.
        let previous = window.rootViewController
        let transition = previous?.presentedViewController?.transitionCoordinator ?? previous?.transitionCoordinator
        if let transition {
            transferringFocus = true
            if transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                self?.mount()
            }) { return }
        }
        mount()
    }

    private func mount() {
        transferringFocus = false
        guard let window, let root = replacement else { return }
        replacement = nil
        let stack = UINavigationController(rootViewController: root)
        stack.setNavigationBarHidden(true, animated: false)
        window.rootViewController = stack
        window.makeKeyAndVisible()
        window.setNeedsFocusUpdate()
        window.updateFocusIfNeeded()
        Task { @MainActor [weak window, weak stack] in
            await Task.yield()
            guard let window, let stack, window.rootViewController === stack else { return }
            stack.setNeedsFocusUpdate()
            stack.updateFocusIfNeeded()
        }
    }

    private func blocked(_ error: Error) {
        let status = WaitScreen()
        status.fail(error, retry: { [weak self] in self?.launch() })
        show(status)
    }

    func save(_ account: Account) throws {
        var next = try Vault.read()
        next.removeAll { $0.id == account.id }
        next.insert(account, at: 0)
        try Vault.write(next)
        accounts = next
        connect(account, check: false)
    }

    func connect(_ account: Account, check: Bool) {
        cinema?.close(forget: false)
        let session = Cinema(account, in: self)
        cinema = session
        if check {
            let status = WaitScreen()
            show(status)
            status.connect = Task { [weak self, weak status] in
                do {
                    try await session.library.validate()
                    guard let self, cinema === session else { return }
                    show(Home(session))
                } catch {
                    guard let self, cinema === session, !session.handle(error) else { return }
                    status?.fail(error, retry: { [weak self] in self?.connect(account, check: true) },
                                 other: { [weak self] in self?.profiles() })
                }
            }
        } else { show(Home(session)) }
    }

    func profiles() {
        cinema?.close(forget: false)
        cinema = nil
        show(Profiles(self))
    }

    func reconnect(_ reason: Problem) {
        guard let account = cinema?.library.profile else { return }
        cinema?.close(forget: false)
        cinema = nil
        show(SignIn(self, previous: account.server, note: reason.explanation))
    }

    func remove(_ account: Account) throws {
        let kept = try Vault.read().filter { $0.id != account.id }
        try Vault.write(kept)
        accounts = kept
        let revoked = Library(account)
        if let cinema, cinema.library.profile.id == account.id {
            cinema.close(forget: true)
            self.cinema = nil
        } else { ViewingHistory(revoked).clear() }
        if accounts.isEmpty { show(SignIn(self)) } else { profiles() }
        Task { [weak self] in
            do { try await revoked.logout() }
            catch {
                guard let stack = self?.window?.rootViewController as? UINavigationController else { return }
                (stack.topViewController as? Screen)?.message("Signed out on this TV",
                    "The server didn’t confirm the sign-out. You can remove this session in Jellyfin.")
            }
        }
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        let stack = window?.rootViewController as? UINavigationController
        (stack?.presentedViewController as? Player)?.returned()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        let nav = window?.rootViewController as? UINavigationController
        (nav?.presentedViewController as? Player)?.suspend()
        (nav?.topViewController?.presentedViewController as? Player)?.suspend()
    }
}

final class WaitScreen: Screen {
    var connect: Task<Void, Never>?
    private let titleLine = Ink.text(48, .bold, lines: 2)
    private let retry = Action("Try again", "arrow.clockwise")
    private let other = Action("Other profiles", "person.2")

    override func viewDidLoad() {
        super.viewDidLoad()
        acceptBack = false
        titleLine.textAlignment = .center
        titleLine.text = "Connecting to Jellyfin…"
        retry.isHidden = true
        other.isHidden = true
        view.add(titleLine, retry, other)
        titleLine.box(310, 357, 1300, 144)
        retry.box(760, 550, 400, 76)
        other.box(760, 653, 400, 76)
    }

    func fail(_ error: Error, retry action: @escaping () -> Void, other alternate: (() -> Void)? = nil) {
        loadViewIfNeeded()
        titleLine.text = Problem.describe(error)
        retry.invoke = action
        other.invoke = alternate
        retry.isHidden = false
        other.isHidden = alternate == nil
        focus(retry)
    }
}
