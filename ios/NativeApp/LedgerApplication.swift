import LedgerUI
import SwiftUI
import UIKit

@main
@MainActor final class LedgerApplication: UIResponder, UIApplicationDelegate {
    // There is one active database per process, including scene reconnections.
    let launch = LedgerLaunch()
}

@MainActor final class LedgerSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var launch: LedgerLaunch?

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene,
            let app = UIApplication.shared.delegate as? LedgerApplication
        else { return }
        let launch = app.launch
        self.launch = launch
        if let item = connectionOptions.shortcutItem {
            _ = launch.open(item)
        } else if let url = connectionOptions.urlContexts.first?.url {
            _ = launch.open(url)
        }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = UIHostingController(rootView: LedgerRoot(launch: launch))
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        launch?.setActive(true)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        launch?.setActive(false)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        launch?.setActive(false)
        window = nil
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        if let url = contexts.first?.url { _ = launch?.open(url) }
    }

    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(launch?.open(shortcutItem) ?? false)
    }
}
