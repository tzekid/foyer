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
}

final class CinemaStack: UINavigationController {
    private(set) var access: Library?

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
        access = library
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
        let old = access
        access = nil
        setViewControllers([EntranceScreen()], animated: false)
        if let old { Task { await old.signOut() } }
    }

    func expired() {
        guard let old = access else { return }
        old.connection.close()
        access = nil
        let connect = EntranceScreen()
        setViewControllers([connect], animated: false)
        connect.again(old.account)
    }
}
