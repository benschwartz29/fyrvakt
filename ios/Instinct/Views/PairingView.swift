import SwiftUI

struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var server = UserDefaults.standard.string(forKey: "lastServer") ?? ""
    @State private var code = ""
    @State private var pairing = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private enum Field { case server, code }

    private var canPair: Bool {
        !server.trimmingCharacters(in: .whitespaces).isEmpty && code.filter(\.isLetter).count + code.filter(\.isNumber).count == 10
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 88, height: 88)
                        .background(
                            LinearGradient(colors: [.indigo, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                        )
                    Text("Connect to Instinct")
                        .font(.largeTitle.bold())
                    Text("Pair this iPhone with your bridge so your agent can send you live updates and to-dos.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 40)

                VStack(alignment: .leading, spacing: 16) {
                    field("Bridge address") {
                        TextField("instinct-bridge.you.workers.dev", text: $server)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .focused($focus, equals: .server)
                            .submitLabel(.next)
                            .onSubmit { focus = .code }
                    }
                    field("Pairing code") {
                        TextField("XXXXX-XXXXX", text: $code)
                            .font(.title3.monospaced())
                            .textInputAutocapitalization(.characters)
                            .focused($focus, equals: .code)
                            .submitLabel(.go)
                            .onSubmit { if canPair { Task { await pair() } } }
                    }
                    Text("Get a code by running **npm run pair** in the bridge folder on your computer. Codes work once and expire after 10 minutes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

                if let error {
                    ErrorBanner(message: error)
                }

                Button {
                    Task { await pair() }
                } label: {
                    Group {
                        if pairing { ProgressView().tint(.white) } else { Text("Pair iPhone") }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .disabled(!canPair || pairing)

                Label("Encrypted over HTTPS. Your device key is stored in the iPhone Keychain and never leaves this phone.",
                      systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if let reason = model.errorMessage { error = reason }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium))
            content()
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func pair() async {
        pairing = true
        error = nil
        defer { pairing = false }
        do {
            try await model.pair(server: server, code: code)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
