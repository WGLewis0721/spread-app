import Capacitor
import UIKit
import SwiftUI
import SpreadNativeV2
import WebKit

/// Keep the original WebKit planner alive as the sole engine and persistence owner.
/// SwiftUI owns presentation only. Backup/restore remains the established React workflow.
final class SpreadBridgeViewController: CAPBridgeViewController {
    private var nativeHost: UIHostingController<SpreadLiveRoot>?
    fileprivate var isShowingNative: Bool { nativeHost != nil }
    private var planner: LivePlanner?
    private var startup: Task<Void, Never>?
    private var resumeButton: UIButton?
    private var readyHandler: PlannerReadyHandler?

    #if DEBUG && targetEnvironment(simulator)
    override func webViewConfiguration(for instanceConfiguration: InstanceConfiguration) -> WKWebViewConfiguration {
        let configuration = super.webViewConfiguration(for: instanceConfiguration)
        if ProcessInfo.processInfo.environment["SPREAD_RITUAL_AUDIT_FIXTURE"] != nil {
            configuration.websiteDataStore = .nonPersistent()
        }
        return configuration
    }
    #endif

    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(SpreadCloudPlugin())
        bridge?.registerPluginInstance(SpreadLifeFilesPlugin())
        let handler = PlannerReadyHandler(owner: self)
        readyHandler = handler
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "spreadPlannerReady")
        webView?.configuration.userContentController.add(handler, name: "spreadPlannerReady")
        #if DEBUG && targetEnvironment(simulator)
        // Capacitor installs its content controller after webViewConfiguration.
        // Register the seed here, on that controller, before the first document loads.
        if let fixture = ProcessInfo.processInfo.environment["SPREAD_RITUAL_AUDIT_FIXTURE"],
           let encoded = try? JSONEncoder().encode(fixture), let literal = String(data: encoded, encoding: .utf8) {
            let mirrorNamespace = UUID().uuidString
            let firstWeekFixture = ProcessInfo.processInfo.environment["SPREAD_FIRST_WEEK_AUDIT"] == "1"
            let script = """
            if (location.protocol === 'capacitor:' && location.hostname === 'localhost') {
              localStorage.setItem('spread.v1', \(literal));
              window.__SpreadAuditMirrorNamespace = '\(mirrorNamespace)';
              if (\(firstWeekFixture)) {
                localStorage.setItem('spread.profiles', JSON.stringify([
                  { id: 'first-week-audit', name: 'Me', store: 'spread.v1', theme: 'system', accent: null }
                ]));
                localStorage.setItem('spread.profile', 'first-week-audit');
              }
            }
            """
            webView?.configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        #endif
        #if DEBUG
        let launchArguments = ProcessInfo.processInfo.arguments
        if launchArguments.contains("-SpreadDisableMirror") {
            webView?.configuration.userContentController.addUserScript(WKUserScript(source: "window.__SpreadDisableMirror = true;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // Debug-only fault injection for the installed-app failed-save test. The first localStorage
        // write of a planner key whose value contains the marker throws QuotaExceededError, exactly
        // what a full disk does. Later writes pass, so the real "Retry saving" path can recover.
        if let index = launchArguments.firstIndex(of: "-SpreadFailSaveMarker"), launchArguments.indices.contains(index + 1),
           let encoded = try? JSONEncoder().encode(launchArguments[index + 1]), let literal = String(data: encoded, encoding: .utf8) {
            let script = """
            (function () {
              var marker = \(literal), left = 1, proto = Storage.prototype, original = proto.setItem;
              proto.setItem = function (key, value) {
                if (left > 0 && String(key).indexOf('spread') === 0 && String(value).indexOf(marker) !== -1) {
                  left -= 1;
                  throw new DOMException('The quota has been exceeded.', 'QuotaExceededError');
                }
                return original.apply(this, arguments);
              };
            })();
            """
            webView?.configuration.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        #endif
        startup = Task { @MainActor [weak self] in
            for _ in 0..<60 {
                guard let self, !Task.isCancelled else { return }
                if let webView = self.webView {
                    let ready = try? await webView.callAsyncJavaScript(
                        "return Boolean(window.SpreadNativeHost)", arguments: [:], in: nil, contentWorld: .page)
                    if ready as? Bool == true {
                        self.openNative()
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            // The web recovery surface is available if the native engine cannot start.
            guard let self, !Task.isCancelled, self.nativeHost == nil else { return }
            self.webView?.accessibilityElementsHidden = false
            (self.parent as? SpreadContainerViewController)?.removeStartupCover()
        }
    }
    @MainActor fileprivate func engineChanged() {
        if nativeHost != nil { Task { await planner?.refresh() } }
        else { openNative() }
    }
    @MainActor fileprivate func openNative() {
        guard nativeHost == nil, let webView, let stage = parent else { return }
        let model = planner ?? LivePlanner { [weak webView] message in
            guard let webView else { throw NSError(domain: "Spread", code: 2) }
            let value = try await webView.callAsyncJavaScript(
                "if (!window.SpreadNativeHost) throw new Error('Planner unavailable'); return await window.SpreadNativeHost.exchange(message);",
                arguments: ["message": message], in: nil, contentWorld: .page)
            guard let text = value as? String else { throw NSError(domain: "Spread", code: 3) }
            return text
        }
        webView.endEditing(true)
        webView.accessibilityElementsHidden = true
        webView.isUserInteractionEnabled = false
        planner = model
        // Inherit the container's appearance. It owns the user's override for both UIKit and SwiftUI.
        let host = UIHostingController(rootView: SpreadLiveRoot(planner: model, recovery: { [weak self] in self?.openRecovery() }))
        host.view.backgroundColor = .clear
        stage.addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        stage.view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: stage.view.topAnchor), host.view.bottomAnchor.constraint(equalTo: stage.view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: stage.view.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: stage.view.trailingAnchor)
        ])
        host.didMove(toParent: stage)
        nativeHost = host
        (stage as? SpreadContainerViewController)?.removeStartupCover()
        stage.setNeedsStatusBarAppearanceUpdate()
        resumeButton?.removeFromSuperview()
    }
    @MainActor private func openRecovery() {
        webView?.accessibilityElementsHidden = false
        webView?.isUserInteractionEnabled = true
        nativeHost?.willMove(toParent: nil)
        nativeHost?.view.removeFromSuperview()
        nativeHost?.removeFromParent()
        nativeHost = nil
        parent?.setNeedsStatusBarAppearanceUpdate()
        let button = UIButton(type: .system)
        button.setTitle("Return to native Spread", for: .normal)
        button.backgroundColor = .secondarySystemBackground
        button.layer.cornerRadius = 12
        button.addTarget(self, action: #selector(resumeNative), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        let stage = parent?.view ?? view!
        stage.addSubview(button)
        NSLayoutConstraint.activate([
            button.bottomAnchor.constraint(equalTo: stage.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            button.centerXAnchor.constraint(equalTo: stage.centerXAnchor), button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
        ])
        resumeButton = button
    }
    @objc private func resumeNative() { openNative() }
    deinit { startup?.cancel() }
}

private final class PlannerReadyHandler: NSObject, WKScriptMessageHandler {
    weak var owner: SpreadBridgeViewController?
    init(owner: SpreadBridgeViewController) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView?.url?.scheme == "capacitor", message.webView?.url?.host == "localhost" else { return }
        Task { @MainActor [weak self] in self?.owner?.engineChanged() }
    }
}

/// Capacitor's root view is WKWebView. Native UI must be a sibling, never its descendant.
final class SpreadContainerViewController: UIViewController {
    @objc private func updateAppearance() {
        // Keep one appearance owner. A second preferredColorScheme on the SwiftUI root can leave
        // the hosting presentation forced to Light when the container returns to System.
        let stored = UserDefaults.standard.string(forKey: Spread.appearancePreferenceKey)
        let style: UIUserInterfaceStyle = stored == "dark" ? .dark : (stored == "light" ? .light : .unspecified)
        guard overrideUserInterfaceStyle != style else { return }
        overrideUserInterfaceStyle = style
        setNeedsStatusBarAppearanceUpdate()
    }

    private let engine = SpreadBridgeViewController()
    private let startupCover = UIView()

    fileprivate func removeStartupCover() {
        startupCover.removeFromSuperview()
    }

    /// The native planner's status bar follows the same resolved appearance as its canvas.
    override var preferredStatusBarStyle: UIStatusBarStyle {
        guard engine.isShowingNative else { return engine.preferredStatusBarStyle }
        return traitCollection.userInterfaceStyle == .dark ? .lightContent : .darkContent
    }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            setNeedsStatusBarAppearanceUpdate()
        }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        // The same calm canvas as the SwiftUI root and the launch screen, so launch never flashes gray.
        view.backgroundColor = Spread.canvasUIColor
        updateAppearance()
        NotificationCenter.default.addObserver(self, selector: #selector(updateAppearance), name: UserDefaults.didChangeNotification, object: nil)
        addChild(engine)
        engine.view.translatesAutoresizingMaskIntoConstraints = false
        engine.view.accessibilityElementsHidden = true
        view.addSubview(engine.view)
        NSLayoutConstraint.activate([
            engine.view.topAnchor.constraint(equalTo: view.topAnchor),
            engine.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            engine.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            engine.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        engine.didMove(toParent: self)
        // The web engine can draw before the native root has resolved first-run routing.
        startupCover.frame = view.bounds
        startupCover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        startupCover.backgroundColor = Spread.canvasUIColor
        view.addSubview(startupCover)
    }
}

@objc(SpreadLifeFilesPlugin)
final class SpreadLifeFilesPlugin: CAPPlugin, CAPBridgedPlugin {
    let identifier = "SpreadLifeFilesPlugin"
    let jsName = "SpreadLifeFiles"
    let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "read", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "install", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "rollback", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "finish", returnType: CAPPluginReturnPromise)
    ]
    @objc func read(_ call: CAPPluginCall) {
        do {
            guard let profile = call.getString("profileId"), let task = call.getString("taskId"),
                  let object = call.getObject("file") else { throw NSError(domain: "SpreadFiles", code: 1) }
            let file = try JSONDecoder().decode(NativeManagedFile.self, from: JSONSerialization.data(withJSONObject: object))
            call.resolve(["base64": try LifeAttachmentStore.read(profile: profile, task: task, file: file)])
        } catch { call.reject("The file is unavailable or damaged.", nil, error) }
    }
    @objc func install(_ call: CAPPluginCall) {
        do {
            guard let entries = call.getArray("entries") else { throw NSError(domain: "SpreadFiles", code: 2) }
            let decoded = try JSONDecoder().decode([LifeAttachmentStore.ArchiveEntry].self, from: JSONSerialization.data(withJSONObject: entries))
            call.resolve(["transaction": try LifeAttachmentStore.install(decoded)])
        } catch { call.reject("File recovery failed. No planner changes were applied.", nil, error) }
    }
    @objc func rollback(_ call: CAPPluginCall) {
        do {
            guard let token = call.getString("transaction") else { throw NSError(domain: "SpreadFiles", code: 3) }
            try LifeAttachmentStore.rollback(token); call.resolve()
        } catch { call.reject("File recovery cleanup failed.", nil, error) }
    }
    @objc func finish(_ call: CAPPluginCall) {
        guard let token = call.getString("transaction") else { call.reject("Missing recovery transaction."); return }
        LifeAttachmentStore.finish(token); call.resolve()
    }
}
