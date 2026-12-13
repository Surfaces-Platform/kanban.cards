import Foundation
import JavaScriptCore

struct NativeCardDocumentValues: Decodable, Equatable, Sendable {
    let title: String
    let body: String
    let team: String
    let nextActor: String?
    let nextAction: String
    let priority: String?
    let blocker: String
}

struct NativeCardDocumentMerge: Decodable, Equatable, Sendable {
    let draft: String
    let saved: String
    let conflict: Bool
}

struct NativeCardDocumentFinding: Codable, Equatable, Sendable {
    let ruleId: String
    let field: String
    let line: Int
    let message: String
}

struct NativeDocumentRun: Decodable {
    let text: String
    var role: String?
    var level: Int?
    var strong: Bool?
    var emphasis: Bool?
    var mono: Bool?
    var link: Bool?
    var quote: Bool?
}

struct NativeDocumentRendering: Decodable {
    let raw: Bool
    let runs: [NativeDocumentRun]
}

struct NativeDocumentEdit: Decodable {
    let document: String
    let caret: Int
}

// JavaScriptCore executes only the bundled codec. The same parser, Markdown source
// spans, contract definitions, and three-way merge are used by the web app.
private final class NativeDocumentRuntime: NSObject, @unchecked Sendable {
    static let shared = NativeDocumentRuntime()
    private let lock = NSLock()
    private lazy var context: JSContext? = {
        let resource = Bundle.main.url(forResource: "CardDocument", withExtension: "js")
            ?? Bundle(for: NativeDocumentRuntime.self).url(forResource: "CardDocument", withExtension: "js")
        guard let resource, let script = try? String(contentsOf: resource, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.evaluateScript(script, withSourceURL: resource)
        return context.exception == nil ? context : nil
    }()

    private func withValue<T>(_ name: String, _ args: [Any], read: (JSValue) -> T?) -> T? {
        lock.withLock {
            guard let context else { return nil }
            context.exception = nil
            guard let api = context.objectForKeyedSubscript("KanbanDocument"),
                  let result = api.invokeMethod(name, withArguments: args),
                  context.exception == nil, !result.isUndefined, !result.isNull else { return nil }
            return read(result)
        }
    }

    func endEditingSession(_ session: String) {
        _ = withValue("endSession", [session]) { $0.toBool() }
    }

    func string(_ name: String, _ args: [Any]) -> String? {
        withValue(name, args) { $0.isString ? $0.toString() : nil }
    }

    func decode<T: Decodable>(_ name: String, _ args: [Any], as type: T.Type) -> T? {
        withValue(name, args) { value in
            guard let object = value.toObject(), JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }
}

enum NativeCardDocumentCodec {
    static func legacy(title: String, body: String, nextActor: String? = nil,
                       nextAction: String = "", priority: String? = nil, blocker: String = "") -> String {
        let fields: [String: Any] = [
            "title": title, "body": body, "nextActor": nextActor as Any, "nextAction": nextAction,
            "priority": priority as Any, "blockedReason": blocker
        ]
        if let value = NativeDocumentRuntime.shared.string("legacy", [fields]) { return value }
        // Preserve old drafts if the installation lacks the editor resource.
        let metadata = [("next_actor", nextActor ?? ""), ("next_action", nextAction),
                        ("priority", priority ?? ""), ("blocker", blocker)].compactMap { key, value -> String? in
            guard !value.isEmpty, let data = try? JSONEncoder().encode(value) else { return nil }
            return key + ": " + String(decoding: data, as: UTF8.self)
        }
        let heading = title.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\r", with: "&#13;").replacingOccurrences(of: "\n", with: "&#10;")
        return (metadata.isEmpty ? "" : (["---"] + metadata + ["---", ""]).joined(separator: "\n"))
            + "# " + heading + "\n\n" + body
    }

    static func values(_ document: String) -> NativeCardDocumentValues? {
        NativeDocumentRuntime.shared.decode("values", [document], as: NativeCardDocumentValues.self)
    }

    static func updating(_ document: String, changes: [String: String?]) -> String? {
        let fields = changes.mapValues { ($0 as Any?) ?? NSNull() }
        return NativeDocumentRuntime.shared.string("updating", [document, fields])
    }

    static func merge(base: String, draft: String, saved: String) -> NativeCardDocumentMerge {
        if draft.utf8.elementsEqual(base.utf8) || draft.utf8.elementsEqual(saved.utf8) { return .init(draft: saved, saved: saved, conflict: false) }
        if saved.utf8.elementsEqual(base.utf8) { return .init(draft: draft, saved: draft, conflict: false) }
        return NativeDocumentRuntime.shared.decode("merge", [base, draft, saved], as: NativeCardDocumentMerge.self)
            ?? .init(draft: draft, saved: saved, conflict: true)
    }

    static func findings(document: String, contractId: String, isReview: Bool) -> [NativeCardDocumentFinding] {
        NativeDocumentRuntime.shared.decode("findings", [document, contractId, isReview], as: [NativeCardDocumentFinding].self)
            ?? [.init(ruleId: "document.unavailable", field: "document", line: 1, message: "The document could not be checked.")]
    }

    static func endEditingSession(_ id: String) { NativeDocumentRuntime.shared.endEditingSession(id) }

    static func rendering(_ document: String, session: String = "") -> NativeDocumentRendering {
        NativeDocumentRuntime.shared.decode("rendering", [document, session], as: NativeDocumentRendering.self)
            ?? .init(raw: true, runs: [.init(text: document)])
    }

    static func textPositions(from before: String, to after: String, selection: NSRange, anchor: Int) -> (NSRange, Int) {
        guard !before.utf8.elementsEqual(after.utf8),
              let offsets = NativeDocumentRuntime.shared.decode("mapTextPositions",
                [before, after, [selection.location, NSMaxRange(selection), anchor]], as: [Int].self),
              offsets.count == 3 else { return (selection, anchor) }
        return (NSRange(location: offsets[0], length: max(0, offsets[1] - offsets[0])), offsets[2])
    }

    static func formatting(_ source: String, range: NSRange, style: String, session: String = "") -> String? {
        NativeDocumentRuntime.shared.string("formatting", [source, range.location, NSMaxRange(range), style, session])
    }

    static func edit(_ source: String, range: NSRange, replacement: String, session: String = "") -> NativeDocumentEdit? {
        NativeDocumentRuntime.shared.decode("editing", [source, range.location, NSMaxRange(range), replacement, session], as: NativeDocumentEdit.self)
    }
}
