import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Pairing

struct PairView: View {
    @Environment(AppStore.self) private var store
    @State private var manual = false
    @State private var code = ""
    @State private var working = false
    @State private var editingBridge = false
    @State private var bridgeText = Config.customServer?.absoluteString ?? ""
    @State private var bridgeError: String?

    /// Someone running their own bridge pairs with a code from `npm run pair`, not the workspace.
    private var ownBridge: Bool { Config.customServer != nil }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 40)
                    BrandMark(size: 84)
                    Text("Connect your agent")
                        .font(.system(.title, design: Theme.design).weight(.semibold))
                        .padding(.top, 22)
                    Text(Config.needsBridge ? "Fyrvakt talks to a bridge you run yourself, free on Cloudflare. Enter its address to start." : ownBridge ? "Run npm run pair in your bridge folder, then enter the code it prints." : manual ? Platform.kind == "Mac" ? "Enter the pairing code from your workspace." : "Enter the code shown on your computer." : "Approve this code in your workspace, under Settings → Apple Watch & widgets.")
                        .font(.system(.subheadline, design: Theme.design))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                        .padding(.horizontal, 12)

                    Group {
                        if Config.needsBridge { firstBridge } else if manual || ownBridge { manualEntry } else { codeCard }
                    }
                    .padding(.top, 28)

                    if let e = store.pairError {
                        Text(e).foregroundStyle(.red).font(.footnote)
                            .multilineTextAlignment(.center).padding(.top, 12)
                    }
                    Spacer(minLength: 40)
                    if !Config.needsBridge { bridgeSection.padding(.bottom, 14) }
                    if !ownBridge && !Config.needsBridge {
                    Button(manual ? "Show my code instead" : Platform.kind == "Mac" ? "I have a pairing code" : "I have a code from my computer") {
                        withAnimation(.snappy) { manual.toggle() }
                    }
                    .font(.footnote)
                    .padding(.bottom, 8)
                    }
                }
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
                .padding(.horizontal, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.groupedBackground.ignoresSafeArea())
    }

    /// For people who set up their own bridge (see SETUP.md in the project).
    @ViewBuilder private var bridgeSection: some View {
        if editingBridge {
            VStack(spacing: 8) {
                TextField("https://your-bridge.workers.dev", text: $bridgeText)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .textFieldStyle(.roundedBorder)
                HStack {
                    if ownBridge {
                        Button("Use the default") { save(nil) }
                    }
                    Spacer()
                    Button("Cancel") { editingBridge = false; bridgeError = nil }
                    Button("Save") { save(bridgeText) }.buttonStyle(.borderedProminent)
                        .disabled(bridgeText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .controlSize(.small)
                if let bridgeError { Text(bridgeError).font(.caption).foregroundStyle(.red) }
                Text("Your device key is only ever sent to this address.").font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            Button {
                withAnimation(.snappy) { editingBridge = true }
            } label: {
                Text(ownBridge ? "Bridge: \(Config.server.host() ?? "")" : "Using your own bridge?")
            }
            .font(.footnote)
        }
    }

    /// Shown first in builds with no bridge built in.
    private var firstBridge: some View {
        VStack(spacing: 12) {
            TextField("https://your-bridge.workers.dev", text: $bridgeText)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .font(.system(.body, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(.vertical, 14)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onSubmit { save(bridgeText) }
            Button { save(bridgeText) } label: { Text("Continue").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(bridgeText.trimmingCharacters(in: .whitespaces).isEmpty)
            if let bridgeError { Text(bridgeError).font(.caption).foregroundStyle(.red) }
            Button("Don't have one? Your agent can set it up") { Platform.open(URL(string: "https://github.com/benschwartz29/fyrvakt#1-set-up-your-bridge")!) }
                .font(.footnote)
                .padding(.top, 4)
        }
    }

    private func save(_ text: String?) {
        do {
            try store.useBridge(text)
            bridgeText = Config.customServer?.absoluteString ?? ""
            bridgeError = nil
            withAnimation(.snappy) { editingBridge = false }
        } catch {
            bridgeError = "That needs to be a full https:// address."
        }
    }

    @ViewBuilder private var codeCard: some View {
        VStack(spacing: 18) {
            if let code = store.pairCode {
                Text(code)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .tracking(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                    .paperCard()
                    .overlay(alignment: .bottom) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Waiting for approval").font(.caption).foregroundStyle(.secondary)
                        }
                        .offset(y: 28)
                    }
                HStack(spacing: 10) {
                    Button { Platform.open(Workspace.home) } label: {
                        Text("Open workspace").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { copy(code) } label: { Image(systemName: "doc.on.doc").frame(width: 22) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Copy code")
                    ShareLink(item: code) { Image(systemName: "square.and.arrow.up").frame(width: 22) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Send code to another device")
                }
                .controlSize(.large)
                .padding(.top, 30)
            } else {
                ProgressView().frame(height: 90)
            }
        }
    }

    private var manualEntry: some View {
        VStack(spacing: 12) {
            TextField("XXXXX-XXXXX", text: $code)
                .allCaps()
                .autocorrectionDisabled()
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(.vertical, 18)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Button {
                working = true
                Task { await store.pair(withCode: code); working = false }
            } label: {
                Text(working ? "Connecting…" : "Connect").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(working || code.trimmingCharacters(in: .whitespaces).count < 6)
        }
    }

    private func copy(_ code: String) {
        #if os(iOS)
        UIPasteboard.general.string = code
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        #endif
        Platform.success()
    }
}

// MARK: - Opening animation

struct SplashView: View {
    let done: () -> Void
    @State private var phase = 0

    var body: some View {
        // A blank page: the mark appears, the name is written in, a pen stroke underlines it.
        ZStack {
            Color.groupedBackground.ignoresSafeArea()
            VStack(spacing: 14) {
                BrandMark(size: 72)
                    .scaleEffect(phase >= 1 ? 1 : 0.6)
                    .opacity(phase >= 1 ? 1 : 0)
                    .animation(.easeOut(duration: 0.5), value: phase)
                Text("Fyrvakt")
                    .font(.system(size: 40, weight: .regular, design: Theme.design))
                    .foregroundStyle(.primary)
                    .opacity(phase >= 2 ? 1 : 0)
                    .offset(y: phase >= 2 ? 0 : 6)
                    .animation(.easeOut(duration: 0.5), value: phase)
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: phase >= 2 ? 56 : 0, height: 2)
                    .animation(.easeInOut(duration: 0.6).delay(0.15), value: phase)
            }
            .opacity(phase >= 3 ? 0 : 1)
            .animation(.easeIn(duration: 0.25), value: phase)
        }
        .task {
            phase = 1
            try? await Task.sleep(for: .milliseconds(250))
            phase = 2
            // The full intro once; after that just a quick glimpse.
            let first = !Prefs.defaults.bool(forKey: "launchedBefore")
            Prefs.defaults.set(true, forKey: "launchedBefore")
            try? await Task.sleep(for: .milliseconds(first ? 750 : 200))
            phase = 3
            try? await Task.sleep(for: .milliseconds(150))
            done()
        }
        .accessibilityHidden(true)
    }
}

/// The Fyrvakt lighthouse, drawn as its app-icon tile.
struct BrandMark: View {
    var size: CGFloat = 72
    var body: some View {
        Image("BrandMark")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: size * 0.12, y: size * 0.05)
            .accessibilityHidden(true)
    }
}
