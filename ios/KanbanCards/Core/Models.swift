import Foundation

struct Workspace: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var name: String
    var url: URL
}

enum CardNextActor: String, Codable, CaseIterable, Identifiable, Sendable {
    case human, agent
    var id: String { rawValue }
    var label: String { self == .human ? "You" : "Agent" }
}

enum CardPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case high = "High", medium = "Medium", low = "Low"
    var id: String { rawValue }
}

struct Column: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var position: Double
}

struct Comment: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var body: String
    var author: String
    var createdAt: String
}

struct Card: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var externalKey: String?
    var title: String
    var body: String
    var nextActor: CardNextActor?
    var nextAction: String
    var priority: CardPriority?
    var blockedReason: String
    var columnId: String
    var position: Double
    var version: Int
    var archivedAt: String?
    var createdAt: String
    var updatedAt: String
    var comments: [Comment]
    var document: String? = nil
    var contractId: String? = nil
    var team: String? = nil
    var blocked: Bool? = nil
    var isBlocked: Bool { blocked ?? !blockedReason.isEmpty }
}

struct ActivityActor: Codable, Hashable, Sendable {
    // Preserve future server channel values instead of refusing an otherwise readable board.
    var channel: String
    var label: String
    var agentConnectionId: String?
}

struct Activity: Codable, Identifiable, Hashable, Sendable {
    struct Move: Codable, Hashable, Sendable {
        let fromColumnName: String
        let toColumnName: String
    }

    var id: String
    var action: String
    var actor: ActivityActor
    var summary: String
    var projectId: String
    var cardId: String?
    var createdAt: String
    var projectName: String? = nil
    var projectArchivedAt: String? = nil
    var cardTitle: String? = nil
    var move: Move? = nil
    var scopedID: String { "\(projectId):\(id)" }

    func cardSummary(currentTitle: String?) -> String {
        if action == "card.moved", let move {
            return String(localized: "Moved from \(move.fromColumnName) to \(move.toColumnName).")
        }
        if action == "comment.created", let currentTitle,
           summary == "\(actor.label) commented on \(currentTitle)." {
            return String(localized: "Commented.")
        }
        return summary
    }
}

struct WorkspaceActivityPage: Codable, Hashable, Sendable {
    var activity: [Activity]
    var nextCursor: String?
}

struct ProjectSummary: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String
    var revision: Int
    var archivedAt: String?
    var createdAt: String
    var updatedAt: String
    var cardCount: Int
}

struct Project: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var description: String
    var columns: [Column]
    var cards: [Card]
    var activity: [Activity]
    var defaultContractId: String? = nil
    var reviewColumnId: String? = nil
    var revision: Int
    var archivedAt: String?
    var createdAt: String
    var updatedAt: String
}

struct CardDraft: Codable, Equatable, Sendable {
    var id: String?
    var version: Int?
    var title: String
    var body: String
    var nextActor: CardNextActor?
    var nextAction: String
    var priority: CardPriority?
    var blockedReason: String
    var columnId: String
    var position: Double
    var archivedAt: String?
    var externalKey: String?

    // Absent in drafts retained by versions that edited individual projections.
    var document: String? = nil
    var savedDocumentChoice: String? = nil

    init(columnId: String) {
        id = nil
        version = nil
        title = ""
        body = ""
        nextActor = nil
        nextAction = ""
        priority = nil
        blockedReason = ""
        self.columnId = columnId
        position = 0
        archivedAt = nil
        externalKey = nil
    }

    init(card: Card) {
        id = card.id
        version = card.version
        title = card.title
        body = card.body
        nextActor = card.nextActor
        nextAction = card.nextAction
        priority = card.priority
        blockedReason = card.blockedReason
        columnId = card.columnId
        position = card.position
        archivedAt = card.archivedAt
        externalKey = card.externalKey
        if let source = card.document { setDocument(source) }
    }

    init(canonicalCard card: Card) {
        self.init(card: card)
        if document == nil { setDocument(canonicalSource) }
    }

    /// Older native callers may still edit the projections directly. Apply just
    /// those changes to the original source so unknown frontmatter survives.
    var canonicalSource: String {
        guard let document else {
            return NativeCardDocumentCodec.legacy(title: title, body: body,
                nextActor: nextActor?.rawValue, nextAction: nextAction,
                priority: priority?.rawValue, blocker: blockedReason)
        }
        guard let values = NativeCardDocumentCodec.values(document) else { return document }
        var changes: [String: String?] = [:]
        if !title.utf8.elementsEqual(values.title.utf8) { changes["title"] = title }
        if !body.utf8.elementsEqual(values.body.utf8) { changes["body"] = body }
        if nextActor != values.nextActor.flatMap(CardNextActor.init(rawValue:)) { changes.updateValue(nextActor?.rawValue, forKey: "nextActor") }
        if nextAction != values.nextAction { changes["nextAction"] = nextAction }
        if priority != values.priority.flatMap(CardPriority.init(rawValue:)) { changes.updateValue(priority?.rawValue, forKey: "priority") }
        if blockedReason != values.blocker { changes["blocker"] = blockedReason }
        return changes.isEmpty ? document : NativeCardDocumentCodec.updating(document, changes: changes) ?? document
    }

