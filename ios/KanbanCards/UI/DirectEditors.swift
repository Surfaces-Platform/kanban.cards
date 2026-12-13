import SwiftUI
import UIKit

// A Form row proposes its own height to nested text views. Measure the visible
// Form instead so the document uses the page and shrinks with the keyboard.
struct CardDocumentViewport: ViewModifier {
    @State private var editorHeight: CGFloat?

    func body(content: Content) -> some View {
        content
            .environment(\.nativeCardDocumentHeight, editorHeight)
            .onGeometryChange(for: CGFloat.self) { geometry in
                // NavigationStack and the sheet have already proposed their
                // keyboard-safe layout to the Form. Subtracting their safe-area
                // insets here a second time shortens the writing surface.
                max(180, (geometry.size.height * 2 / 3).rounded())
            } action: { editorHeight = $0 }
    }
}

struct DirectCardForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var session: CardEditingSession
    @State private var confirmingRevert = false
    @State private var sourceMode = false
    @State private var focusLine: Int?
    private var columns: [Column] { (model.loadedProjects[session.projectID]?.columns ?? []).sorted { $0.position < $1.position } }
    private var frozen: Bool { session.busy || session.unresolvedOperation || session.pending.confirmed != nil || session.readOnly }

    var body: some View {
        ScrollViewReader { scroll in editor(scroll) }
    }

    private func editor(_ scroll: ScrollViewProxy) -> some View {
        Form {
            if session.projectReadOnly {
                Section {
                    Text("Archived Project. This Card is read-only. Confirming a retained draft protects it on this iPhone without changing server data.")
                        .accessibilityIdentifier("archive.notice")
                }
            }
            if session.loadFailed {
                Section("Retained draft could not be opened") {
                    Text("The original record is unchanged. Retry reading before editing or saving.")
                    Button("Retry reading retained draft") { session.retryLoading() }
                    if let text = session.retainedRecordText {
                        Button("Copy retained record") { UIPasteboard.general.string = text }
                        ShareLink("Export retained record", item: text)
                    }
                }
            }
            if session.legacyNeedsScope {
                Section("Confirm retained draft Workspace") {
                    Text("This older draft did not record its Workspace. Confirm this is its original Workspace before editing or retrying any request.")
                    Text(session.workspace.url.absoluteString).textSelection(.enabled)
                    if session.projectReadOnly {
                        LabeledContent("Project", value: model.loadedProjects[session.projectID]?.name ?? session.projectID)
                        LabeledContent("Saved Card", value: session.latest.title)
                    }
                    Button("This is the original Workspace") { session.recoverLegacy() }
                        .disabled(session.pending.draft.id != session.cardID)
                    Button("Copy retained draft") { UIPasteboard.general.string = String(decoding: (try? JSONEncoder().encode(session.pending)) ?? Data(), as: UTF8.self) }
                    ShareLink("Export retained draft", item: String(decoding: (try? JSONEncoder().encode(session.pending)) ?? Data(), as: UTF8.self))
                }
            }
            Section {
                Text(session.editingStatus)
                    .accessibilityIdentifier("card.editing-state")
                if session.latest.isBlocked {
                    Label("Blocked", systemImage: "hand.raised").accessibilityIdentifier("card.blocked")
                }
                if let message = session.message { Text(message).textSelection(.enabled) }
                if session.latest.archivedAt != nil && !session.projectReadOnly { Text("Archived. Restore before editing; local text is retained.") }
                if session.unavailable { Text("Unavailable. Local recovery does not recreate the resource.") }
                if let requested = session.pending.move {
                    LabeledContent("Requested Column", value: columns.first { $0.id == requested.columnId }?.name ?? requested.columnId)
                    Text("The requested destination is not confirmed. Saved placement is shown below.")
                }
                if session.unresolvedOperation && !session.legacyNeedsScope && !session.projectReadOnly {
                    Button("Reconcile saved values") { Task { await session.save() } }.disabled(session.busy)
                }
                if session.pending.confirmed != nil && !session.legacyNeedsScope && !session.projectReadOnly {
                    Button("Retry cleanup") { Task { await session.save() } }.disabled(session.busy)
                }
            }
            if !session.loadFailed && (session.persistenceFailed || (session.readOnly && session.dirty)) {
                Section(session.persistenceFailed ? "Local draft protection failed" : "Local draft recovery") {
                    if session.persistenceFailed {
                        Text("The newest text remains in this app while it stays open. Relaunch can recover only data successfully written to this iPhone.")
                        Button("Retry local protection") { session.persist() }
                    } else { Text("The resource is read-only. Copy or export the retained local draft without changing server data.") }
                    Button("Copy draft") { UIPasteboard.general.string = session.recoveryText }
                    ShareLink("Export draft", item: session.recoveryText)
                }
            }
            if !session.findings.isEmpty {
                Section("Check the document") {
                    ForEach(Array(session.findings.enumerated()), id: \.offset) { _, finding in
                        Button("\(finding.message)  ·  Line \(finding.line)") {
                            scroll.scrollTo("card.document-editor", anchor: .top)
                            focusLine = finding.line
                            sourceMode = true
                        }
                    }
                }
                .id("card.findings")
            }
            Section {
                NativeCardDocumentEditor(document: Binding(
                    get: { session.pending.draft.canonicalSource },
                    set: { source in
                        session.setDocument(source)
                        focusLine = nil
                    }
                ), sourceMode: sourceMode, isEditable: !session.textLocked, focusLine: focusLine,
                    onCompositionChange: { session.setComposing($0) })
                .id(ObjectIdentifier(session))
                .disabled(session.textLocked)
                .id("card.document-editor")
            }
            ForEach(CardDraftField.allCases.filter { session.conflicts.contains($0) }, id: \.self) { field in
                Section("Resolve \(field.label)") {
                    Text("Your draft: \(session.pending.draft.value(for: field))").textSelection(.enabled)
                    Text("Saved: \(field == .document ? session.pending.draft.savedDocumentChoice ?? CardDraft(card: session.latest).canonicalSource : CardDraft(card: session.latest).value(for: field))").textSelection(.enabled)
                    Button("Use saved \(field.label)") { session.resolve(field, useSaved: true) }
                    if field == .placement {
                        Button("Move to retained destination") { Task { await session.move(to: session.pending.draft.columnId) } }
                            .disabled(!columns.contains { $0.id == session.pending.draft.columnId })
                        Text("Saving text never enacts a retained destination. Choose saved placement or a separate Move.")
                    } else {
                        Button("Keep my \(field.label)") { session.resolve(field, useSaved: false) }
                    }
                }.disabled(session.busy || session.unresolvedOperation || session.projectReadOnly)
            }
            Section {
                NavigationLink("Comments (\(session.latest.comments.count))") {
                    CommentsView(workspace: session.workspace, projectID: session.projectID, cardID: session.cardID, readOnly: session.projectReadOnly)
                }
                NavigationLink("Activity") { ActivityView(projectID: session.projectID, cardID: session.cardID) }
                Button("Refresh") { Task { await session.refresh() } }.disabled(session.busy || session.loadFailed)
            }
        }
        .modifier(CardDocumentViewport())
        .onChange(of: session.findings) { _, next in
            if !next.isEmpty && session.pending.autosaveRequested != true { scroll.scrollTo("card.findings", anchor: .top) }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(session.latest.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden((session.busy && !session.savingText) || session.persistenceFailed)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    ForEach(columns.filter { $0.id != session.latest.columnId }) { column in
                        Button("Move to \(column.name)") { Task { await session.move(to: column.id) } }
                    }
                } label: {
                    Label(columns.first { $0.id == session.latest.columnId }?.name ?? session.latest.columnId,
                          systemImage: "chevron.down")
                        .labelStyle(.titleAndIcon)
                }
                .accessibilityIdentifier("card.move")
                .accessibilityLabel("Move from " + (columns.first { $0.id == session.latest.columnId }?.name ?? session.latest.columnId))
                .disabled(frozen || columns.count < 2)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Save") { Task { await session.save() } }
                    .disabled(frozen || !session.conflicts.isEmpty || !session.dirty)
                    .keyboardShortcut("s", modifiers: .command)
                    .accessibilityIdentifier("card.save")
            }
            ToolbarItem(placement: .secondaryAction) {
                Button(sourceMode ? "Show Document" : "Edit Markdown source") {
                    focusLine = nil
                    sourceMode.toggle()
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                if !session.projectReadOnly && session.latest.archivedAt == nil {
                    Button(session.latest.isBlocked ? "Unblock" : "Block") {
                        Task { await session.changeState(.blocked(!session.latest.isBlocked)) }
                    }.disabled(frozen)
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                if !session.projectReadOnly {
                    Button(session.latest.archivedAt == nil ? "Archive Card" : "Restore Card", role: session.latest.archivedAt == nil ? .destructive : nil) {
                        Task { await session.changeState(.archived(session.latest.archivedAt == nil)) }
                    }.disabled(session.busy || session.unresolvedOperation || session.pending.confirmed != nil || session.unavailable || session.legacyNeedsScope || session.loadFailed)
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Revert", role: .destructive) { confirmingRevert = true }
                    .disabled(session.busy || session.loadFailed || session.legacyNeedsScope || session.unresolvedOperation || session.pending.confirmed != nil || session.projectReadOnly || !session.dirty)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { session.persist(); if !session.persistenceFailed { dismiss() } }
                    .disabled((session.busy && !session.savingText) || session.persistenceFailed)
            }
        }
        .confirmationDialog("Revert local edits to the latest saved Card? No server write will be undone.", isPresented: $confirmingRevert, titleVisibility: .visible) {
            Button("Revert local edits", role: .destructive) { Task { await session.revert() } }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await session.followChanges() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.flushAutosave() }
        }
        .onDisappear {
            session.setComposing(false)
            session.persist()
            session.flushAutosave()
        }
    }
}

