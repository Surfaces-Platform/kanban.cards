import SwiftUI

struct CardWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    let identity: CardWindowID
    var embedded = false
    var interactionDisabled = false
    var onClose: (() -> Void)? = nil
    var onInteractionLockChanged: ((Bool) -> Void)? = nil
    private enum CardSheetKind { case move, activity }
    private struct CardSheet: Identifiable {
        var id = UUID()
        var kind: CardSheetKind
    }
    @State private var activeSheet: CardSheet?
    @State private var editorSession: SharedCardEditingSession?
    @State private var editorInteractionLocked = false
    @State private var composingComment = false
    @State private var commentFocusRequest = UUID()
    @State private var commentInteractionLocked = false
    @State private var confirmingArchive = false
    @State private var mutating = false
    @State private var loading = false
    @State private var loadError: String?

    private var workspace: Workspace? {
        guard model.signedIn, model.ownerID == identity.ownerID else { return nil }
        return model.workspaces.first { $0.id == identity.workspaceID }
    }
    private var project: Project? {
        guard let workspace else { return nil }
        return model.project(id: identity.projectID, in: workspace)
    }
    private var card: Card? { project?.cards.first { $0.id == identity.cardID } }
    private var hasSheet: Bool { activeSheet != nil || confirmingArchive }
    private var canWrite: Bool { workspace.map { model.canEditProject(id: identity.projectID, in: $0) } == true }
    private var canEdit: Bool { !interactionDisabled && model.signedIn && card?.archivedAt == nil && project?.archivedAt == nil && card != nil && !interactionLocked && canWrite }
    private var canRefresh: Bool { !interactionDisabled && workspace != nil && !loading && !interactionLocked }
    private var canShowActivity: Bool { card != nil && canRefresh }
    private var canArchive: Bool { !interactionDisabled && card != nil && project != nil && project?.archivedAt == nil && !interactionLocked && canWrite }
    private var interactionLocked: Bool { hasSheet || mutating || commentInteractionLocked || editorInteractionLocked }

    var body: some View {
        Group {
            if embedded { viewer }
            else {
                viewer
                    .frame(minWidth: 460, minHeight: 480)
                    .navigationTitle(card?.title ?? "Card")
                    .navigationSubtitle([workspace?.name, project?.name].compactMap { $0 }.joined(separator: " / "))
                    .toolbar {
                        ToolbarItem { moveAction.labelStyle(.titleOnly) }
                        ToolbarItem { refreshAction }
                        ToolbarItem { moreActions }
                    }
            }
        }
        .contextMenu {
            if let card {
                CardContextMenu(archived: card.archivedAt != nil,
                    canOpen: canRefresh, canEdit: canEdit, canArchive: canArchive,
                    open: { openWindow(id: "card", value: identity) },
                    move: { if canEdit { activeSheet = CardSheet(kind: .move) } },
                    activity: { if canShowActivity { activeSheet = CardSheet(kind: .activity) } },
                    archive: { if canArchive { confirmingArchive = true } })
            }
        }
        .focusedSceneValue(\.cardWindowActions, CardWindowActions(
            canChangeSourceMode: canChangeSourceMode, sourceMode: editorSession?.sourceMode == true,
            toggleSource: toggleSource, canToggleBlocked: canToggleBlocked, blocked: card?.isBlocked == true,
            toggleBlocked: toggleBlocked,
            canEdit: canEdit, canRefresh: canRefresh, canShowActivity: canShowActivity,
            canArchive: canArchive, archived: card?.archivedAt != nil,
            comment: { if canEdit { beginComment() } },
            move: { if canEdit { activeSheet = CardSheet(kind: .move) } },
            activity: { if canShowActivity { activeSheet = CardSheet(kind: .activity) } },
            archive: { if canArchive { confirmingArchive = true } },
            refresh: { if canRefresh { Task { await refresh() } } }))
        .task { await model.restore(); await refresh(); closeIfUnauthorized() }
        .task(id: [model.sessionID.uuidString, card?.id ?? ""]) {
            editorSession = nil
            if let workspace, let card { editorSession = model.cardEditingSession(workspace: workspace, projectID: identity.projectID, card: card) }
        }
        .onChange(of: interactionLocked, initial: true) { _, locked in onInteractionLockChanged?(locked) }
        .onDisappear { onInteractionLockChanged?(false) }
        .onChange(of: card?.id) { _, id in
            if id == nil { activeSheet = nil; confirmingArchive = false; composingComment = false }
        }
        .onChange(of: model.signedIn) { _, _ in closeIfUnauthorized() }
        .onChange(of: model.sessionID) { _, _ in
            activeSheet = nil; confirmingArchive = false; composingComment = false
            closeIfUnauthorized()
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.validateSession(); Task { await refresh() } } }
    }

    private var viewer: some View {
        VStack(spacing: 0) {
            if !embedded {
                NativeCardWindowGeometry(identity: identity, resetDemoLayout: model.isDemo && ProcessInfo.processInfo.arguments.contains("--reset-demo-window-layout"))
                    .frame(width: 1, height: 1).accessibilityHidden(true)
            }
            content
        }
        .background {
            if !embedded {
                NativeWindowAccessibility(label: "Card", identifier: "card.window.\(identity.cardID)")
                    .frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Card")
        .accessibilityIdentifier("card.viewer.\(identity.cardID)")
    }

    private var moveAction: some View {
        let column = project?.columns.first { $0.id == card?.columnId }?.name ?? "Column"
        return Button(column, systemImage: "chevron.down") { activeSheet = CardSheet(kind: .move) }
            .disabled(!canEdit).help("Move Card").accessibilityLabel("Move from \(column)")
    }
    private var refreshAction: some View {
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }.disabled(!canRefresh)
    }
    private var canChangeSourceMode: Bool { canRefresh && editorSession?.sessionIsCurrent == true }
    private var canToggleBlocked: Bool { canEdit && editorSession?.canChangeState == true }

    private func toggleSource() {
        guard canChangeSourceMode else { return }
        editorSession?.toggleSource()
    }

    private func toggleBlocked() {
        guard canToggleBlocked, let card, let workspace else { return }
        Task { await setBlocked(!card.isBlocked, card: card, workspace: workspace) }
    }

    private var moreActions: some View {
        NativePullDownMenu(title: "Card actions", systemImage: "ellipsis", label: "More Card actions",
            identifier: "card.actions.\(identity.cardID)", actions: [
            NativeMenuAction(title: editorSession?.sourceMode == true ? "Show Document" : "Edit Markdown Source",
                systemImage: "doc.plaintext", isEnabled: canChangeSourceMode) { toggleSource() },
            NativeMenuAction(title: card?.isBlocked == true ? "Unblock" : "Block",
                isEnabled: canToggleBlocked) { toggleBlocked() },
            NativeMenuAction(title: "Activity…", systemImage: "clock", isEnabled: canShowActivity) {
                guard canShowActivity else { return }; activeSheet = CardSheet(kind: .activity)
            },
            NativeMenuAction(title: card?.archivedAt == nil ? "Archive Card…" : "Restore Card…",
                isEnabled: canArchive, beginsGroup: true) {
                guard canArchive else { return }; confirmingArchive = true
            }
        ])
    }

    private var embeddedLeadingControls: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                moveAction.labelStyle(.titleOnly)
                moveAction.labelStyle(.iconOnly)
            }
            refreshAction.labelStyle(.iconOnly).help("Refresh Card").fixedSize()
            moreActions.fixedSize()
        }
    }

    private var embeddedCloseButton: some View {
        Button("Close Card", systemImage: "xmark") { close() }
            .labelStyle(.iconOnly).help("Close Card")
            .disabled(interactionLocked || interactionDisabled)
            .accessibilityIdentifier("card.close.\(identity.cardID)")
    }

    private var content: some View {
        Group {
            if model.restoring { ProgressView("Opening Card") }
            else if let workspace, let project, let card {
                CardEditor(workspace: workspace, projectID: project.id, card: card,
                    onRefreshFailure: { loadError = $0 }, presentation: .inline,
                    onInteractionLockChanged: { editorInteractionLocked = $0 },
                    cardEditingDisabled: commentInteractionLocked, additionalContent: AnyView(cardComments(card, workspace: workspace, project: project)),
                    additionalContentFocusRequest: composingComment ? commentFocusRequest : nil,
                    headerLeadingContent: embedded ? AnyView(embeddedLeadingControls) : nil,
                    headerTrailingContent: embedded ? AnyView(embeddedCloseButton) : nil)
                    .environment(model)
                    .disabled(interactionDisabled || hasSheet || mutating)
                .sheet(item: $activeSheet) { sheet in
                    switch sheet.kind {
                    case .move:
                        MoveCardSheet(workspace: workspace, projectID: project.id, card: card,
                            onRefreshFailure: { loadError = $0 }, repairInPlace: true).environment(model).id(sheet.id)
                    case .activity:
                        ProjectActivity(workspace: workspace, projectID: project.id, cardID: card.id).environment(model).id(sheet.id)
                    }
                }
                .confirmationDialog(card.archivedAt == nil ? "Archive this Card?" : "Restore this Card to its previous Column?", isPresented: $confirmingArchive, titleVisibility: .visible) {
                    Button(card.archivedAt == nil ? "Archive Card" : "Restore Card", role: card.archivedAt == nil ? .destructive : nil) {
                        Task { await archive(card, workspace: workspace, archived: card.archivedAt == nil) }
                    }
                }
            } else if loading { ProgressView("Loading Card") }
            else {
                ContentUnavailableView {
                    Label("Card unavailable", systemImage: "rectangle")
                } description: {
                    Text(workspace == nil ? "This Workspace is no longer available. Open the board to choose another Project."
                        : loadError ?? "The Card is no longer available. Refresh to check its current state.")
                } actions: {
                    if workspace != nil { Button("Refresh") { Task { await refresh() } }.disabled(!canRefresh) }
                    else { Button("Show Board") { openWindow(id: "board", value: BoardWindowID.main) } }
                    Button(embedded ? "Close Card" : "Close Window") { close() }
                }
            }
        }
    }

    private func cardComments(_ card: Card, workspace: Workspace, project: Project) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if loading { ProgressView("Refreshing Card") }
            if mutating { ProgressView("Updating Card") }
            if let loadError {
                Text(loadError).foregroundStyle(.secondary)
                Button("Retry refresh") { Task { await refresh() } }.disabled(!canRefresh)
            }
            Text(card.comments.isEmpty ? "Comments" : "Comments (\(card.comments.count))")
                .font(.headline).accessibilityAddTraits(.isHeader).accessibilityHeading(.h2)
            ForEach(card.comments) { comment in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(comment.author).fontWeight(.semibold)
                        if let date = ServerTimestamp.date(from: comment.createdAt) {
                            Text(date, style: .relative).font(.subheadline).foregroundStyle(Color.primary)
                        }
                    }.accessibilityElement(children: .combine)
                    Text(verbatim: comment.body).textSelection(.enabled)
                }.padding(.vertical, 4)
                Divider()
            }
            if card.comments.isEmpty { Text("No comments yet").foregroundStyle(.secondary) }
            if composingComment {
                CommentEditor(workspace: workspace, projectID: project.id, cardID: card.id,
                    onRefreshFailure: { loadError = $0 }, presentation: .inline,
                    focusRequest: commentFocusRequest,
                    onClose: { composingComment = false; commentInteractionLocked = false },
                    onInteractionLockChanged: { commentInteractionLocked = $0 })
                    .environment(model)
                    .disabled(interactionDisabled || hasSheet || mutating)
                    .id("comment-composer")
            } else {
                Button("Add Comment") { beginComment() }
                    .disabled(!canEdit).accessibilityIdentifier("card.add-comment.\(identity.cardID)")
                    .padding(.vertical, 4)
            }
        }
    }

    private func beginComment() {
        guard canEdit else { return }; composingComment = true; commentFocusRequest = UUID()
    }
    private func close() {
        if embedded { onClose?() } else { dismissWindow(id: "card", value: identity) }
    }
    private func closeIfUnauthorized() {
        if !model.restoring && (!model.signedIn || model.ownerID != identity.ownerID) { close() }
    }
    private func refresh() async {
        guard let workspace else { return }; loading = true; defer { loading = false }
        do { try await model.loadProject(id: identity.projectID, in: workspace); loadError = nil }
        catch {
            guard !(error is CancellationError) else { return }; loadError = error.localizedDescription
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
        }
    }
    private func setBlocked(_ blocked: Bool, card: Card, workspace: Workspace) async {
        guard canEdit, let editorSession, editorSession.canChangeState else { return }
        mutating = true
        defer { mutating = false }
        do {
            try await model.setBlocked(blocked, card: card, projectID: identity.projectID, in: workspace,
                onRefreshFailure: { loadError = $0 })
        } catch {
            guard !(error is CancellationError), editorSession.sessionIsCurrent else { return }
            loadError = error.localizedDescription
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
        }
    }
    private func archive(_ card: Card, workspace: Workspace, archived: Bool) async {
        mutating = true; defer { mutating = false }
        do {
            try await model.archive(card, projectID: identity.projectID, in: workspace, archived: archived,
                onRefreshFailure: { loadError = $0 })
        } catch {
            guard !(error is CancellationError) else { return }
            loadError = model.isConflict(error) ? "The Card changed. Refresh and review it before trying again." : error.localizedDescription
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
        }
    }
}

