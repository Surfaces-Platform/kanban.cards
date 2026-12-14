import SwiftUI

struct SharedCardEditorView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var editorID = UUID()
    @Environment(\.isEnabled) private var isEnabled
    @Bindable var session: SharedCardEditingSession
    var presentation: CardEditor.Presentation
    var onInteractionLockChanged: ((Bool) -> Void)? = nil
    var cardEditingDisabled = false
    var additionalContent: AnyView? = nil
    var additionalContentFocusRequest: UUID? = nil
    var headerLeadingContent: AnyView? = nil
    var headerTrailingContent: AnyView? = nil
    @State private var confirmingRevert = false
    @State private var confirmingAlternativeRemoval = false

    private var commandsEnabled: Bool {
        isEnabled && !cardEditingDisabled && !confirmingRevert && !confirmingAlternativeRemoval
    }

    private var interactionLocked: Bool {
        session.interactionLocked || confirmingRevert || confirmingAlternativeRemoval
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasHeaderContent {
                ViewThatFits(in: .horizontal) {
                    combinedHeader(compact: false)
                    combinedHeader(compact: true)
                }
                .controlSize(.small)
                .frame(minHeight: 24)
                .padding(.horizontal)
                .padding(.vertical, 12)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Card controls")
                .accessibilityIdentifier("card.control-strip.\(session.cardID)")
            } else {
                HStack {
                    draftStatus
                    Spacer(minLength: 8)
                    revertButton(compact: false)
                    saveButton(compact: false)
                }
                .padding()
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Card edit controls")
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if hasHeaderContent { draftStatus }
                        editorForm
                        if let additionalContent {
                            additionalContent
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("card-comments")
                                .task(id: additionalContentFocusRequest) {
                                    guard additionalContentFocusRequest != nil else { return }
                                    proxy.scrollTo("card-comments", anchor: .bottom)
                                }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("card.contents-scroll.\(session.cardID)")
            }
        }
        .frame(minWidth: presentation == .inline ? 320 : 500, maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Card")
        .accessibilityIdentifier("card.inline-editor.\(session.cardID)")
        .focusedSceneValue(\.cardDraftActions, CardDraftActions(
            canSave: commandsEnabled && session.canSave, canRevert: commandsEnabled && session.canRevert,
            save: {
                guard commandsEnabled, session.canSave else { return }
                Task { await session.save() }
            },
            revert: { if commandsEnabled && session.canRevert { confirmingRevert = true } }))
        .onChange(of: interactionLocked, initial: true) { _, locked in onInteractionLockChanged?(locked) }
        .onDisappear {
            session.compositionChanged(in: editorID, active: false)
            session.flushAutosave()
            onInteractionLockChanged?(false)
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await session.followVisibleCard() }
            else { session.flushAutosave() }
        }
        .task {
            if session.pending.confirmed != nil { await session.retryRefresh() }
            else if session.pending.requiresConflictReview == true { await session.reviewConflict() }
        }
        .confirmationDialog("Revert changes to this Card?", isPresented: $confirmingRevert, titleVisibility: .visible) {
            Button("Revert Changes", role: .destructive) { Task { await session.revert() } }
                .accessibilityIdentifier("editor.revert-confirm")
            Button("Keep Changes", role: .cancel) {}
        } message: {
            Text(session.pending.submitted == nil
                ? "Your unsaved edits and other retained drafts for this Card will be replaced by the latest saved values in every open view."
                : "A previous request may already have saved changes. Revert loads the latest saved Card and removes the local draft in every open view.")
        }
        .confirmationDialog("Remove the other retained drafts?", isPresented: $confirmingAlternativeRemoval, titleVisibility: .visible) {
            Button("Keep Current Draft and Remove Others", role: .destructive) { session.keepCurrentDraftRemovingAlternatives() }
                .accessibilityIdentifier("editor.keep-current-confirm")
            Button("Keep All Drafts", role: .cancel) {}
        } message: {
            Text("The current draft stays in this Workspace. Other candidates stop appearing here. Earlier source copies are preserved because they do not identify a server origin.")
        }
    }

    private var hasHeaderContent: Bool { headerLeadingContent != nil || headerTrailingContent != nil }

    private func combinedHeader(compact: Bool) -> some View {
        HStack(spacing: 6) {
            if let headerLeadingContent { headerLeadingContent }
            Spacer(minLength: 8)
            revertButton(compact: compact).fixedSize()
            saveButton(compact: compact).fixedSize()
            if let headerTrailingContent { headerTrailingContent.fixedSize() }
        }
    }

    @ViewBuilder private var draftStatus: some View {
        Text(session.syncStatus)
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("card.sync-status")
    }

    private func revertButton(compact: Bool) -> some View {
        Button { confirmingRevert = true } label: {
            if compact { Label("Revert", systemImage: "arrow.uturn.backward").labelStyle(.iconOnly) }
            else { Text("Revert") }
        }
            .help("Revert Card Changes")
            .accessibilityLabel("Revert")
            .disabled(!commandsEnabled || !session.canRevert)
            .accessibilityIdentifier("editor.revert")
    }

    private func saveButton(compact: Bool) -> some View {
        Button { Task { await session.save() } } label: {
            if compact { Label(session.confirmationLabel, systemImage: "square.and.arrow.down").labelStyle(.iconOnly) }
            else { Text(session.confirmationLabel) }
        }
            .help(session.confirmationLabel)
            .accessibilityLabel(session.confirmationLabel)
            .disabled(!commandsEnabled || !session.canSave)
            .accessibilityIdentifier("editor.save")
    }

    private var editorForm: some View {
        Form {
            if !session.savingDocument {
                if session.saving {
                    Section { ProgressView(session.pending.confirmed == nil ? "Saving Card…" : "Card saved. Finishing…") }
                } else if session.pending.confirmed != nil {
                    Section { Text("Card saved. Finish recording the saved values before continuing.") }
                } else if session.pending.submitted != nil && !session.autosaveRequested {
                    Section { Text("The save result is uncertain. Check the saved Card to reconcile your draft.") }
                }
            }
            if let intent = session.pendingMove {
                Section("Retained Move") {
                    LabeledContent("Requested Column", value: session.columns.first { $0.id == intent.columnID }?.name ?? intent.columnID)
                    Text(intent.confirmedCard == nil ? "The Move result is unconfirmed. Read saved placement before another Save or Move." : "Move confirmed. Retry local cleanup without moving again.")
                    Button(session.confirmationLabel) { Task { await session.save() } }.disabled(session.saving)
                        .accessibilityIdentifier("editor.reconcile-move")
                }
            }
            if session.recoveredDraft {
                Section {
                    Text(session.autosaveRequested ? "Recovered draft. Your edits will sync when possible."
                        : "Recovered draft. Choose Save to share this earlier draft, or continue editing to enable autosave.")
                        .accessibilityIdentifier("editor.draft-status")
                }
            }
            if let persistenceError = session.persistenceError {
                Section("Local draft") {
                    Text(persistenceError)
                    DraftRecoveryActions(text: session.recoveryText, filename: "card-draft", isActive: session.sessionIsCurrent) { session.errorMessage = $0 }
                    Button("Retry Saving Local Draft") { session.persist() }.disabled(session.saving)
                }
            }
            if let errorMessage = session.errorMessage {
                Section {
                    Text(errorMessage).textSelection(.enabled).accessibilityIdentifier("editor.error")
                    if session.draftLoadFailed {
                        Button("Retry Loading Draft") { session.retryLoading() }
                            .accessibilityIdentifier("editor.retry-draft")
                    } else {
                        Button("Dismiss") { session.errorMessage = nil }
                    }
                }
            }
            if let refreshError = session.refreshError {
                Section("Saved; refresh failed") {
                    Text(refreshError)
                    Button("Retry Refresh") { Task { await session.retryRefresh() } }.disabled(session.saving)
                        .accessibilityIdentifier("editor.retry-refresh")
                }
            }
            if !session.alternatives.isEmpty {
                Section("Other retained drafts") {
                    Text("Different local drafts were recovered from earlier views. Choose the draft you want to keep, then remove the others before saving.")
                    ForEach(session.alternatives) { alternative in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(alternative.label).font(.headline)
                            Text(alternative.pending.draft.title)
                            Text(alternative.pending.draft.body).lineLimit(4).textSelection(.enabled)
                            Button("Use Recovered Draft in This Workspace") { session.useAlternative(id: alternative.id) }
                                .accessibilityIdentifier("editor.use-alternative.\(alternative.id)")
                        }
                    }
                    Button("Keep Current Draft and Remove Others…") { confirmingAlternativeRemoval = true }
                        .accessibilityIdentifier("editor.keep-current")
                }.disabled(session.saving || session.reviewingConflict)
            }
            if session.isReadOnly {
                Section { Text("This Card or its Project is unavailable, archived, or read-only. Your local draft is retained.") }
            }
            if session.isDirty && session.pending.draft.documentTitleIsMissing {
                Text("Enter a title on the first line.").font(.caption)
                    .accessibilityIdentifier("editor.validation")
            }
            if !session.findings.isEmpty {
                Section("Check the document") {
                    ForEach(session.findings, id: \.ruleId) { finding in
                        Button(finding.message) { session.revealFinding(finding) }
                            .accessibilityHint("Edit Markdown at line \(finding.line)")
                    }
                }
            }
            NativeCardDocumentEditor(document: Binding(get: { session.pending.draft.canonicalSource }, set: session.editDocument),
                sourceMode: session.sourceMode, isEditable: !session.editingDisabled && !cardEditingDisabled,
                focusLine: session.focusLine,
                onCompositionChange: { session.compositionChanged(in: editorID, active: $0) })
                .frame(minHeight: 280)
            if session.pending.requiresConflictReview == true {
                Section("Review saved changes") {
                    Text("Saved changes to untouched fields have been included. Choose which value to keep for each remaining field before saving.")
                    if let latest = session.latest {
                        ForEach(CardDraftField.allCases.filter { session.conflicts.contains($0) }, id: \.self) { field in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(field.label).font(.headline)
                                LabeledContent("Your draft", value: session.pending.draft.value(for: field))
                                LabeledContent("Saved", value: field == .document
                                    ? session.pending.draft.savedDocumentChoice ?? CardDraft(card: latest).canonicalSource
                                    : CardDraft(card: latest).value(for: field))
                                if field == .placement {
                                    Text("Moving a Card is a separate action. Text Save will keep the saved destination.")
                                    Button("Move to Proposed Column") { Task { await session.moveToProposedColumn() } }
                                        .disabled(session.isReadOnly)
                                } else {
                                    Button("Use My \(field.label)") { session.resolve(field, useSaved: false) }
                                        .accessibilityIdentifier("editor.keep-field.\(field.rawValue)")
                                }
                                Button("Use Saved \(field.label)") { session.resolve(field, useSaved: true) }
                                    .accessibilityIdentifier("editor.saved-field.\(field.rawValue)")
                            }
                        }
                    } else {
                        Button("Load Latest Saved Card") { Task { await session.reviewConflict() } }
                            .accessibilityIdentifier("editor.load-conflict")
                    }
                }.disabled(session.saving || session.reviewingConflict)
            }
        }
        .formStyle(.columns)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