    mutating func setDocument(_ source: String) {
        if let choice = savedDocumentChoice, let document, !source.utf8.elementsEqual(document.utf8) {
            savedDocumentChoice = NativeCardDocumentCodec.merge(base: document, draft: choice, saved: source).draft
        }
        document = source
        guard let values = NativeCardDocumentCodec.values(source) else { return }
        title = values.title
        body = values.body
        nextActor = values.nextActor.flatMap(CardNextActor.init(rawValue:))
        nextAction = values.nextAction
        priority = values.priority.flatMap(CardPriority.init(rawValue:))
        blockedReason = values.blocker
    }

    private func migratedSource(relativeTo baseline: Card) -> String {
        guard document == nil, let baseSource = baseline.document else { return canonicalSource }
        // A retained legacy draft knew only the old API projections, including a
        // blockedReason which could be empty despite a saved blocker explanation.
        var changes: [String: String?] = [:]
        if title != baseline.title { changes["title"] = title }
        if body != baseline.body { changes["body"] = body }
        if nextActor != baseline.nextActor { changes.updateValue(nextActor?.rawValue, forKey: "nextActor") }
        if nextAction != baseline.nextAction { changes["nextAction"] = nextAction }
        if priority != baseline.priority { changes.updateValue(priority?.rawValue, forKey: "priority") }
        if blockedReason != baseline.blockedReason { changes["blocker"] = blockedReason }
        return changes.isEmpty ? baseSource : NativeCardDocumentCodec.updating(baseSource, changes: changes) ?? canonicalSource
    }
}

struct ProjectDraft: Codable, Equatable, Sendable {
    var id: String?
    var revision: Int?
    var name: String
    var description: String
    var columns: [Column]?
    var archivedAt: String?

    init(name: String = "", description: String = "") {
        id = nil
        revision = nil
        self.name = name
        self.description = description
        columns = nil
        archivedAt = nil
    }

    init(project: Project) {
        id = project.id
        revision = project.revision
        name = project.name
        description = project.description
        columns = project.columns
        archivedAt = project.archivedAt
    }
}

struct CommentResult: Decodable, Sendable {
    struct CardReference: Decodable, Sendable {
        var id: String
        var version: Int
    }
    var comment: Comment
    var card: CardReference
    var projectRevision: Int
}

struct NativeOwner: Codable, Hashable, Sendable {
    var id: String
    var displayName: String
    var email: String
}

struct NativeSessionInfo: Codable, Sendable {
    var authenticated: Bool
    var context: String
    var authMode: String?
    var authenticationMethod: String?
    var label: String?
    var email: String?
    var expiresAt: String?
    var rootUrl: URL
    var workspace: Workspace?
    var owner: NativeOwner?
}

struct NativeSignInChallenge: Decodable, Sendable {
    var challengeId: String
    var ceremonyToken: String
    var relyingPartyIdentifier: String
    var challenge: String
    var expiresAt: String
}

struct NativePasskeyAssertion: Encodable, Sendable {
    struct Response: Encodable, Sendable {
        var authenticatorData: String
        var clientDataJSON: String
        var signature: String
        var userHandle: String
    }
    var id: String
    var rawId: String
    let type = "public-key"
    var response: Response
    let clientExtensionResults: [String: String] = [:]
}

