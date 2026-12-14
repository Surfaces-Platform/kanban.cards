import Foundation
import Observation

struct PendingCardMove: Codable, Equatable {
    var columnId: String
    var position: Double?
    var version: Int
}

@MainActor
@Observable
final class CardEditingSession {
    private unowned let model: AppModel
    let ownerID: String
    let workspace: Workspace
    let projectID: String
    let cardID: String
    let browsingReadOnly: Bool
    private(set) var baseline: Card
    private(set) var latest: Card
    var pending: PendingCardDraft
    private(set) var conflicts = Set<CardDraftField>()
    private(set) var busy = false
    private(set) var persistenceFailed = false
    private(set) var hasUnprotectedText = false
    private(set) var loadFailed = false
    private var unreadRecordText: String?
    private(set) var unavailable = false
    private(set) var legacyNeedsScope = false
    var message: String?
    private(set) var findings: [NativeCardDocumentFinding] = []
    private var loaded = false
    private var changing = false
    private(set) var savingText = false
    private var composingText = false
    private(set) var rejectedEdit = false
    private(set) var actionNeedsAttention = false
    private var deferredCard: Card?
    @ObservationIgnored private var autosaveTimer: Task<Void, Never>?
    private var retrySeconds = 0
    var waitingToSync: Bool { retrySeconds > 0 && pending.autosaveRequested == true && !savingText }


    init(model: AppModel, workspace: Workspace, projectID: String, card: Card, readOnly: Bool = false) {
        self.model = model; self.ownerID = model.ownerID; self.workspace = workspace
        browsingReadOnly = readOnly
        self.projectID = projectID; cardID = card.id; baseline = card; latest = card
        pending = PendingCardDraft(draft: CardDraft(card: card), key: UUID().uuidString,
            baseline: card)
    }

    private var resourceKey: String { "card:\(projectID):\(cardID)" }
    var authorized: Bool { model.signedIn && !model.signOutPending && model.ownerID == ownerID && model.workspaces.contains(where: { $0.id == workspace.id && $0.url == workspace.url }) }
    var projectReadOnly: Bool { browsingReadOnly || model.isProjectReadOnly(projectID: projectID, in: workspace) }
    var readOnly: Bool { projectReadOnly || loadFailed || legacyNeedsScope || unavailable || latest.archivedAt != nil || !authorized }
    var unresolvedOperation: Bool { pending.submitted != nil || pending.move != nil }
    var dirty: Bool { !pending.draft.matchesEditableFields(of: CardDraft(card: latest)) || conflicts.contains(.placement) }
    var recoveryText: String { pending.draft.canonicalSource }

    var textLocked: Bool {
        readOnly || pending.move != nil || (busy && !savingText) || pending.confirmed != nil
            || (pending.submitted != nil && !savingText && pending.autosaveRequested != true)
    }

    var editingStatus: String {
        if loadFailed { return "Retained draft unavailable" }
        if pending.confirmed != nil { return "Saved to workspace · local cleanup pending" }
        if persistenceFailed { return "Local copy needs attention" }
        if !conflicts.isEmpty { return "Review changes" }
        if rejectedEdit { return "Saved on this iPhone · review needed" }
        if savingText { return "Saving…" }
        if pending.autosaveRequested == true && (dirty || pending.submitted != nil) { return "Saved on this iPhone · waiting to sync" }
        if unresolvedOperation { return "Outcome unconfirmed" }
        return dirty ? "Local draft" : "Saved to workspace"
    }

    func setDocument(_ source: String) {
        guard authorized, !textLocked, !pending.draft.canonicalSource.utf8.elementsEqual(source.utf8) else { return }
        pending.draft.setDocument(source)
        pending.autosaveRequested = true
        findings = []; rejectedEdit = false; actionNeedsAttention = false; message = nil; retrySeconds = 0
        edited()
        scheduleAutosave()
    }

    func setComposing(_ composing: Bool) {
        composingText = composing
        if !composing { applyDeferredCard(); scheduleAutosave() }
    }

