import SwiftUI
import WebKit

/// Your Instinct workspace (app.instinct.com) inside the app. Its sign-in is kept between launches
/// in the app's own web storage; this app never sees or stores your Instinct password.
enum Workspace {
    static let home = URL(string: "https://app.instinct.com/workspace")!

    /// Pages that stay in the tab: Instinct itself, plus sign-in and payment pages it opens.
    static func staysInApp(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        let allowed = ["instinct.com", "challenges.cloudflare.com", "accounts.google.com", "appleid.apple.com",
                       "login.microsoftonline.com", "github.com", "checkout.stripe.com", "duffel.com"]
        return allowed.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// Owns the web view so it (and your place in it) survives switching tabs.
@MainActor
@Observable
final class WorkspaceModel: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var loading = false
    private(set) var progress = 0.0
    private(set) var title = "Workspace"
    private(set) var failure: String?
    private var observers: [NSKeyValueObservation] = []
    private var started = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // keeps you signed in
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        webView = WKWebView(frame: .zero, configuration: config)
        // No edge-swipe back/forward: on iOS 26 those gestures hold taps back and can crash the
        // app while typing in the page (the ← → buttons do the same job).
        webView.allowsBackForwardNavigationGestures = false
        #if os(iOS)
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        #endif
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observers = [
            webView.observe(\.canGoBack) { [weak self] w, _ in Task { @MainActor in self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] w, _ in Task { @MainActor in self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading) { [weak self] w, _ in Task { @MainActor in self?.loading = w.isLoading } },
            webView.observe(\.estimatedProgress) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } },
            webView.observe(\.title) { [weak self] w, _ in Task { @MainActor in if let t = w.title, !t.isEmpty { self?.title = t } } },
        ]
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        webView.load(URLRequest(url: Workspace.home))
    }

    func goHome() { failure = nil; webView.load(URLRequest(url: Workspace.home)) }
    func reload() {
        failure = nil
        if webView.url == nil { goHome() } else { webView.reload() }
    }
    var currentURL: URL { webView.url ?? Workspace.home }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" { return .allow }
        // Only the main page is checked; embedded pieces (captcha, payment fields) load as the site wants.
        guard action.targetFrame?.isMainFrame ?? true else { return .allow }
        if Workspace.staysInApp(url) { return .allow }
        // Anything else (mailto:, tel:, other websites) opens outside the app.
        Platform.open(url)
        return .cancel
    }

    /// Links that open a new window (target=_blank, sign-in pop-ups) load right here instead.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if Workspace.staysInApp(url) { webView.load(action.request) } else { Platform.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { failure = nil }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ error: Error) {
        let e = error as NSError
        if e.code == NSURLErrorCancelled || e.code == 102 { return } // superseded navigation / handed off
        failure = e.code == NSURLErrorNotConnectedToInternet ? "You're offline. Workspace needs a connection." : e.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // Simple alerts / confirms from the site.
    #if os(iOS)
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await presentAlert(message, confirm: false)
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await presentAlert(message, confirm: true)
    }
    private func presentAlert(_ message: String, confirm: Bool) async -> Bool {
        guard let root = webView.window?.rootViewController else { return false }
        var top = root
        while let p = top.presentedViewController { top = p }
        return await withCheckedContinuation { cont in
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            if confirm { a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in cont.resume(returning: false) }) }
            a.addAction(UIAlertAction(title: "OK", style: .default) { _ in cont.resume(returning: true) })
            top.present(a, animated: true)
        }
    }
    #else
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let a = NSAlert(); a.messageText = message; a.runModal()
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let p = NSOpenPanel(); p.allowsMultipleSelection = parameters.allowsMultipleSelection; p.canChooseDirectories = parameters.allowsDirectories
        return p.runModal() == .OK ? p.urls : nil
    }
    #endif
}

#if os(iOS)
/// The web view lives in a plain container so SwiftUI never resizes or re-hosts it mid-touch.
private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        attach(to: container)
        return container
    }
    func updateUIView(_ container: UIView, context: Context) {
        if webView.superview !== container { attach(to: container) }
    }
    private func attach(to container: UIView) {
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}
#else
private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

#if os(iOS)
import SafariServices

/// iPhone: Safari's own in-app browser. It runs outside Instinct's process, so the page's keyboard
/// can't crash the app (the built-in web view hit an iOS 26 touch bug on the phone-number field),
/// and Safari AutoFill fills your number and the texted code. Sign-in is kept between launches.
@MainActor
final class SafariWorkspace: NSObject, SFSafariViewControllerDelegate {
    static let shared = SafariWorkspace()
    let container = UIViewController()
    private var safari: SFSafariViewController?

    func attach() {
        guard safari == nil else { return }
        let config = SFSafariViewController.Configuration()
        config.barCollapsingEnabled = true
        let vc = SFSafariViewController(url: Workspace.home, configuration: config)
        vc.dismissButtonStyle = .close
        vc.preferredControlTintColor = UIColor(Theme.accent)
        vc.delegate = self
        container.addChild(vc)
        vc.view.frame = container.view.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.view.addSubview(vc.view)
        vc.didMove(toParent: container)
        safari = vc
    }

    /// The ✕ button: start again from the workspace home.
    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        safari = nil
        attach()
    }
}

private struct SafariHost: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        SafariWorkspace.shared.attach()
        return SafariWorkspace.shared.container
    }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}
}

struct WorkspaceScreen: View {
    var body: some View { SafariHost() }
}
#else
struct WorkspaceScreen: View {
    @Environment(WorkspaceModel.self) private var model

    var body: some View {
        NavigationStack {
            WebViewHost(webView: model.webView)
                .ignoresSafeArea(edges: .bottom)
                // The page moves itself for the keyboard; SwiftUI resizing it too mid-tap is what crashes.
                .ignoresSafeArea(.keyboard)
                .overlay(alignment: .top) {
                    if model.loading && model.progress < 1 {
                        ProgressView(value: model.progress).progressViewStyle(.linear).tint(.accentColor)
                    }
                }
                .overlay {
                    if let f = model.failure {
                        ContentUnavailableView {
                            Label("Couldn't load Workspace", systemImage: "wifi.exclamationmark")
                        } description: { Text(f) } actions: {
                            Button("Try again") { model.reload() }.buttonStyle(.borderedProminent)
                        }
                        .background(Color.groupedBackground)
                    }
                }
                .navigationTitle("Workspace")
                .inlineTitle()
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button { model.webView.goBack() } label: { Image(systemName: "chevron.backward") }
                            .disabled(!model.canGoBack).help("Back").accessibilityLabel("Back")
                        Button { model.webView.goForward() } label: { Image(systemName: "chevron.forward") }
                            .disabled(!model.canGoForward).help("Forward").accessibilityLabel("Forward")
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { model.goHome() } label: { Image(systemName: "house") }.help("Workspace home").accessibilityLabel("Workspace home")
                        Button { model.loading ? model.webView.stopLoading() : model.reload() } label: { Image(systemName: model.loading ? "xmark" : "arrow.clockwise") }
                            .help("Reload").accessibilityLabel(model.loading ? "Stop" : "Reload")
                        Button { Platform.open(model.currentURL) } label: { Image(systemName: "safari") }
                            .help("Open in browser").accessibilityLabel("Open in browser")
                    }
                }
        }
        .onAppear { model.startIfNeeded() }
    }
}
#endif