struct MoveCardSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    let workspace: Workspace
    let projectID: String
    let card: Card
    let repairInPlace: Bool
    var onRefreshFailure: ((String) -> Void)? = nil
    @State private var columnID: String
    @State private var saving = false
    @State private var reloading = false
    @State private var errorMessage: String?
    @State private var openingSession: UUID?
    @State private var editingSession: SharedCardEditingSession?

    private var pendingOperation: Bool { editingSession?.pendingMove != nil || editingSession?.pending.submitted != nil || editingSession?.pending.confirmed != nil }
    private var moveLabel: String { pendingOperation ? (editingSession?.confirmationLabel ?? "Check Saved Destination") : "Move" }
    private var project: Project? { model.project(id: projectID, in: workspace) }
    private var latest: Card? { project?.cards.first { $0.id == card.id } }
    private var validDestination: Bool { project?.columns.contains { $0.id == columnID } == true }
    private var readOnly: Bool { latest == nil || latest?.archivedAt != nil || project?.archivedAt != nil || !model.canEditProject(id: projectID, in: workspace) }

    init(workspace: Workspace, projectID: String, card: Card, onRefreshFailure: ((String) -> Void)? = nil, repairInPlace: Bool = false) {
        self.workspace = workspace; self.projectID = projectID; self.card = card; self.repairInPlace = repairInPlace
        self.onRefreshFailure = onRefreshFailure
        _columnID = State(initialValue: card.columnId)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Card", value: latest?.title ?? card.title)
                    Picker("Column", selection: $columnID) {
                        ForEach(project?.columns.sorted { $0.position < $1.position } ?? []) { Text($0.name).tag($0.id) }
                    }.disabled(saving || reloading || readOnly || pendingOperation)
                    if readOnly { Text("This Card or its Project is unavailable or archived. Reload to check its current state.") }
                    else if !validDestination { Text("This Column is no longer available. Choose another Column.") }
                    else if columnID == latest?.columnId { Text("The Card is already in the selected Column.") }
                    if let intent = editingSession?.pendingMove {
                        LabeledContent("Retained destination", value: project?.columns.first { $0.id == intent.columnID }?.name ?? intent.columnID)
                        Text(intent.confirmedCard == nil ? "This Move is unconfirmed. Check saved placement before starting another action." : "Move confirmed. Finish local cleanup without moving again.")
                    } else if pendingOperation { Text("Check the earlier Card save before starting a separate Move.") }
                    if saving { ProgressView(moveLabel) }
                    if reloading { ProgressView("Reloading Card") }
                    if let editingSession, !editingSession.findings.isEmpty {
                        ForEach(editingSession.findings, id: \.ruleId) { finding in
                            Button(finding.message) {
                                editingSession.revealFinding(finding)
                                dismiss()
                                if !repairInPlace {
                                    openWindow(id: "card", value: CardWindowID(ownerID: model.ownerID,
                                        workspaceID: workspace.id, projectID: projectID, cardID: card.id))
                                }
                            }.accessibilityHint("Edit Markdown at line \(finding.line)")
                        }
                    } else if let errorMessage { Text(errorMessage).textSelection(.enabled) }
                    Button("Reload Latest Card") { Task { await reload() } }.disabled(saving || reloading)
                }
            }.formStyle(.grouped)
            .navigationTitle("Move Card")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(moveLabel) { Task { await move() } }.keyboardShortcut(.defaultAction)
                        .disabled(saving || reloading || (!pendingOperation && (readOnly || !validDestination || columnID == latest?.columnId)))
                }
            }
        }
        .frame(minWidth: 420, minHeight: 280)
        .interactiveDismissDisabled(saving)
        .task {
            openingSession = model.sessionID
            editingSession = model.cardEditingSession(workspace: workspace, projectID: projectID, card: latest ?? card)
            if let intent = editingSession?.pendingMove { columnID = intent.columnID }
        }
    }

    private func reload() async {
        guard openingSession == model.sessionID, model.signedIn else { return }
        reloading = true
        defer { reloading = false }
        do { try await model.loadProject(id: projectID, in: workspace); errorMessage = nil }
        catch {
            guard openingSession == model.sessionID, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
        }
    }

    private func move() async {
        guard openingSession == model.sessionID, model.signedIn, !saving, (pendingOperation || (!readOnly && validDestination)) else { return }
        saving = true
        defer { saving = false }
        do {
            let moved = try await model.moveCard(cardID: card.id, to: columnID, projectID: projectID, in: workspace,
                onRefreshFailure: onRefreshFailure)
            if openingSession == model.sessionID {
                if editingSession?.pendingMove != nil { errorMessage = editingSession?.persistenceError }
                else if moved.columnId == columnID { dismiss() }
                else { errorMessage = editingSession?.savedMessage }
            }
        } catch {
            guard openingSession == model.sessionID, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
        }
    }
}
