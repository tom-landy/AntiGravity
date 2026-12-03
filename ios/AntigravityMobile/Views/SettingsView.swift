import SwiftUI

struct SettingsView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var token = ""
    @State private var showToken = false
    @State private var isTesting = false
    @State private var testResultMessage: String?
    @State private var testSucceeded = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://192.168.1.10:8787", text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.body.monospaced())

                    HStack {
                        Group {
                            if showToken {
                                TextField("Auth Token", text: $token)
                            } else {
                                SecureField("Auth Token", text: $token)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.body.monospaced())

                        Button {
                            showToken.toggle()
                        } label: {
                            Image(systemName: showToken ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Bridge Connection")
                } footer: {
                    Text("Run `./bridge/start.sh` on your Mac or Linux host and enter its LAN URL (same Wi-Fi) or Tailscale URL along with the printed Auth Token.")
                }

                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Label("Test Connection", systemImage: "network")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)

                    if let message = testResultMessage {
                        Label(
                            message,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? .green : .red)
                    }
                }

                Section("Tips") {
                    LabeledContent("Same Wi-Fi", value: "http://<mac-ip>:8787")
                    LabeledContent("Anywhere (Tailscale)", value: "https://<mac>.ts.net")
                    LabeledContent("Token Storage", value: "iOS Keychain")
                }
                .font(.footnote)
            }
            .navigationTitle("Bridge Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if viewModel.config.isConfigured {
                        Button("Close") { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let updated = BridgeConfig(baseURLString: baseURL, token: token)
                            await viewModel.saveConfigAndReconnect(updated)
                            if viewModel.connectionError == nil {
                                dismiss()
                            } else {
                                testSucceeded = false
                                testResultMessage = viewModel.connectionError
                            }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(baseURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                baseURL = viewModel.config.baseURLString
                token = viewModel.config.token
            }
        }
    }

    private func runTest() async {
        isTesting = true
        defer { isTesting = false }

        let candidate = BridgeConfig(baseURLString: baseURL, token: token)
        let result = await viewModel.testConnection(using: candidate)
        switch result {
        case let .success(health):
            testSucceeded = true
            let modeLabel = health.demoMode ? "Demo Mode" : (health.agyVersion ?? "agy connected")
            testResultMessage = "Connected to \(health.hostname) (\(modeLabel), \(health.workspacesCount) workspaces)"
        case let .failure(error):
            testSucceeded = false
            testResultMessage = error.localizedDescription
        }
    }
}
