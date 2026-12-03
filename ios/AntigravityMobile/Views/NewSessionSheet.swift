import SwiftUI

struct NewSessionSheet: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var selectedWorkspacePath = ""
    @State private var selectedModelSlug = ""
    @State private var selectedEffort = ""
    @State private var selectedMode = "auto"
    @State private var isCreating = false

    private let efforts = ["", "low", "medium", "high", "xhigh"]
    private let modes = ["auto", "plan", "default"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Workspace") {
                    if viewModel.workspaces.isEmpty {
                        Text("Using bridge default workspace")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Folder", selection: $selectedWorkspacePath) {
                            ForEach(viewModel.workspaces) { ws in
                                HStack {
                                    Text(ws.name)
                                    if ws.isGitRepo {
                                        Text("(git)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .tag(ws.path)
                            }
                        }
                        if let active = viewModel.workspaces.first(where: { $0.path == selectedWorkspacePath }) {
                            Text(active.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Agent Configuration") {
                    TextField("Title (optional — auto-named from first prompt)", text: $title)

                    if !viewModel.models.isEmpty {
                        Picker("Model", selection: $selectedModelSlug) {
                            Text("CLI Default").tag("")
                            ForEach(viewModel.models) { model in
                                Text(model.label).tag(model.slug)
                            }
                        }
                    }

                    Picker("Reasoning Effort", selection: $selectedEffort) {
                        ForEach(efforts, id: \.self) { effort in
                            Text(effort.isEmpty ? "Default" : effort.capitalized).tag(effort)
                        }
                    }

                    Picker("Execution Mode", selection: $selectedMode) {
                        ForEach(modes, id: \.self) { mode in
                            Text(mode.capitalized).tag(mode)
                        }
                    }
                }
            }
            .navigationTitle("New Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await create() }
                    }
                    .disabled(isCreating)
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if selectedWorkspacePath.isEmpty, let first = viewModel.workspaces.first {
                    selectedWorkspacePath = first.path
                }
            }
        }
    }

    private func create() async {
        isCreating = true
        defer { isCreating = false }

        let created = await viewModel.createSession(
            title: title.isEmpty ? nil : title,
            workspace: selectedWorkspacePath.isEmpty ? nil : selectedWorkspacePath,
            model: selectedModelSlug.isEmpty ? nil : selectedModelSlug,
            effort: selectedEffort.isEmpty ? nil : selectedEffort,
            mode: selectedMode
        )
        if created != nil {
            dismiss()
        }
    }
}
