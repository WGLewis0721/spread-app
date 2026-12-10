import UIKit
import Capacitor
import SpreadNativeV2
import UserNotifications

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    @MainActor private static var lastNotificationDelivery: [String: Date] = [:]
    #if DEBUG
    func sceneDidBecomeActive(_ scene: UIScene) {
        SpreadCaptureProbeLauncher.startIfRequested()
        SpreadCalendarProbeLauncher.startIfRequested()
    }
    #endif
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        if let response = connectionOptions.notificationResponse {
            Self.handleNotificationResponse(response)
        }
        #if DEBUG && targetEnvironment(simulator)
        // Seed a pending notification tap before the native planner starts loading.
        if ProcessInfo.processInfo.environment["SPREAD_RITUAL_AUDIT_FIXTURE"] != nil,
           let identifier = ProcessInfo.processInfo.environment["SPREAD_AUDIT_DAILY_RITUAL"] {
            Self.handleNotificationTap(identifier: identifier, deliveredAt: Date())
        }
        #endif


        window = UIWindow(windowScene: windowScene)
        applyAppearance()
        NotificationCenter.default.addObserver(self, selector: #selector(appearanceDefaultsChanged),
                                               name: UserDefaults.didChangeNotification, object: nil)
        // The obsolete debug fixture preview was removed; both Debug and Release launch the real native host.
        window?.rootViewController = SpreadContainerViewController()
        window?.makeKeyAndVisible()

        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)
        for context in connectionOptions.urlContexts { handleWidgetURL(context.url) }
    }

    @objc nonisolated private func appearanceDefaultsChanged() {
        Task { @MainActor [weak self] in self?.applyAppearance() }
    }

    private func applyAppearance() {
        guard let window else { return }
        let style: UIUserInterfaceStyle
        switch UserDefaults.standard.string(forKey: Spread.appearancePreferenceKey) {
        case "light": style = .light
        case "dark": style = .dark
        default: style = .unspecified
        }
        // The window also supplies traits to presentation controllers for sheets and covers.
        if window.overrideUserInterfaceStyle != style {
            window.overrideUserInterfaceStyle = style
        }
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
    static func handleNotificationResponse(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        handleNotificationTap(identifier: response.notification.request.identifier, deliveredAt: response.notification.date)
    }

    @MainActor
    private static func handleNotificationTap(identifier: String, deliveredAt: Date) {
        let ritual = SpreadDailyRitual(rawValue: identifier)
        guard ritual != nil || identifier == "spread.focus.finished",
              lastNotificationDelivery[identifier] != deliveredAt else { return }
        // A cold tap can arrive via both the connection options and the notification delegate.
        lastNotificationDelivery[identifier] = deliveredAt
        if let ritual {
            UserDefaults.standard.set(ritual.rawValue, forKey: "native.notification.openRitual")
            NotificationCenter.default.post(name: Notification.Name("SpreadOpenDailyRitual"), object: nil)
        } else {
            requestFocus()
        }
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
