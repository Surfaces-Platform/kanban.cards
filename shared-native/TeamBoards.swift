import SwiftUI

struct WorkspaceTeamIndex: Decodable, Sendable {
    let teams: [String]
}

struct WorkspaceTeamBoard: Decodable, Sendable {
    struct Tile: Decodable, Identifiable, Sendable {
        let id: String
        let title: String
        let columnId: String
        let position: Double
        let nextAction: String
    }

    struct Group: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let columns: [Column]
        let cards: [Tile]

        func cards(in column: Column) -> [Tile] {
            cards.filter { $0.columnId == column.id }.sorted { $0.position < $1.position }
        }
    }

    let team: String
    let projects: [Group]

    static func teamNames(in projects: [Project]) -> [String] {
        let keys = projects.filter { $0.archivedAt == nil }.flatMap { project in
            project.cards.filter { $0.archivedAt == nil }.compactMap(\.team)
        }
        return Set(keys.filter { !$0.isEmpty }).sorted()
    }

    init(team: String, in projects: [Project]) {
        self.team = team
        self.projects = projects.compactMap { project in
            guard project.archivedAt == nil else { return nil }
            let cards = project.cards.filter { $0.archivedAt == nil && $0.team == team }.map {
                Tile(id: $0.id, title: $0.title, columnId: $0.columnId,
                     position: $0.position, nextAction: $0.nextAction)
            }
            return cards.isEmpty ? nil : Group(id: project.id, name: project.name, columns: project.columns, cards: cards)
        }
    }
}

extension AppModel {
    func teamNames(in workspace: Workspace) async throws -> [String] {
        try await readTeamData(in: workspace, demo: WorkspaceTeamBoard.teamNames(in:)) {
            try await api.teamNames(in: workspace)
        }
    }

    func teamBoard(_ team: String, in workspace: Workspace) async throws -> WorkspaceTeamBoard {
        try await readTeamData(in: workspace, demo: { WorkspaceTeamBoard(team: team, in: $0) }) {
            try await api.teamBoard(team, in: workspace)
        }
    }

    private func readTeamData<T: Sendable>(in workspace: Workspace, demo: ([Project]) -> T,
                                           remote: () async throws -> T) async throws -> T {
        let owner = ownerID
        let generation = api.sessionGeneration
        func checkScope() throws {
            try Task.checkCancellation()
            guard signedIn, !signOutPending, !endingSession, ownerID == owner,
                  api.sessionGeneration == generation,
                  workspaces.contains(where: { $0.id == workspace.id && $0.url == workspace.url }) else {
                throw CancellationError()
            }
        }
        try checkScope()
        if isDemo {
#if os(macOS)
            let cached = projects(in: workspace).compactMap { project(id: $0.id, in: workspace) }
#else
            let cached = (projectLists[workspace.id] ?? []).compactMap { loadedProjects[$0.id] }
#endif
            return demo(cached)
        }
        do {
            let value = try await remote()
            try checkScope()
            return value
        } catch {
            try checkScope()
            if (error as? APIError)?.isUnauthorized == true { handle(error) }
            throw error
        }
    }
}

struct TeamBoardsView<Destination: View>: View {
    @Environment(AppModel.self) private var model
    let workspace: Workspace
    let team: String?
    @ViewBuilder let cardDestination: (String, String) -> Destination

    @State private var names: [String] = []
    @State private var groups: [WorkspaceTeamBoard.Group] = []
    @State private var loaded = false
    @State private var pending: UUID?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                    Button("Retry") { Task { await refresh() } }.disabled(pending != nil)
                }
            }
            if pending != nil { ProgressView("Loading team boards") }
            if team == nil {
                ForEach(names, id: \.self) { key in
                    NavigationLink(key) {
                        TeamBoardsView(workspace: workspace, team: key, cardDestination: cardDestination)
                    }
                    .accessibilityIdentifier("teams.key.\(key)")
                }
            } else {
                ForEach(groups) { group in
                    Section(group.name) {
                        ForEach(group.columns.sorted { $0.position < $1.position }) { column in
                            LabeledContent(column.name, value: String(group.cards(in: column).count))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group.cards(in: column)) { card in
                                NavigationLink {
                                    cardDestination(group.id, card.id)
                                } label: {
                                    if card.nextAction.isEmpty {
                                        Text(card.title)
                                    } else {
                                        LabeledContent(card.title, value: card.nextAction)
                                    }
                                }
                                .accessibilityIdentifier("teams.card.\(group.id).\(card.id)")
                            }
                        }
                    }
                }
            }
            if loaded && errorMessage == nil && pending == nil {
                if team == nil && names.isEmpty {
                    ContentUnavailableView("No team boards", systemImage: "rectangle.3.group",
                        description: Text("Add a team key to a card’s Markdown header."))
                } else if team != nil && groups.isEmpty {
                    ContentUnavailableView("No active cards for this team", systemImage: "rectangle.3.group")
                }
            }
        }
        .navigationTitle(team ?? "Team boards")
        .accessibilityIdentifier(team == nil ? "teams.index" : "teams.board")
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .accessibilityIdentifier("teams.refresh")
                    .disabled(pending != nil)
            }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
        .onDisappear { pending = nil }
    }

    private func refresh() async {
        let request = UUID()
        pending = request
        errorMessage = nil
        defer { if pending == request { pending = nil } }
        do {
            if let team {
                let board = try await model.teamBoard(team, in: workspace)
                guard !Task.isCancelled, pending == request else { return }
                groups = board.projects
            } else {
                let keys = try await model.teamNames(in: workspace)
                guard !Task.isCancelled, pending == request else { return }
                names = keys
            }
            loaded = true
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, pending == request else { return }
            errorMessage = error.localizedDescription
        }
    }
}
