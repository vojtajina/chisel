import AppKit
import SwiftUI
import WriterCore

/// Dev aid: `WH_SNAPSHOT=/path/out.png` renders the main window to a PNG after launch
/// (no screen-recording permission needed). `WH_SNAPSHOT_ITEMS=1` opens the items drawer first.
@MainActor
enum Snapshot {
    static func scheduleIfRequested(_ model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["WH_SNAPSHOT"] else { return }
        if env["WH_SNAPSHOT_ITEMS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                model.showItems = true
                if let id = env["WH_SNAPSHOT_SELECT"] { model.select(id) }
            }
        }
        if let a = env["WH_SNAPSHOT_ARTIFACT"].flatMap(Artifact.init(rawValue:)) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { model.artifact = a }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard let doc = model.doc else { return }
            // ImageRenderer can't draw ScrollViews/toolbars, so render a static composition of the same views.
            let a = model.artifact
            let view = HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    ArtifactTabs(doc: doc).padding(12)
                    Divider()
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(MarkdownBlock.parse(doc.text(a))) { block in
                            BlockView(doc: doc, block: block, artifact: a, decorations: doc.decorations(a),
                                      selectedId: model.selectedItemId)
                        }
                    }
                    .frame(maxWidth: 660, alignment: .leading)
                    .padding(48)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                if model.showItems {
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(doc.topLevelItems(a)) { item in
                            ItemRow(doc: doc, item: item)
                            Divider()
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: 360)
                }
            }
            .frame(width: 1100, height: 760)
            .background(Color(nsColor: .textBackgroundColor))
            .environment(model)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let img = renderer.nsImage, let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            if env["WH_SNAPSHOT_QUIT"] == "1" { NSApp.terminate(nil) }
        }
    }
}