struct CoordinatedCommentForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var session: CommentEditingSession
    @State private var confirmingDiscard = false
    private var projectReadOnly: Bool { model.loadedProjects[session.projectID]?.archivedAt != nil }
    var body: some View {
        NavigationStack {
            Form {
                if projectReadOnly {
                    Section { Text("Archived Project. Comments are read-only; your local draft is retained.") }
                }
                if session.loadFailed {
                    Section("Retained Comment could not be opened") {
                        Text("The original record is unchanged. Retry reading before editing, posting, or discarding.")
                        Button("Retry reading retained Comment") { session.retryLoading() }
                        if let text = session.retainedRecordText {
                            Button("Copy retained record") { UIPasteboard.general.string = text }
                            ShareLink("Export retained record", item: text)
                        }
                    }
                }
                if session.legacyNeedsScope {
                    Section("Confirm retained Comment Workspace") {
                        Text("This older Comment did not record its Workspace. Confirm its original Workspace before posting or retrying.")
                        Text(session.workspace.url.absoluteString).textSelection(.enabled)
                        Button("This is the original Workspace") { session.recoverLegacy() }
                        Button("Copy retained Comment") { UIPasteboard.general.string = String(decoding: (try? JSONEncoder().encode(session.pending)) ?? Data(), as: UTF8.self) }
                        ShareLink("Export retained Comment", item: String(decoding: (try? JSONEncoder().encode(session.pending)) ?? Data(), as: UTF8.self))
                    }
                }
                if let message = session.message { Section { Text(message).textSelection(.enabled) } }
                if session.pending.submitted != nil {
                    Section { Text("Comment outcome unconfirmed. Retry the same submitted text and operation; closing does not undo a server write.") }
                }
                if session.persistenceFailed {
                    Section("Local Comment protection failed") {
                        Text("Only this running app may hold the newest text. Retry or copy/export before leaving.")
                        Button("Retry local protection") { session.persist() }
                        Button("Copy Comment") { UIPasteboard.general.string = session.pending.body }
                        ShareLink("Export Comment", item: session.pending.body)
                    }
                }
                Section("Comment") {
                    TextEditor(text: $session.pending.body).accessibilityLabel("Comment").accessibilityIdentifier("comment-body")
                }.disabled(session.busy || session.frozen || !session.authorized || projectReadOnly)
                Button("Discard Comment draft", role: .destructive) { confirmingDiscard = true }
                    .disabled(session.busy || session.frozen || projectReadOnly)
            }
            .navigationTitle("Add Comment")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { session.persist(); if !session.persistenceFailed { dismiss() } }
                        .disabled(session.busy || session.persistenceFailed)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(session.pending.confirmed != nil ? "Retry cleanup" : session.pending.submitted != nil ? "Retry Post" : "Post") { Task { await session.post() } }
                        .disabled(session.busy || session.loadFailed || session.legacyNeedsScope || !session.authorized || projectReadOnly || (session.pending.confirmed == nil && session.pending.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .interactiveDismissDisabled(session.busy || session.persistenceFailed)
            .confirmationDialog("Discard this unsubmitted Comment draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Comment draft", role: .destructive) {
                    guard !projectReadOnly else { return }
                    session.discard()
                }
            }
        }
        .onChange(of: session.pending.body) { _, _ in session.persist() }
        .onDisappear { session.persist() }
    }
}
