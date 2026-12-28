import AppKit
import SwiftUI
import WriterCore

@main
struct WriterApp: App {
    @State private var model = AppModel()

    init() {
        // Lets `swift run` behave like a normal app (dock icon, focus).
        NSApplication.shared.setActivationPolicy(.regular)
        Log.start()
        // Hover descriptions appear after a second instead of AppKit's default ~3.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 1000])
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        Window("Chisel", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 620, minHeight: 460)
        }
        .defaultSize(width: 980, height: 760)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Menu("Persona") {
                ForEach(model.personas, id: \.self) { p in
                    Toggle(p, isOn: Binding(get: { model.persona == p }, set: { if $0 { model.switchPersona(p) } }))
                }
                Divider()
                Button("New Persona…") { model.promptNewPersona() }
                Divider()
                Button("Edit Voice in Obsidian") {
                    if let s = model.store { s.ensureContextFiles(); model.openInObsidian(s.voiceURL) }
                }
                Button("Edit Audience in Obsidian") {
                    if let s = model.store { s.ensureContextFiles(); model.openInObsidian(s.audienceURL) }
                }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Post") { model.newPost() }
                .keyboardShortcut("n")
            Button("Open Post…") { model.showOpenPanel() }
                .keyboardShortcut("o")
        }
        CommandMenu("Post") {
            ForEach(Array(Artifact.allCases.enumerated()), id: \.element) { index, a in
                Button(a.label) { model.artifact = a }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Divider()
            Button("Feedback") { model.run(.feedback) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Audience Feedback") { model.run(.audience) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Ideas / Suggest") { model.run(.ideas) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Suggest Titles") {
                model.artifact = .title
                model.run(.titles)
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Polish") { model.run(.polish) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Simplify") { model.run(.simplify) }
            Button("Check Claims") { model.run(.claims) }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Find Sources for Selection") { model.run(.sources) }
                .disabled(model.editorSelection == nil)
            Button("Is It Ready?") { model.checkReadiness() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Pin Core Message") { model.doc?.pinCore() }
                .disabled(model.doc?.isEmpty(.core) ?? true)
            Button("Flag Selected Item") { model.flagSelected() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Open in Obsidian") { model.openInObsidian() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Copy for Substack") { model.copyForSubstack() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.doc?.isEmpty(.post) ?? true)
            Button(model.showItems ? "Hide Sidebar" : "Show Sidebar") { model.showItems.toggle() }
                .keyboardShortcut("i")
        }
        CommandGroup(after: .help) {
            Button("Show Debug Log") {
                Log.flush()
                NSWorkspace.shared.activateFileViewerSelecting([Log.file])
            }
        }
    }
}
