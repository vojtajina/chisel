import SwiftUI
import WriterCore

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if !model.hasVault {
                OnboardingView()
            } else if let doc = model.doc {
                PostView(doc: doc)
            } else {
                EmptyPostView()
            }
        }
        .overlay(alignment: .bottom) { NoticeView() }
        .background(ToolbarLock())
        .alert("Keep a history of your vault?", isPresented: $model.askGitInit) {
            Button("Enable History") { model.enableHistory() }
            Button("Not Now", role: .cancel) { model.declineHistory() }
        } message: {
            Text("Chisel will create a local git repository in your vault and commit every change automatically. Obsidian Sync ignores the .git folder, so history stays on this Mac.")
        }
        .task {
            model.start()
        }
    }
}

struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Text("Chisel")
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
                Button("New Post") { model.newPost() }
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
                if model.doc?.lastError == nil, let post = model.noticePost {
                    Button("Open") {
                        model.notice = nil
                        model.open(post)
                    }
                    .buttonStyle(.borderless)
                }
                Button {
                    model.doc?.lastError = nil
                    model.notice = nil
                    model.noticePost = nil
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
            TextField("Writing folder", text: $model.writingFolder)
            TextField("claude CLI", text: $model.claudePath)
            TextField("Model", text: $model.claudeModel, prompt: Text("default"))
            LabeledContent("History") {
                if model.git != nil {
                    Text("On — local git repo in the vault").foregroundStyle(.secondary)
                } else {
                    Button("Enable History") { model.enableHistory() }
                        .disabled(!model.hasVault)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}
