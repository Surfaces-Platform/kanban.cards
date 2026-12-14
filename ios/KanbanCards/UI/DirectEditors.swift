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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Bindable var session: CardEditingSession
    @State private var sheet: CardSheet?
    @State private var confirmingRevert = false
    @State private var confirmingLeave = false
    @State private var sourceMode = false
    @State private var focusLine: Int?
    @State private var recoveryExpanded = true

    private enum CardSheet: String, Identifiable {
        case comments, activity
        var id: Self { self }
    }

    private var columns: [Column] { (model.loadedProjects[session.projectID]?.columns ?? []).sorted { $0.position < $1.position } }
    private var column: String { columns.first { $0.id == session.latest.columnId }?.name ?? session.latest.columnId }
    private var frozen: Bool { session.busy || session.unresolvedOperation || session.pending.confirmed != nil || session.readOnly }
    private var unconfirmed: Bool {
        session.unresolvedOperation && !session.savingText && (session.pending.autosaveRequested != true || session.pending.move != nil)
    }
    private var privateDraft: Bool {
        !frozen && session.dirty && session.conflicts.isEmpty && session.pending.autosaveRequested != true
    }
    private var recoveryTitle: String? {
        if session.loadFailed { return "Retained draft could not be opened" }
        if session.persistenceFailed { return "Local draft protection failed" }
        if session.pending.confirmed != nil && !session.savingText { return "Finish local recovery" }
        if session.legacyNeedsScope { return "Confirm retained draft Workspace" }
        if !session.findings.isEmpty { return "Check the document" }
        if !session.conflicts.isEmpty { return "Review conflicting changes" }
        if unconfirmed { return "Previous change needs review" }
        if session.readOnly && session.dirty { return "Local draft recovery" }
        return nil
    }

    var body: some View {
        NativeCardDocumentEditor(document: Binding(
            get: { session.pending.draft.canonicalSource },
            set: { source in session.setDocument(source); focusLine = nil }
        ), sourceMode: sourceMode, isEditable: !session.textLocked, focusLine: focusLine,
            onCompositionChange: { session.setComposing($0) })
        .id(ObjectIdentifier(session))
        .disabled(session.textLocked)
        .environment(\.nativeCardDocumentFillsPage, true)
        .padding(.horizontal)
        .padding(.top, 8)
        .safeAreaInset(edge: .top, spacing: 0) { notices }
        .navigationTitle(session.latest.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(session.hasUnprotectedText)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    ForEach(columns.filter { $0.id != session.latest.columnId }) { target in
                        Button("Move to \(target.name)") { Task { await session.move(to: target.id) } }
                    }
                } label: {
                    Label(column, systemImage: "chevron.down").labelStyle(.titleAndIcon)
                }
                .accessibilityIdentifier("card.move")
                .accessibilityLabel("Move from " + column)
                .disabled(frozen || columns.count < 2)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Comments", systemImage: "bubble.left") { sheet = .comments }
                    .accessibilityIdentifier("card.comments")
                    .accessibilityValue(Text("\(session.latest.comments.count)"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Activity", systemImage: "clock") { sheet = .activity }
                        .accessibilityIdentifier("card.activity")
                    Button(sourceMode ? "Show Document" : "Edit Markdown source") {
                        focusLine = nil; sourceMode.toggle()
                    }
                    if !session.projectReadOnly && session.latest.archivedAt == nil {
                        Button(session.latest.isBlocked ? "Unblock" : "Block") {
                            Task { await session.changeState(.blocked(!session.latest.isBlocked)) }
                        }.disabled(frozen)
                    }
                    if !session.projectReadOnly {
                        Button(session.latest.archivedAt == nil ? "Archive Card" : "Restore Card",
                               role: session.latest.archivedAt == nil ? .destructive : nil) {
                            Task { await session.changeState(.archived(session.latest.archivedAt == nil)) }
                        }.disabled(session.busy || session.unresolvedOperation || session.pending.confirmed != nil || session.unavailable || session.legacyNeedsScope || session.loadFailed)
                    }
                    if !frozen && session.dirty {
                        Button("Revert", role: .destructive) { confirmingRevert = true }
                    }
                }.accessibilityIdentifier("card.more")
            }
        }
        .sheet(item: $sheet) { selected in
            NavigationStack {
                Group {
                    switch selected {
                    case .comments:
                        CommentsView(workspace: session.workspace, projectID: session.projectID, cardID: session.cardID,
                            readOnly: session.projectReadOnly, onDone: { sheet = nil })
                    case .activity:
                        ActivityView(projectID: session.projectID, cardID: session.cardID)
                            .task { await refreshActivity() }
                            .refreshable { await refreshActivity() }
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if selected == .activity {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { sheet = nil }.accessibilityIdentifier("card.sheet.done")
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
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

    private func refreshActivity() async {
        do { try await model.loadProject(id: session.projectID, in: session.workspace) }
        catch { if !Task.isCancelled { model.handle(error) } }
    }

    @ViewBuilder private var notices: some View {
        if session.projectReadOnly {
            Text("Archived Project. This Card is read-only. Confirming a retained draft protects it on this iPhone without changing server data.")
                .accessibilityIdentifier("archive.notice")
                .padding(.horizontal)
        } else if session.latest.archivedAt != nil {
            Text("Archived. Restore before editing; local text is retained.").padding(.horizontal)
        }
        if session.latest.isBlocked {
            Label("Blocked", systemImage: "hand.raised").accessibilityIdentifier("card.blocked")
        }
        if let title = recoveryTitle {
            DisclosureGroup(isExpanded: $recoveryExpanded) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) { recoveryControls }
                    .padding(.vertical, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .containerRelativeFrame(.vertical, count: 5, span: 2, spacing: 0)
            } label: { Text(title).font(.headline) }
            .padding(.horizontal)
        } else if session.unavailable {
            Text("Unavailable. Your local text is retained.").padding(.horizontal)
        } else if privateDraft {
            recoveryButton("Publish draft from this iPhone", identifier: "card.save") {
                Task { await session.save() }
            }
        } else if session.waitingToSync {
            recoveryButton("Saved on this iPhone · Try syncing again", identifier: "card.retry-sync") {
                session.flushAutosave()
            }
        } else if (session.rejectedEdit || session.actionNeedsAttention), let message = session.message {
            Text(message).textSelection(.enabled).padding(.horizontal)
        }
    }

    private func recoveryButton(_ title: LocalizedStringKey, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 14)
                .padding(.horizontal)
                .contentShape(.rect)
        }
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var recoveryControls: some View {
        if session.loadFailed {
            Text("Retry reading the retained record to recover your draft.")
            Button("Retry reading retained draft") { session.retryLoading() }
            if let text = session.retainedRecordText {
                Button("Copy retained record") { UIPasteboard.general.string = text }
                ShareLink("Export retained record", item: text)
            }
        }
        if session.legacyNeedsScope {
            Text("Confirm the original Workspace before recovering this older draft.")
            Text(session.workspace.url.absoluteString).textSelection(.enabled)
            if session.projectReadOnly {
                LabeledContent("Project", value: model.loadedProjects[session.projectID]?.name ?? session.projectID)
                LabeledContent("Saved Card", value: session.latest.title)
            }
            Button("This is the original Workspace") { session.recoverLegacy() }
                .disabled(session.pending.draft.id != session.cardID)
            let record = String(decoding: (try? JSONEncoder().encode(session.pending)) ?? Data(), as: UTF8.self)
            Button("Copy retained draft") { UIPasteboard.general.string = record }
            ShareLink("Export retained draft", item: record)
        }
        if !session.loadFailed && (session.persistenceFailed || (session.readOnly && session.dirty)) {
            if session.persistenceFailed {
                Text("Keep this card open until the text is saved or you’ve copied it.")
                Button("Retry local protection") { session.persist(); session.flushAutosave() }
            }
            Button("Copy draft") { UIPasteboard.general.string = session.recoveryText }
            ShareLink("Export draft", item: session.recoveryText)
            if session.hasUnprotectedText {
                Button("Leave card…", role: .destructive) { confirmingLeave = true }
                    .confirmationDialog("Leave this card? Your latest edits could be lost if the app closes.", isPresented: $confirmingLeave, titleVisibility: .visible) {
                        Button("Leave card", role: .destructive) { dismiss() }
                        Button("Keep editing", role: .cancel) {}
                    }
            }
        }
        if let requested = session.pending.move {
            LabeledContent("Requested Column", value: columns.first { $0.id == requested.columnId }?.name ?? requested.columnId)
        }
        if unconfirmed && !session.legacyNeedsScope && !session.projectReadOnly {
            Button("Reconcile saved values") { Task { await session.save() } }.disabled(session.busy)
        }
        if session.pending.confirmed != nil && !session.legacyNeedsScope && !session.projectReadOnly {
            Button("Retry cleanup") { Task { await session.save() } }.disabled(session.busy)
        }
        ForEach(Array(session.findings.enumerated()), id: \.offset) { _, finding in
            Button("\(finding.message)  ·  Line \(finding.line)") {
                sourceMode = true; focusLine = finding.line; recoveryExpanded = false
            }
        }
        ForEach(CardDraftField.allCases.filter { session.conflicts.contains($0) }, id: \.self) { field in
            Section("Resolve \(field.label)") {
                Text("Your draft: \(session.pending.draft.value(for: field))").textSelection(.enabled)
                Text("Saved: \(field == .document ? session.pending.draft.savedDocumentChoice ?? CardDraft(card: session.latest).canonicalSource : CardDraft(card: session.latest).value(for: field))").textSelection(.enabled)
                Button("Use saved \(field.label)") { session.resolve(field, useSaved: true) }
                if field == .placement {
                    Button("Move to retained destination") { Task { await session.move(to: session.pending.draft.columnId) } }
                        .disabled(!columns.contains { $0.id == session.pending.draft.columnId })
                } else {
                    Button("Keep my \(field.label)") { session.resolve(field, useSaved: false) }
                }
            }.disabled(session.busy || session.unresolvedOperation || session.projectReadOnly)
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
            ToolbarItem(placement: .confirmationAction) {
                Button(session.pending.confirmed != nil ? "Retry cleanup" : session.pending.submitted != nil ? "Retry Post" : "Post") {
                    Task { if await session.post() { dismiss() } }
                }
                    .disabled(session.busy || session.loadFailed || session.legacyNeedsScope || !session.authorized || projectReadOnly || (session.pending.confirmed == nil && session.pending.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .navigationBarBackButtonHidden(session.busy || (session.persistenceFailed && !session.pending.body.isEmpty))
        .interactiveDismissDisabled(session.busy || (session.persistenceFailed && !session.pending.body.isEmpty))
        .confirmationDialog("Discard this unsubmitted Comment draft?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Comment draft", role: .destructive) {
                guard !projectReadOnly else { return }
                session.discard()
            }
        }
        .onChange(of: session.pending.body) { _, _ in session.persist() }
        .onDisappear { session.persist() }
    }
}