enum ServerTimestamp {
    static func string(from date: Date = .now) -> String {
        date.ISO8601Format(.iso8601.year().month().day().dateSeparator(.dash)
            .time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }

    static func date(from string: String) -> Date? {
        try? Date(string, strategy: .iso8601.year().month().day().dateSeparator(.dash)
            .time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    }
}

// Shared SI-005/SI-007/SI-008/SI-009 domain reconciliation. Platform UI stays separate.
enum CardDraftField: String, Codable, CaseIterable, Hashable, Sendable {
    case title, body, nextActor, nextAction, priority, blockedReason, placement, document

    var label: String {
        switch self {
        case .document: "Document"
        case .title: "Title"
        case .body: "Description"
        case .nextActor: "Next actor"
        case .nextAction: "Next action"
        case .priority: "Priority"
        case .blockedReason: "Blocker"
        case .placement: "Column"
        }
    }
}

struct CardDraftReconciliation: Sendable {
    var draft: CardDraft
    var conflicts: Set<CardDraftField>
    var localChanged: Set<CardDraftField>
    var serverChanged: Set<CardDraftField>
}

extension CardDraft {
    func matches(_ other: CardDraft, field: CardDraftField) -> Bool {
        switch field {
        case .document: canonicalSource.utf8.elementsEqual(other.canonicalSource.utf8)
        case .title: title == other.title
        case .body: body == other.body
        case .nextActor: nextActor == other.nextActor
        case .nextAction: nextAction == other.nextAction
        case .priority: priority == other.priority
        case .blockedReason: blockedReason == other.blockedReason
        case .placement: columnId == other.columnId && position == other.position
        }
    }

    mutating func adopt(_ other: CardDraft, field: CardDraftField) {
        switch field {
        case .document:
            setDocument(savedDocumentChoice ?? other.canonicalSource)
            savedDocumentChoice = nil
        case .title: title = other.title
        case .body: body = other.body
        case .nextActor: nextActor = other.nextActor
        case .nextAction: nextAction = other.nextAction
        case .priority: priority = other.priority
        case .blockedReason: blockedReason = other.blockedReason
        case .placement: columnId = other.columnId; position = other.position
        }
    }

    func value(for field: CardDraftField) -> String {
        switch field {
        case .document: canonicalSource
        case .title: title
        case .body: body
        case .nextActor: nextActor?.label ?? "Unassigned"
        case .nextAction: nextAction
        case .priority: priority?.rawValue ?? "Unset"
        case .blockedReason: blockedReason
        case .placement: columnId
        }
    }

    func reconcile(base: Card, latest: Card) -> CardDraftReconciliation {
        let original = CardDraft(card: base)
        let saved = CardDraft(card: latest)
        var merged = self
        var conflicts = Set<CardDraftField>()
        var localChanged = Set<CardDraftField>()
        var serverChanged = Set<CardDraftField>()
        let usesDocument = document != nil || base.document != nil || latest.document != nil
        if usesDocument {
            let baseSource = original.canonicalSource
            let localSource = migratedSource(relativeTo: base)
            let savedSource = saved.canonicalSource
            let merge = NativeCardDocumentCodec.merge(base: baseSource, draft: localSource, saved: savedSource)
            merged.savedDocumentChoice = nil
            merged.setDocument(merge.draft)
            if !baseSource.utf8.elementsEqual(localSource.utf8) { localChanged.insert(.document) }
            if !baseSource.utf8.elementsEqual(savedSource.utf8) { serverChanged.insert(.document) }
            if let choice = savedDocumentChoice {
                let alternate = NativeCardDocumentCodec.merge(base: baseSource, draft: choice, saved: savedSource)
                if !merge.draft.utf8.elementsEqual(alternate.saved.utf8) {
                    merged.savedDocumentChoice = alternate.saved
                    conflicts.insert(.document)
                }
            } else if merge.conflict {
                merged.savedDocumentChoice = merge.saved
                conflicts.insert(.document)
            }
        }
        let fields = usesDocument ? [CardDraftField.placement] : editableFields + [.placement]
        for field in fields {
            let local = !matches(original, field: field)
            let remote = !saved.matches(original, field: field)
            if local { localChanged.insert(field) }
            if remote { serverChanged.insert(field) }
            if field == .placement {
                // Older drafts may contain an unsaved destination. Text Save cannot enact it.
                if local && !matches(saved, field: field) { conflicts.insert(field) }
                else { merged.adopt(saved, field: field) }
            } else if !local {
                merged.adopt(saved, field: field)
            } else if remote && !matches(saved, field: field) {
                conflicts.insert(field)
            }
        }
        merged.id = latest.id
        merged.version = latest.version
        merged.archivedAt = latest.archivedAt
        merged.externalKey = latest.externalKey
        return CardDraftReconciliation(draft: merged, conflicts: conflicts,
            localChanged: localChanged, serverChanged: serverChanged)
    }

    var editableFields: [CardDraftField] {
        document != nil ? [.document] : [.title, .body, .nextActor, .nextAction, .priority, .blockedReason]
    }

    /// A pre-document PATCH submitted six projections. Its readback cannot depend
    /// on newer metadata that the original request never sent.
    func matchesSubmittedText(on card: Card) -> Bool {
        if document != nil { return matches(CardDraft(card: card), field: .document) }
        return title == card.title && body == card.body && nextActor == card.nextActor
            && nextAction == card.nextAction && priority == card.priority && blockedReason == card.blockedReason
    }

    func matchesEditableFields(of other: CardDraft) -> Bool {
        if document != nil || other.document != nil { return matches(other, field: .document) }
        return editableFields.allSatisfy { matches(other, field: $0) }
    }
}