    func flushAutosave() {
        scheduleAutosave(after: .zero)
    }

    private func scheduleAutosave(after delay: Duration = .milliseconds(650)) {
        autosaveTimer?.cancel()
        autosaveTimer = nil
        guard loaded, pending.autosaveRequested == true, authorized, !readOnly, !busy, !persistenceFailed,
              !composingText, !rejectedEdit, conflicts.isEmpty, pending.move == nil,
              pending.confirmed == nil, dirty || pending.submitted != nil else { return }
        autosaveTimer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.autosaveTimer = nil
            await self.save(automatically: true)
        }
    }

    // SwiftUI owns this task while the card is visible and the scene is active.
    func followChanges() async {
        while !Task.isCancelled, authorized, !loadFailed {
            if !busy, !composingText {
                do {
                    let saved = try await model.loadCard(id: cardID, projectID: projectID, in: workspace)
                    guard !Task.isCancelled else { return }
                    if unavailable || saved.version > latest.version { receive(saved) }
                } catch {
                    guard !Task.isCancelled else { return }
                    if let code = (error as? APIError)?.statusCode, [401, 403, 404].contains(code) { handle(error) }
                }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    private func applyDeferredCard() {
        guard !composingText, pending.submitted == nil, let card = deferredCard else { return }
        deferredCard = nil
        if card.version > latest.version { receive(card) }
    }

    var retainedRecordText: String? { authorized ? unreadRecordText : nil }

    func load() {
        guard authorized, !loaded else { return }
        loaded = true
        do {
            let saved = try model.drafts.loadScoped(ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey, as: PendingCardDraft.self)
            let legacy = saved == nil ? try model.drafts.unprovenLegacy(ownerID: ownerID,
                legacyResourceKey: resourceKey, as: PendingCardDraft.self) : nil
            if let record = saved ?? legacy { try record.validateIdentity(cardID: cardID) }
            loadFailed = false; unreadRecordText = nil; persistenceFailed = false
            legacyNeedsScope = legacy != nil; conflicts = []; message = nil
            pending = saved ?? legacy ?? PendingCardDraft(draft: CardDraft(card: latest), key: UUID().uuidString, baseline: latest)
            baseline = pending.baseline ?? latest
            if legacyNeedsScope {
                message = "This older draft did not record its Workspace. Confirm the original Workspace before recovery; no request has been sent."
                return
            }
            if let saved {
                if saved.baseline == nil, saved.draft.version != latest.version {
                    // No original baseline: never guess which differing fields were local.
                    conflicts = Set((saved.draft.editableFields + [.placement]).filter { !saved.draft.matches(CardDraft(card: latest), field: $0) })
                }
                conflicts.formUnion(saved.unresolvedFields ?? [])
            }
            receive(latest)
            persist()
            scheduleAutosave()
        } catch {
            loadFailed = true; persistenceFailed = false
            unreadRecordText = model.drafts.retainedRecordText(ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey)
            message = "The retained draft could not be opened. Its original record is unchanged. Retry reading before editing or saving. \(error.localizedDescription)"
        }
    }

    func retryLoading() {
        guard authorized, !busy, loadFailed else { return }
        model.drafts.prepareToRetryReading(ownerID: ownerID, workspace: workspace, projectID: projectID,
            resourceKey: resourceKey, legacyResourceKey: resourceKey)
        loaded = false
        load()
    }

    func recoverLegacy() {
        guard authorized, !loadFailed, legacyNeedsScope, pending.draft.id == cardID else { return }
        do {
            // Another editor may have confirmed this record since the browse
            // session opened. Never replace its newer scoped text or intent.
            model.drafts.prepareToRetryReading(ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey)
            let scopedKey = model.drafts.scopedKey(workspace: workspace, projectID: projectID, resourceKey: resourceKey)
            if let existing = try model.drafts.load(ownerID: ownerID, resourceKey: scopedKey, as: PendingCardDraft.self) {
                try existing.validateIdentity(cardID: cardID)
                legacyNeedsScope = false; loaded = false; persistenceFailed = false
                load()
                message = "An existing draft for this Workspace was opened. The older record is unchanged."
                return
            }
            try model.drafts.recoverLegacy(pending, ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey)
            legacyNeedsScope = false; loaded = false; persistenceFailed = false
            load()
        } catch { persistenceFailed = true; message = error.localizedDescription }
    }

    func edited() {
        guard loaded, !loadFailed, !changing, authorized else { return }
        guard !textLocked else { return }
        hasUnprotectedText = true
        conflicts = Set(conflicts.filter { !pending.draft.matches(CardDraft(card: latest), field: $0) })
        persist()
    }

    func persist() {
        // A separate immutable browse session must not replace a newer editable
        // session's record after another client restores the Project. Explicit
        // legacy confirmation writes its own binding and scoped copy directly.
        guard !browsingReadOnly, loaded, !loadFailed, !legacyNeedsScope else { return }
        pending.baseline = baseline
        pending.unresolvedFields = Array(conflicts)
        pending.schemaVersion = 2
        do {
            try model.drafts.saveScoped(pending, ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey)
            persistenceFailed = false
            hasUnprotectedText = false
        } catch {
            persistenceFailed = true
            message = pending.confirmed == nil
                ? "Local draft protection failed. The text remains in this app while it stays open. Retry or copy/export before leaving. \(error.localizedDescription)"
                : "The saved values were confirmed, but local completion could not be protected. Retry cleanup; do not submit again. \(error.localizedDescription)"
        }
    }

    func receive(_ card: Card) {
        guard authorized, card.id == cardID, card.version >= latest.version else { return }
        unavailable = false
        if projectReadOnly && pending.submitted != nil && !savingText {
            // Browse the saved card while keeping the original write and its draft untouched.
            latest = card
            return
        }
        if composingText || pending.submitted != nil {
            if card.version > (deferredCard?.version ?? latest.version) { deferredCard = card }
            return
        }
        latest = card
        guard !loadFailed, !legacyNeedsScope else { return }
        changing = true
        let result = pending.draft.reconcile(base: baseline, latest: card)
        let stillUnresolved = conflicts.filter { field in
            if field == .document { return result.draft.savedDocumentChoice != nil }
            return !result.draft.matches(CardDraft(card: card), field: field)
        }
        pending.draft = result.draft
        conflicts = result.conflicts.union(stillUnresolved)
        baseline = card
        pending.baseline = card
        changing = false
        if loaded { persist() }
    }

    func missing() {
        unavailable = true
        message = "This Card is unavailable. Your local text is retained; Save cannot recreate a missing or inaccessible resource."
        persist()
    }

    func resolve(_ field: CardDraftField, useSaved: Bool) {
        guard authorized, !loadFailed, !busy, !unresolvedOperation, !legacyNeedsScope else { return }
        if useSaved { pending.draft.adopt(CardDraft(card: latest), field: field) }
        if field == .document { pending.draft.savedDocumentChoice = nil }
        if field == .placement && !useSaved { return } // separate Move is the only alternative.
        conflicts.remove(field)
        hasUnprotectedText = true
        persist()
        scheduleAutosave()
    }

    private func currentCard() async throws -> Card {
        let generation = model.api.sessionGeneration
        try await model.loadProject(id: projectID, in: workspace)
        guard authorized, generation == model.api.sessionGeneration else { throw CancellationError() }
        guard let project = model.loadedProjects[projectID], let card = project.cards.first(where: { $0.id == cardID }) else {
            missing(); throw AppFailure.missingProject
        }
        return card
    }

    func refresh() async {
        guard authorized, !loadFailed, !busy else { return }
        busy = true; defer { busy = false; scheduleAutosave() }
        do { receive(try await currentCard()) }
        catch { handle(error) }
    }

    func save(automatically: Bool = false) async {
        guard authorized, !projectReadOnly, !loadFailed, !busy, !legacyNeedsScope else { return }
        guard !composingText else { return }
        if automatically {
            guard pending.autosaveRequested == true, pending.move == nil, !persistenceFailed, !rejectedEdit, conflicts.isEmpty else { return }
        }
        rejectedEdit = false; actionNeedsAttention = false
        busy = true; savingText = true
        defer {
            busy = false; savingText = false
            applyDeferredCard()
            scheduleAutosave(after: retrySeconds > 0 ? .seconds(retrySeconds) : .milliseconds(650))
        }
        if pending.confirmed != nil { cleanup(); return }
        if unresolvedOperation { await reconcileUnknown(automatically: automatically); return }
        guard !readOnly else { return }
        do {
            if !automatically { receive(try await currentCard()) }
            guard !readOnly, conflicts.isEmpty else { message = "Resolve the named fields before saving."; return }
            guard dirty else { message = "The displayed fields already match saved data."; return }
            if pending.draft.document == nil && pending.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                message = "Enter a title."; return
            }
            findings = []
            pending.submitted = pending.draft
            pending.submissionBase = latest
            persist()
            guard !persistenceFailed else { pending.submitted = nil; pending.submissionBase = nil; persist(); return }
            let generation = model.api.sessionGeneration
            let result = try await model.saveCard(pending.submitted!, projectID: projectID, in: workspace, key: pending.key, refreshProject: !automatically,
                onConfirmed: { [weak self] saved in
                    guard let self, self.authorized, generation == self.model.api.sessionGeneration else { return }
                    self.confirmDocument(saved)
                })
            guard authorized, generation == model.api.sessionGeneration else { return }
            if let newer = model.loadedProjects[projectID]?.cards.first(where: { $0.id == cardID }), newer.version > result.version { receive(newer) }
            if !dirty {
                message = automatically ? nil : "Card saved."
                if !persistenceFailed { cleanup() }
            }
            retrySeconds = 0
        } catch {
            if (error as? APIError)?.isUnauthorized == true { model.handle(error); return }
            guard authorized else { return }
            if model.isConflict(error) {
                pending.submitted = nil; pending.submissionBase = nil
                do { receive(try await currentCard()) } catch { handle(error) }
                message = conflicts.isEmpty ? nil : "Choose how to resolve the conflicting edits."
                retrySeconds = min(30, max(2, retrySeconds * 2))
            } else if let apiError = error as? APIError, let status = apiError.statusCode, status < 500, !apiError.isAmbiguousMutation {
                let rejectedSource = pending.submitted
                pending.submitted = nil; pending.submissionBase = nil
                handle(error)
                rejectedEdit = rejectedSource?.matchesEditableFields(of: pending.draft) == true
                if !rejectedEdit { findings = [] }
            } else {
                handle(error)
                if automatically {
                    message = nil
                    retrySeconds = min(30, max(2, retrySeconds * 2))
                } else { message = "Save outcome unconfirmed. Reconcile saved values before retrying. Your submitted snapshot is retained." }
            }
            persist()
        }
    }

    private func confirmDocument(_ saved: Card, evidence: String? = nil) {
        guard let submitted = pending.submitted else { return }
        let hasNewerText = !pending.draft.matchesEditableFields(of: submitted)
        pending.submitted = nil; pending.submissionBase = nil
        baseline = saved; latest = saved; conflicts = []
        if hasNewerText {
            // Apply only the acknowledged snapshot. Subsequent typing is already durable.
            pending.draft = pending.draft.reconcile(base: saved, latest: saved).draft
        } else {
            pending.draft = CardDraft(card: saved)
            pending.autosaveRequested = nil
            pending.confirmed = ConfirmedDraftReceipt(confirmedAt: ServerTimestamp.string(), evidence: evidence)
        }
        persist()
    }

    func move(to columnID: String) async {
        if pending.autosaveRequested == true, dirty {
            await save(automatically: true)
            guard !dirty else { return }
        }
        guard authorized, !busy, !readOnly, !unresolvedOperation else { return }
        busy = true; defer { busy = false; scheduleAutosave() }
        findings = []; actionNeedsAttention = false
        do {
            receive(try await currentCard())
            guard !readOnly, let project = model.loadedProjects[projectID], project.columns.contains(where: { $0.id == columnID }) else { return }
            pending.move = PendingCardMove(columnId: columnID, position: nil, version: latest.version)
            persist(); guard !persistenceFailed else { pending.move = nil; persist(); return }
            let generation = model.api.sessionGeneration
            let moved = try await model.moveCard(latest, to: columnID, projectID: projectID, in: workspace)
            guard authorized, generation == model.api.sessionGeneration else { return }
            pending.move = nil
            if conflicts.contains(.placement), pending.draft.columnId == columnID {
                pending.draft.adopt(CardDraft(card: moved), field: .placement)
                conflicts.remove(.placement)
            }
            receive(moved); message = dirty ? "Card moved. Your document edits are retained." : "Card moved."
            persist()
        } catch {
            if (error as? APIError)?.isUnauthorized == true { model.handle(error); return }
            guard authorized else { return }
            if let apiError = error as? APIError, let status = apiError.statusCode, status < 500, !apiError.isAmbiguousMutation { pending.move = nil }
            handle(error)
            if !findings.isEmpty { message = "Edit and save the document, then choose Move again." }
            persist()
        }
    }

    enum StateChange {
        case blocked(Bool)
        case archived(Bool)
    }

    func changeState(_ change: StateChange) async {
        guard authorized, !projectReadOnly, !unavailable, !loadFailed, !legacyNeedsScope,
              !busy, !unresolvedOperation, pending.confirmed == nil else { return }
        busy = true; defer { busy = false; scheduleAutosave() }
        let generation = model.api.sessionGeneration
        actionNeedsAttention = false
        do {
            let saved: Card?
            let confirmation: String
            switch change {
            case .blocked(let blocked):
                guard latest.archivedAt == nil else { return }
                saved = try await model.setBlocked(blocked, card: latest, projectID: projectID, in: workspace)
                confirmation = blocked ? "Card blocked." : "Card unblocked."
            case .archived(let archived):
                try await model.archive(latest, projectID: projectID, in: workspace, archived: archived)
                saved = model.loadedProjects[projectID]?.cards.first { $0.id == cardID }
                confirmation = archived ? "Card archived." : "Card restored."
            }
            guard authorized, generation == model.api.sessionGeneration else { return }
            if let saved { receive(saved) }
            message = confirmation
        } catch {
            guard authorized, generation == model.api.sessionGeneration else { return }
            if model.isConflict(error) || (error as? APIError)?.isAmbiguousMutation == true {
                do { receive(try await currentCard()) } catch { handle(error); return }
                actionNeedsAttention = true
                message = "The saved state was refreshed. Review it before choosing a state again."
            } else { handle(error) }
        }
    }

    private func reconcileUnknown(automatically: Bool = false) async {
        do {
            let saved = automatically
                ? try await model.loadCard(id: cardID, projectID: projectID, in: workspace)
                : try await currentCard()
            if let submitted = pending.submitted {
                if submitted.matchesSubmittedText(on: saved) {
                    confirmDocument(saved, evidence: "observed-saved-state")
                    message = automatically ? nil : "The requested values are now saved. Readback does not identify which request saved them."
                    retrySeconds = 0
                    if !persistenceFailed { cleanup() }
                    return
                }
                let original = pending.submissionBase
                if let original { baseline = original }
                pending.submitted = nil; pending.submissionBase = nil
                receive(saved)
                retrySeconds = 0
                if automatically && saved.version == original?.version {
                    // If the old PATCH arrives late, its conditional version still prevents a duplicate write.
                    message = nil
                } else {
                    pending.autosaveRequested = nil
                    message = "The card changed before the previous save could be confirmed. Review your draft and choose Save."
                }
            } else if let move = pending.move {
                pending.move = nil
                receive(saved)
                message = saved.columnId == move.columnId
                    ? "The requested destination is now saved. Readback does not identify the original request."
                    : "The requested destination is not current. Review saved placement and use a separate Move if still intended."
            }
            persist()
        } catch {
            handle(error)
            if automatically {
                retrySeconds = min(30, max(2, retrySeconds * 2))
                if !unavailable { message = nil }
            }
        }
    }

    func revert() async {
        guard authorized, !projectReadOnly, !loadFailed, !busy, !legacyNeedsScope else { return }
        busy = true; defer { busy = false; scheduleAutosave() }
        if unresolvedOperation { await reconcileUnknown(); return }
        do {
            let saved = try await currentCard()
            baseline = saved; latest = saved; pending.draft = CardDraft(card: saved)
            conflicts = []; pending.confirmed = ConfirmedDraftReceipt(confirmedAt: ServerTimestamp.string(), evidence: "local-revert")
            message = "Local edits reverted to current saved values. No server write was sent."; persist(); cleanup()
        } catch { handle(error) }
    }

    private func cleanup() {
        guard !loadFailed, pending.confirmed != nil else { return }
        do {
            try model.drafts.removeScoped(ownerID: ownerID, workspace: workspace, projectID: projectID,
                resourceKey: resourceKey, legacyResourceKey: resourceKey)
            pending.confirmed = nil; persistenceFailed = false
        } catch { persistenceFailed = true; message = "Saved state is confirmed; local cleanup failed. Retry cleanup without resubmitting. \(error.localizedDescription)" }
    }

    private func handle(_ error: Error) {
        guard !(error is CancellationError) else { return }
        if (error as? APIError)?.isUnauthorized == true { model.handle(error); return }
        guard authorized else { return }
        actionNeedsAttention = true
        if [403, 404].contains((error as? APIError)?.statusCode ?? 0) { missing() }
        else { findings = (error as? APIError)?.findings ?? []; message = error.localizedDescription }
    }
}

@MainActor
@Observable
final class CommentEditingSession {
    private unowned let model: AppModel
    let ownerID: String
    let workspace: Workspace
    let projectID: String
    let cardID: String
    var pending = PendingCommentDraft()
    private(set) var busy = false
    private(set) var persistenceFailed = false
    private(set) var loadFailed = false
    private var unreadRecordText: String?
    private(set) var legacyNeedsScope = false
    var message: String?
    private var loaded = false
    private var resourceKey: String { "comment:\(projectID):\(cardID)" }
    var authorized: Bool { model.signedIn && !model.signOutPending && model.ownerID == ownerID && model.workspaces.contains(where: { $0.id == workspace.id && $0.url == workspace.url }) }
    var frozen: Bool { loadFailed || legacyNeedsScope || pending.submitted != nil || pending.confirmed != nil }

    init(model: AppModel, workspace: Workspace, projectID: String, cardID: String) {
        self.model = model; ownerID = model.ownerID; self.workspace = workspace
        self.projectID = projectID; self.cardID = cardID
    }
    var retainedRecordText: String? { authorized ? unreadRecordText : nil }
    func load() {
        guard authorized, !loaded else { return }; loaded = true
        do {
            let saved = try model.drafts.loadScoped(ownerID: ownerID, workspace: workspace, projectID: projectID,
                resourceKey: resourceKey, legacyResourceKey: resourceKey, as: PendingCommentDraft.self)
            let legacy = saved == nil ? try model.drafts.unprovenLegacy(ownerID: ownerID,
                legacyResourceKey: resourceKey, as: PendingCommentDraft.self) : nil
            loadFailed = false; unreadRecordText = nil; persistenceFailed = false
            legacyNeedsScope = legacy != nil; message = nil
            pending = saved ?? legacy ?? PendingCommentDraft()
            if legacyNeedsScope {
                message = "This older Comment did not record its Workspace. Confirm the original Workspace before recovery; no request has been sent."
                return
            }
            persist()
        } catch {
            loadFailed = true; persistenceFailed = false
            unreadRecordText = model.drafts.retainedRecordText(ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey)
            message = "The retained Comment could not be opened. Its original record is unchanged. Retry reading before editing, posting, or discarding. \(error.localizedDescription)"
        }
    }
    func retryLoading() {
        guard authorized, !busy, loadFailed else { return }
        model.drafts.prepareToRetryReading(ownerID: ownerID, workspace: workspace, projectID: projectID,
            resourceKey: resourceKey, legacyResourceKey: resourceKey)
        loaded = false
        load()
    }
    func recoverLegacy() {
        guard authorized, !loadFailed, legacyNeedsScope else { return }
        do {
            try model.drafts.recoverLegacy(pending, ownerID: ownerID, workspace: workspace,
                projectID: projectID, resourceKey: resourceKey, legacyResourceKey: resourceKey)
            legacyNeedsScope = false; persistenceFailed = false
            message = "Retained Comment recovered in the confirmed Workspace. Posting still requires an explicit action."
        } catch { persistenceFailed = true; message = error.localizedDescription }
    }
    func persist() {
        guard loaded, !loadFailed, !legacyNeedsScope else { return }
        do {
            try model.drafts.saveScoped(pending, ownerID: ownerID, workspace: workspace, projectID: projectID,
                resourceKey: resourceKey, legacyResourceKey: resourceKey)
            persistenceFailed = false
        } catch { persistenceFailed = true; message = "Local Comment protection failed. Keep this app open, Retry, or copy/export the text. \(error.localizedDescription)" }
    }
    func discard() {
        guard authorized, !busy, !frozen else { message = "Reconcile the submitted Comment before discarding its operation identity."; return }
        do {
            try model.drafts.removeScoped(ownerID: ownerID, workspace: workspace, projectID: projectID,
                resourceKey: resourceKey, legacyResourceKey: resourceKey)
            pending = PendingCommentDraft(); persistenceFailed = false
        } catch { persistenceFailed = true; message = error.localizedDescription }
    }
    @discardableResult
    func post() async -> Bool {
        guard authorized, !loadFailed, !busy, !legacyNeedsScope else { return false }
        busy = true; defer { busy = false }
        if pending.confirmed != nil { cleanup(); return !persistenceFailed }
        guard let project = model.loadedProjects[projectID], project.archivedAt == nil,
              let card = project.cards.first(where: { $0.id == cardID }), card.archivedAt == nil else { message = "This Card is unavailable for Comments. Local text is retained."; return false }
        guard !pending.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let alreadySubmitted = pending.submitted != nil
        pending.submitted = pending.submitted ?? pending.body
        persist(); guard !persistenceFailed else { if !alreadySubmitted { pending.submitted = nil; persist() }; return false }
        let generation = model.api.sessionGeneration
        do {
            try await model.addComment(pending.submitted!, cardID: cardID, projectID: projectID, in: workspace, key: pending.key,
                onConfirmed: { [weak self] in
                    guard let self, self.authorized, generation == self.model.api.sessionGeneration else { return }
                    self.pending.confirmed = ConfirmedDraftReceipt(confirmedAt: ServerTimestamp.string())
                    self.persist()
                })
            guard authorized, generation == model.api.sessionGeneration else { return false }
            message = "Comment posted."; persist(); cleanup()
            return !persistenceFailed
        } catch {
            if (error as? APIError)?.isUnauthorized == true { model.handle(error); return false }
            guard authorized else { return false }
            if let apiError = error as? APIError, let status = apiError.statusCode, status < 500, !apiError.isAmbiguousMutation { pending.submitted = nil }
            if (error as? APIError)?.isUnauthorized == true { model.handle(error) }
            message = error.localizedDescription; persist()
            return false
        }
    }
    private func cleanup() {
        guard !loadFailed else { return }
        do {
            try model.drafts.removeScoped(ownerID: ownerID, workspace: workspace, projectID: projectID,
                resourceKey: resourceKey, legacyResourceKey: resourceKey)
            pending = PendingCommentDraft(); persistenceFailed = false
        } catch { persistenceFailed = true; message = "Comment is confirmed. Retry local cleanup without posting again. \(error.localizedDescription)" }
    }
}
