import SwiftUI
import Observation

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var workspaceID: String?
    @State private var creatingWorkspace = false
    private var workspace: Workspace? { model.workspaces.first { $0.id == workspaceID } }

    var body: some View {
        NavigationStack {
            if model.restoring {
                ProgressView("Opening kanban.cards")
            } else if model.signOutPending {
                ContentUnavailableView {
                    Label("Sign-out pending", systemImage: "person.crop.circle")
                } description: {
                    Text("Retry to confirm that this session has ended on the server.")
                } actions: {
                    Button("Retry sign-out") { Task { await model.signOut() } }
                        .disabled(model.endingSession)
                }
            } else if model.signedIn {
                if let workspace {
                    ProjectsView(workspace: workspace, workspaceID: $workspaceID,
                        createWorkspace: { creatingWorkspace = true })
                        .id(workspace.id)
                } else {
                    List {
                        if model.loadingWorkspaces { ProgressView("Loading Workspaces") }
                        ForEach(model.workspaces) { workspace in
                            Button(workspace.name) { workspaceID = workspace.id }
                        }
                        if !model.loadingWorkspaces && model.workspaces.isEmpty {
                            ContentUnavailableView(model.workspaceLoadFailed ? "Workspaces unavailable" : "No Workspaces", systemImage: "folder")
                            Button("New Workspace", systemImage: "plus") { creatingWorkspace = true }
                                .accessibilityIdentifier("workspace.new")
                                .disabled(!model.canCreateWorkspace)
                            Button("Retry loading Workspaces") { Task { await model.refreshWorkspaces() } }
                        }
                    }
                    .refreshable { await model.refreshWorkspaces() }
                    .navigationTitle("Workspaces")
                    .toolbar { ToolbarItem { NavigationLink { AccountView() } label: { Label("Account", systemImage: "person.crop.circle") } } }
                }
            } else {
                Form {
                    Section {
                        Text("Open your Projects and keep work moving.")
                        Button("Continue with passkey", systemImage: "person.badge.key") { Task { await model.signIn() } }
                            .disabled(model.signingIn)
                        if model.signingIn { ProgressView("Signing in") }
                    } footer: {
                        Text("Use a passkey for your existing kanban.cards account.")
                    }
                }
                .navigationTitle("kanban.cards")
            }
        }
        .id(model.ownerID)
        .task { await model.restore(); selectWorkspace() }
        .onChange(of: model.workspaces) { _, _ in selectWorkspace() }
        .onChange(of: model.signedIn) { _, signedIn in
            if !signedIn { workspaceID = nil; creatingWorkspace = false }
        }
        .sheet(isPresented: $creatingWorkspace) {
            WorkspaceEditor { workspaceID = $0.id }.environment(model)
        }
        .alert("Unable to complete the action", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private func selectWorkspace() {
        if !model.workspaces.contains(where: { $0.id == workspaceID }) {
            workspaceID = model.workspaces.first?.id
        }
    }
}

struct AccountView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Form {
            if model.isDemo { Section { Text("Demo data. Changes stay in memory and never reach the server.") } }
            Section {
                Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                    .disabled(model.endingSession)
            }
        }
        .navigationTitle("Account")
    }
}

struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    let workspace: Workspace
    @Binding var workspaceID: String?
    let createWorkspace: () -> Void
    @State private var loading = false
    @State private var creating = false
    private var activeProjects: [ProjectSummary] { (model.projectLists[workspace.id] ?? []).filter { $0.archivedAt == nil } }

    var body: some View {
        List {
            if loading { ProgressView("Loading Projects") }
            ForEach(activeProjects) { project in
                NavigationLink { ProjectView(workspace: workspace, projectID: project.id) } label: {
                    LabeledContent(project.name, value: "\(project.cardCount) Cards")
                }
            }
            if !loading && activeProjects.isEmpty {
                ContentUnavailableView("No Projects", systemImage: "folder", description: Text("Create a Project to start organizing work."))
                Button("Create Project") { creating = true }
            }
            Section {
                NavigationLink {
                    TeamBoardsView(workspace: workspace, team: nil) { projectID, cardID in
                        TeamCardDestination(workspace: workspace, projectID: projectID, cardID: cardID)
                    }
                } label: { Label("Team boards", systemImage: "rectangle.3.group") }
                .accessibilityIdentifier("workspace.teams")
                NavigationLink { WorkspaceActivityView(workspace: workspace) } label: {
                    Label("Workspace Activity", systemImage: "clock")
                }
                    .accessibilityIdentifier("workspace.activity")
                NavigationLink("Archived Projects") { ArchivedProjectsView(workspace: workspace) }
                    .accessibilityIdentifier("project.archived")
            }
        }
        .navigationTitle(workspace.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            Picker("Workspace", selection: $workspaceID) {
                ForEach(model.workspaces) { Text($0.name).tag(Optional($0.id)) }
            }
            Divider()
            Button("New Workspace…", systemImage: "plus", action: createWorkspace)
                .accessibilityIdentifier("workspace.new")
                .disabled(!model.canCreateWorkspace || creating)
        }
        .toolbar {
            ToolbarItem { NavigationLink { AccountView() } label: { Label("Account", systemImage: "person.crop.circle") } }
            ToolbarItem(placement: .primaryAction) { Button("New Project", systemImage: "plus") { creating = true } }
        }
        .sheet(isPresented: $creating) { ProjectEditor(workspace: workspace) }
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do { try await model.loadProjects(in: workspace) } catch { model.handle(error) }
    }
}

@MainActor
@Observable
final class ArchivedProjectsRefreshState {
    private(set) var loading = true
    private(set) var loadFailed = false
    private var refreshID: UUID?

    func refresh(load: @MainActor () async throws -> Void,
                 handleError: @MainActor (Error) -> Void) async {
        let requestID = UUID()
        refreshID = requestID
        loading = true
        loadFailed = false
        defer { if refreshID == requestID { loading = false } }
        do {
            try await load()
            guard refreshID == requestID else { return }
            loadFailed = false
        } catch is CancellationError {
            return
        } catch {
            // A same-session 401 still ends authentication when its list request
            // was superseded. AppModel excludes failures from replaced sessions.
            let unauthorized = (error as? APIError)?.isUnauthorized == true
            if unauthorized { handleError(error) }
            guard refreshID == requestID else { return }
            loadFailed = true
            if !unauthorized { handleError(error) }
        }
    }
}

struct ArchivedProjectsView: View {
    @Environment(AppModel.self) private var model
    let workspace: Workspace
    @State private var refreshState = ArchivedProjectsRefreshState()
    private var projects: [ProjectSummary] { (model.projectLists[workspace.id] ?? []).filter { $0.archivedAt != nil } }

    var body: some View {
        List {
            if refreshState.loading { ProgressView("Loading Archived Projects") }
            ForEach(projects) { project in
                NavigationLink { ProjectView(workspace: workspace, projectID: project.id, readOnly: true) } label: {
                    LabeledContent(project.name, value: "\(project.cardCount) Cards")
                }
                .accessibilityIdentifier("archive.project.\(project.id)")
            }
            if refreshState.loadFailed {
                ContentUnavailableView {
                    Label("Archived Projects unavailable", systemImage: "archivebox")
                } actions: {
                    Button("Retry") { Task { await refresh() } }
                }
            } else if !refreshState.loading && projects.isEmpty {
                ContentUnavailableView("No archived Projects", systemImage: "archivebox")
            }
        }
        .navigationTitle("Archived Projects")
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        await refreshState.refresh(
            load: { try await model.loadProjects(in: workspace) },
            handleError: { model.handle($0) })
    }
}

struct CardFilter: Equatable {
    var actor = "all"
    var priority = "all"
    var blocked = "all"
    var active: Bool { self != CardFilter() }
    func includes(_ card: Card) -> Bool {
        (actor == "all" || (card.nextActor?.rawValue ?? "unassigned") == actor)
        && (priority == "all" || (card.priority?.rawValue ?? "unset") == priority)
        && (blocked == "all" || (card.isBlocked ? "true" : "false") == blocked)
    }
}

