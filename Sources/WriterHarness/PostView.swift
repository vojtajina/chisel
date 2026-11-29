import SwiftUI
import WriterCore

struct PostView: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument
    @State private var showHistory = false

    var body: some View {
        @Bindable var model = model
        ArtifactView(doc: doc, artifact: model.artifact)
            .inspector(isPresented: $model.showItems) {
                ItemsDrawer(doc: doc, artifact: model.artifact)
                    .inspectorColumnWidth(min: 300, ideal: 360, max: 560)
            }
            .navigationTitle(doc.displayTitle)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    ArtifactTabs(doc: doc)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { showHistory.toggle() } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .help("History of this \(model.artifact.longLabel)")
                    .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                        HistoryPopover(doc: doc, artifact: model.artifact)
                    }

                    Menu {
                        ForEach(AIAction.allCases.filter { $0.applies(to: model.artifact) }, id: \.self) { action in
                            Button(action.label(for: model.artifact)) { model.run(action) }
                        }
                    } label: {
                        if doc.isBusy(model.artifact) {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                        }
                    }
                    .help("Ask Claude")

                    Button { model.showItems.toggle() } label: {
                        let count = doc.activeCount(model.artifact)
                        Image(systemName: "sidebar.right")
                            .overlay(alignment: .topTrailing) {
                                if count > 0 && !model.showItems {
                                    Text("\(count)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4).padding(.vertical, 1)
                                        .background(Color.orange, in: Capsule())
                                        .offset(x: 9, y: -7)
                                }
                            }
                    }
                    .help("Feedback, ideas & edits")
                }
            }
    }
}

struct ArtifactTabs: View {
    @Environment(AppModel.self) private var model
    let doc: PostDocument

    var body: some View {
        HStack(spacing: 16) {
            ForEach(Artifact.allCases) { a in
                let selected = model.artifact == a
                Button { model.artifact = a } label: {
                    Text(a.label)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : (doc.isEmpty(a) ? .tertiary : .secondary))
                        .overlay(alignment: .topTrailing) {
                            if doc.activeCount(a) > 0 {
                                Circle().fill(Color.orange).frame(width: 5, height: 5).offset(x: 6, y: 0)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }
}
