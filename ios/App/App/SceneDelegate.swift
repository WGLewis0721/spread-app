import UIKit
import Capacitor
import SpreadNativeV2
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    #if DEBUG
    func sceneDidBecomeActive(_ scene: UIScene) {
        SpreadCaptureProbeLauncher.startIfRequested()
        SpreadCalendarProbeLauncher.startIfRequested()
    }
    #endif
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        #if DEBUG && targetEnvironment(simulator)
        // Seed a pending notification tap before the native planner starts loading.
        if ProcessInfo.processInfo.environment["SPREAD_RITUAL_AUDIT_FIXTURE"] != nil,
           let id = ProcessInfo.processInfo.environment["SPREAD_AUDIT_DAILY_RITUAL"],
           let ritual = SpreadDailyRitual(rawValue: id) {
            Self.requestDailyRitual(ritual)
        }
        #endif


        window = UIWindow(windowScene: windowScene)
        // The obsolete debug fixture preview was removed; both Debug and Release launch the real native host.
        window?.rootViewController = SpreadContainerViewController()
        window?.makeKeyAndVisible()

        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)
        for context in connectionOptions.urlContexts { handleWidgetURL(context.url) }
    }

    private func handleWidgetURL(_ url: URL) {
        guard url.scheme == "spread" else { return }
        if url.host == "today" {
            Self.requestToday()
        } else if url.host == "focus" {
            Self.requestFocus()
        } else if url.host == "life" {
            // spread://life?card=<id> opens that Life card. A missing or empty id is ignored.
            let card = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "card" })?.value
            guard let card, !card.isEmpty else { return }
            UserDefaults.standard.set(card, forKey: "native.widget.openLifeCard")
            NotificationCenter.default.post(name: Notification.Name("SpreadOpenLifeCard"), object: nil)
        }
    }

    @MainActor
    static func requestToday() {
        UserDefaults.standard.set(true, forKey: "native.widget.openToday")
        NotificationCenter.default.post(name: Notification.Name("SpreadOpenToday"), object: nil)
    }

    @MainActor
    static func requestDailyRitual(_ ritual: SpreadDailyRitual) {
        UserDefaults.standard.set(ritual.rawValue, forKey: "native.notification.openRitual")
        NotificationCenter.default.post(name: Notification.Name("SpreadOpenDailyRitual"), object: nil)
    }

    @MainActor
    static func requestFocus() {
        UserDefaults.standard.set(true, forKey: "native.widget.openFocus")
        NotificationCenter.default.post(name: Notification.Name("SpreadOpenFocus"), object: nil)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts { handleWidgetURL(context.url) }
        SceneDelegateProxy.shared.scene(scene, openURLContexts: URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        SceneDelegateProxy.shared.scene(scene, continue: userActivity)
    }
}