struct ProjectView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let workspace: Workspace
    let projectID: String
    let readOnly: Bool
    @State private var creating = false
    @State private var recoveringCreation = false
    @State private var editing = false
    @State private var filtering = false
    @State private var filter = CardFilter()
    @State private var loading = false
    private var project: Project? { model.loadedProjects[projectID] }
    private var projectReadOnly: Bool { readOnly || project?.archivedAt != nil }

    init(workspace: Workspace, projectID: String, readOnly: Bool = false) {
        self.workspace = workspace
        self.projectID = projectID
        self.readOnly = readOnly
    }

    var body: some View {
        Group {
            if let project {
                List {
                    if model.isDemo { Section { Text("Demo data") } }
                    if projectReadOnly {
                        Section {
                            Text("Archived Project. Cards, Comments, and Activity are read-only. Retained drafts can be recovered locally.")
                                .accessibilityIdentifier("archive.notice")
                            Button("Saved Card Drafts", systemImage: "tray") { recoveringCreation = true }
                                .accessibilityIdentifier("archive.saved-card-drafts")
                        }
                    }
                    if filter.active {
                        Section {
                            Text("\(project.cards.filter { $0.archivedAt == nil && filter.includes($0) }.count) of \(project.cards.filter { $0.archivedAt == nil }.count) Cards")
                            Button("Clear filters") { filter = CardFilter() }
                        }
                    }
                    ForEach(project.columns.sorted { $0.position < $1.position }) { column in
                        Section(column.name) {
                            let cards = project.cards.filter { $0.archivedAt == nil && $0.columnId == column.id && filter.includes($0) }.sorted { $0.position < $1.position }
                            ForEach(cards) { card in
                                NavigationLink { CardView(workspace: workspace, projectID: projectID, cardID: card.id, readOnly: projectReadOnly) } label: {
                                    LabeledContent(card.title, value: cardContext(card))
                                }
                            }
                            if cards.isEmpty { Text(filter.active ? "No matching Cards" : "No Cards") }
                        }
                    }
                    Section {
                        NavigationLink("Activity") { ActivityView(projectID: projectID) }
                        NavigationLink("Archived Cards") { ArchivedCardsView(workspace: workspace, projectID: projectID, readOnly: projectReadOnly) }
                        if !projectReadOnly { Button("Edit Project") { editing = true } }
                    }
                }
                .refreshable { await refresh() }
                .sheet(isPresented: $creating) { NewCardEditor(workspace: workspace, projectID: projectID) }
                .sheet(isPresented: $recoveringCreation) { NewCardEditor(workspace: workspace, projectID: projectID, recoveryOnly: true) }
                .sheet(isPresented: $editing) { ProjectEditor(workspace: workspace, project: project) }
                .sheet(isPresented: $filtering) { FilterView(filter: $filter) }
            } else if loading {
                ProgressView("Loading Project")
            } else {
                ContentUnavailableView {
                    Label("Project unavailable", systemImage: "folder")
                } actions: { Button("Retry") { Task { await refresh() } } }
            }
        }
        .navigationTitle(project?.name ?? "Project")
        .toolbar {
            ToolbarItem { Button("Filter", systemImage: "line.3.horizontal.decrease") { filtering = true }.disabled(project == nil) }
            if !projectReadOnly {
                ToolbarItem(placement: .primaryAction) { Button("New Card", systemImage: "plus") { creating = true }.disabled(project == nil) }
            }
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await refresh() } } }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do { try await model.loadProject(id: projectID, in: workspace) } catch { model.handle(error) }
    }
}

private func cardContext(_ card: Card) -> String {
    [card.nextActor?.label, card.priority?.rawValue, card.isBlocked ? "Blocked" : nil].compactMap { $0 }.joined(separator: ", ")
}

