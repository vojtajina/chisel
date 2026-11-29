import AppKit
import SwiftUI
import WriterCore

@main
struct WriterApp: App {
    @State private var model = AppModel()

    init() {
        // Lets `swift run` behave like a normal app (dock icon, focus).
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApplication.shared.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        Window("Writer", id: "main") {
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
        CommandGroup(replacing: .newItem) {
            Button("New Post…") { model.showNewPost = true }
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
            Button("Ideas / Suggest") { model.run(.ideas) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Polish") { model.run(.polish) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("Edit in Obsidian") { model.openInObsidian() }
                .keyboardShortcut("e")
            Button("Show Items") { model.showItems.toggle() }
                .keyboardShortcut("i")
            Divider()
            Menu("Persona") {
                ForEach(model.personas, id: \.self) { p in
                    Button(p) { model.doc?.setPersona(p) }
                }
                Divider()
                Button("Edit Personas in Obsidian") {
                    if let s = model.store { model.openInObsidian(s.personaURL(model.doc?.meta.persona ?? VaultStore.defaultPersonaName)) }
                }
            }
            Menu("Stage") {
                ForEach(Stage.allCases, id: \.self) { s in
                    Button(s.rawValue.capitalized) { model.doc?.setStage(s) }
                }
            }
        }
    }
}
