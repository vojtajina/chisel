import SwiftUI
import WriterCore

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.store == nil {
                OnboardingView()
            } else if let doc = model.doc {
                PostView(doc: doc)
            } else {
                EmptyPostView()
            }
        }
        .overlay(alignment: .bottom) { NoticeView() }
        .sheet(isPresented: $model.showNewPost) { NewPostSheet() }
        .alert("Keep a history of your vault?", isPresented: $model.askGitInit) {
            Button("Enable History") { model.enableHistory() }
            Button("Not Now", role: .cancel) { model.declineHistory() }
        } message: {
            Text("Writer will create a local git repository in your vault and commit every change automatically. Obsidian Sync ignores the .git folder, so history stays on this Mac.")
        }
        .task {
            model.start()
            Snapshot.scheduleIfRequested(model)
        }
    }
}

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Text("Writer")
                .font(.system(size: 34, weight: .semibold, design: .serif))
            Text("Point it at your Obsidian vault. Posts live in a Writing folder inside it.")
                .foregroundStyle(.secondary)
            Button("Choose Vault…") { model.chooseVault() }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EmptyPostView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Text("No post open")
                .font(.system(size: 22, design: .serif))
                .foregroundStyle(.secondary)
            HStack {
                Button("New Post…") { model.showNewPost = true }
                Button("Open Post…") { model.showOpenPanel() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Transient errors / notices, shown as a small capsule at the bottom.
struct NoticeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let message = model.doc?.lastError ?? model.notice
        if let message {
            HStack(spacing: 10) {
                Text(message)
                    .font(.callout)
                    .lineLimit(3)
                Button {
                    model.doc?.lastError = nil
                    model.notice = nil
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .padding(.bottom, 18)
            .padding(.horizontal, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct NewPostSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var persona = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Post").font(.headline)
            TextField("Idea, in a few words", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 340)
            Picker("Audience", selection: $persona) {
                ForEach(model.personas, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    model.newPost(name: name, persona: persona)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .onAppear { persona = model.doc?.meta.persona ?? model.personas.first ?? VaultStore.defaultPersonaName }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            LabeledContent("Vault") {
                HStack {
                    Text(model.vaultPath.isEmpty ? "Not set" : model.vaultPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Choose…") { model.chooseVault() }
                }
            }
            TextField("Posts folder", text: $model.writingFolder)
            TextField("claude CLI", text: $model.claudePath)
            TextField("Model", text: $model.claudeModel, prompt: Text("default"))
            LabeledContent("History") {
                if model.git != nil {
                    Text("On — local git repo in the vault").foregroundStyle(.secondary)
                } else {
                    Button("Enable History") { model.enableHistory() }
                        .disabled(model.store == nil)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}
