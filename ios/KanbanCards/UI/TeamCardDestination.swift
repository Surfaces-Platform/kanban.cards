import SwiftUI

struct TeamCardDestination: View {
    @Environment(AppModel.self) private var model
    let workspace: Workspace
    let projectID: String
    let cardID: String
    @State private var loaded = false
    @State private var failure: String?

    var body: some View {
        Group {
            if let failure {
                ContentUnavailableView {
                    Label("Card unavailable", systemImage: "doc")
                } description: { Text(failure) } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else if loaded, let project = model.loadedProjects[projectID] {
                CardView(workspace: workspace, projectID: projectID, cardID: cardID, readOnly: project.archivedAt != nil)
            } else {
                ProgressView("Opening Card")
            }
        }
        .task { await load() }
    }

    private func load() async {
        failure = nil
        do {
            try await model.loadProject(id: projectID, in: workspace)
            try Task.checkCancellation()
            guard model.loadedProjects[projectID]?.cards.contains(where: { $0.id == cardID }) == true else {
                failure = "This card is no longer available in its project."
                return
            }
            loaded = true
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            failure = error.localizedDescription
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
        }
    }
}
