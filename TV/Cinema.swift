import UIKit

@main final class Application: UIResponder, UIApplicationDelegate {}

final class Cinema: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options: UIScene.ConnectionOptions) {
        guard let screen = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: screen)
        self.window = window
        let navigation = CinemaStack()
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        navigation.start()
        window.makeKeyAndVisible()
    }

    private var stack: CinemaStack? { window?.rootViewController as? CinemaStack }

    func sceneWillResignActive(_ scene: UIScene) { stack?.willPause() }
    func sceneDidEnterBackground(_ scene: UIScene) { stack?.hideLibrary() }
    func sceneDidBecomeActive(_ scene: UIScene) { stack?.returnToViewer() }
    func sceneDidDisconnect(_ scene: UIScene) { stack?.disconnect() }
}

final class CinemaStack: UINavigationController {
    private(set) var access: Library?
    private(set) var remote:RemoteListener?
    private var guardTask: Task<Void,Never>?
    private let curtain = ViewerCheck()
    private var player: Player? { viewControllers.compactMap { $0 as? Player }.last }

    private var watch:Home? { (topViewController as? Sections)?.current as? Home }

    func isViewing(_ library:Library) -> Bool {
        curtain.superview == nil && player == nil && access?.connection === library.connection
    }

    func restrictViewer() {
        if let access { restricted(access) }
    }

    func willPause() {
        watch?.stopListening()
        player?.pauseForInterruption()
    }

    func hideLibrary() {
        watch?.stopListening()
        remote?.disconnect()
        guardTask?.cancel()
        player?.suspend()
        curtain.frame = view.bounds
        view.isUserInteractionEnabled = false
        curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(curtain)
    }

    private func revealLibrary() {
        view.isUserInteractionEnabled = true
        curtain.removeFromSuperview()
        setNeedsFocusUpdate()
    }

    func returnToViewer() {
        guard curtain.superview != nil else { player?.wake(); watch?.listenForStarts(); return }
        guard let access else { revealLibrary(); return }
        monitor(access, reenter: true)
    }

    func disconnect() {
        watch?.stopListening()
        remote?.disconnect()
        guardTask?.cancel()
        player?.dispose()
        access?.connection.close()
    }

    private func monitor(_ library: Library, reenter: Bool = false) {
        guardTask?.cancel()
        guardTask = Task { [weak self] in
            var foreground = reenter
            while !Task.isCancelled {
                if !foreground { try? await Task.sleep(for:.seconds(30)) }
                guard !Task.isCancelled, self?.access?.connection === library.connection else { return }
                if !foreground, self?.player == nil { continue }
                do { try await library.verify() }
                catch {
                    guard !Task.isCancelled, let self, access?.connection === library.connection else { return }
                    if error as? Failure == .refused {
                        restricted(library)
                        return
                    }
                    if error as? Failure == .expired || error as? Failure == .identity {
                        expired()
                        return
                    }
                }
                guard !Task.isCancelled, self?.access?.connection === library.connection else { return }
                if foreground {
                    foreground = false
                    self?.revealLibrary()
                    if let current = self?.player { current.wake() }
                    else { self?.watch?.refresh(); self?.watch?.listenForStarts() }
                }
            }
        }
    }

    func start() {
        let first = EntranceScreen()
        setViewControllers([first], animated: false)
        do {
            if let account = try SignIns.saved() { first.restore(account) }
        } catch { first.address(error: error) }
    }

    func enter(_ account: Account, save: Bool) throws {
        if save { try SignIns.save(account) }
        let last = access
        let library = account.library()
        player?.dispose()
        remote?.disconnect()
        remote = RemoteListener(library)
        access = library
        monitor(library)
        setViewControllers([Sections(library)], animated: false)
        if let last, last.account.device != account.device { Task { await last.signOut() } }
    }

    func changeViewer() {
        guard let access else { return }
        let login = EntranceScreen()
        pushViewController(login, animated: false)
        login.again(access.account)
    }

    var reduceMotion: Bool {
        UIAccessibility.isReduceMotionEnabled || access.map { Preferences.forViewer($0.account).reducedMotion } == true
    }

    func changeServer() {
        pushViewController(EntranceScreen(), animated: false)
    }

    func signOut() throws {
        try SignIns.forget()
        guardTask?.cancel()
        player?.dispose()
        let old = access
        remote?.disconnect()
        remote = nil
        access = nil
        setViewControllers([EntranceScreen()], animated: false)
        if let old { Task { await old.signOut() } }
    }

    /// A valid sign-in can be outside the viewer’s allowed hours. Remove the
    /// entire protected stack, keep the Keychain entry, then verify on retry.
    private func restricted(_ library: Library) {
        guard access?.connection === library.connection else { return }
        guardTask?.cancel()
        library.connection.close()
        player?.dispose(revoked:true)
        remote?.disconnect()
        remote = nil
        access = nil
        let gate = EntranceScreen()
        setViewControllers([gate], animated:false)
        gate.restricted(library.account)
        revealLibrary()
    }

    func expired() {
        guard let old = access else { return }
        guardTask?.cancel()
        old.connection.close()
        player?.dispose(revoked: true)
        revealLibrary()
        try? SignIns.forget()
        remote?.disconnect()
        remote = nil
        access = nil
        let connect = EntranceScreen()
        setViewControllers([connect], animated: false)
        connect.again(old.account)
    }
}