struct FilterView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filter: CardFilter
    var body: some View {
        NavigationStack {
            Form {
                Picker("Next actor", selection: $filter.actor) {
                    Text("All").tag("all")
                    Text("You").tag("human")
                    Text("Agent").tag("agent")
                    Text("Unassigned").tag("unassigned")
                }
                Picker("Priority", selection: $filter.priority) {
                    Text("All").tag("all")
                    ForEach(CardPriority.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    Text("Unset").tag("unset")
                }
                Picker("Blocked", selection: $filter.blocked) {
                    Text("All").tag("all")
                    Text("Blocked").tag("true")
                    Text("Unblocked").tag("false")
                }
                Button("Clear filters") { filter = CardFilter() }
            }
            .navigationTitle("Filters")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct CardView: View {
    @Environment(AppModel.self) private var model
    let workspace: Workspace
    let projectID: String
    let cardID: String
    let readOnly: Bool
    @State private var editingSession: CardEditingSession?
    private var card: Card? { model.loadedProjects[projectID]?.cards.first { $0.id == cardID } }

    init(workspace: Workspace, projectID: String, cardID: String, readOnly: Bool = false) {
        self.workspace = workspace
        self.projectID = projectID
        self.cardID = cardID
        self.readOnly = readOnly
    }

    var body: some View {
        Group {
            if let editingSession { DirectCardForm(session: editingSession) }
            else { ProgressView("Opening Card") }
        }
        .task {
            if let card {
                let session = model.cardEditingSession(workspace: workspace, projectID: projectID, card: card, readOnly: readOnly)
                editingSession = session
                session.load()
            }
        }
        .onChange(of: card) { _, saved in
            if let saved { editingSession?.receive(saved) }
            else { editingSession?.missing() }
        }
        .onChange(of: model.ownerID) { _, owner in
            if owner != editingSession?.ownerID { editingSession = nil }
        }
    }
}

struct ArchivedCardsView: View {
    @Environment(AppModel.self) private var model
    let workspace: Workspace
    let projectID: String
    let readOnly: Bool

    init(workspace: Workspace, projectID: String, readOnly: Bool = false) {
        self.workspace = workspace
        self.projectID = projectID
        self.readOnly = readOnly
    }

    var body: some View {
        List {
            let cards = model.loadedProjects[projectID]?.cards.filter { $0.archivedAt != nil } ?? []
            ForEach(cards) { card in NavigationLink(card.title) { CardView(workspace: workspace, projectID: projectID, cardID: card.id, readOnly: readOnly) } }
            if cards.isEmpty { ContentUnavailableView("No archived Cards", systemImage: "archivebox") }
        }
        .navigationTitle("Archived Cards")
    }
}

/// A single native text row lets the byline wrap naturally at large text sizes.
struct CardHistoryRow: View {
    let author: String
    let createdAt: String
    let message: String

    private var byline: Text {
        let name = Text(verbatim: author).fontWeight(.semibold)
        guard let date = ServerTimestamp.date(from: createdAt) else { return name }
        let time = Text(date, format: .dateTime).foregroundStyle(.secondary)
        return Text("\(name) · \(time)")
    }

    var body: some View {
        Text("\(byline.font(.subheadline))\n\(Text(verbatim: message))")
    }
}

struct ActivityView: View {
    @Environment(AppModel.self) private var model
    let projectID: String
    var cardID: String? = nil
    var body: some View {
        List {
            let project = model.loadedProjects[projectID]
            let cardTitle = project?.cards.first { $0.id == cardID }?.title
            let activity = (project?.activity ?? []).filter { cardID == nil || $0.cardId == cardID }.reversed()
            ForEach(Array(activity)) { item in
                CardHistoryRow(author: item.actor.label, createdAt: item.createdAt,
                    message: cardID == nil ? item.summary : item.cardSummary(currentTitle: cardTitle))
                    .accessibilityIdentifier("activity.event.\(item.id)")
            }
            if activity.isEmpty { ContentUnavailableView("No Activity", systemImage: "clock") }
        }
        .navigationTitle("Activity")
    }
}
