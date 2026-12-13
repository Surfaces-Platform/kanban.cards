import SwiftUI

#if os(macOS)
import AppKit
private typealias DocumentFont = NSFont
private typealias DocumentColor = NSColor
#else
import UIKit
private typealias DocumentFont = UIFont
private typealias DocumentColor = UIColor

extension EnvironmentValues {
    @Entry var nativeCardDocumentHeight: CGFloat? = nil
}
#endif

/// One native text surface for the card. The binding always contains its complete Markdown.
struct NativeCardDocumentEditor: View {
    @Binding var document: String
    var sourceMode: Bool
    var isEditable: Bool = true
    var focusLine: Int? = nil
    @Environment(\.isEnabled) private var enabled
    #if os(iOS)
    @Environment(\.nativeCardDocumentHeight) private var documentHeight
    #endif

    init(document: Binding<String>, sourceMode: Bool, isEditable: Bool = true, focusLine: Int? = nil) {
        self._document = document
        self.sourceMode = sourceMode
        self.isEditable = isEditable
        self.focusLine = focusLine
    }

    var body: some View {
        DocumentTextSurface(document: $document, sourceMode: sourceMode,
                            editable: enabled && isEditable, focusLine: focusLine)
            #if os(iOS)
            .frame(height: documentHeight ?? 180)
            #else
            .frame(minHeight: 180)
            #endif
    }
}

// TextKit records changes to rendered characters. Route system Undo/Redo commands to
// a separate history of complete Markdown so undoing a deletion also restores its marks.
private final class DocumentUndoManager: UndoManager, @unchecked Sendable {
    let history = UndoManager()

    override init() {
        super.init()
        history.levelsOfUndo = 100
        history.groupsByEvent = false
        disableUndoRegistration()
    }

    override var canUndo: Bool { history.canUndo }
    override var canRedo: Bool { history.canRedo }
    override func undo() { history.undo() }
    override func redo() { history.redo() }
}

#if os(macOS)
private final class DocumentTextView: NSTextView {
    fileprivate let documentUndo = DocumentUndoManager()
    override var undoManager: UndoManager? { documentUndo }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    private var formatter: DocumentTextCoordinator? { delegate as? DocumentTextCoordinator }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if formatter?.canFormat == true, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            if event.charactersIgnoringModifiers == "b" { formatter?.format("strong"); return true }
            if event.charactersIgnoringModifiers == "i" { formatter?.format("em"); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func boldSelection() { formatter?.format("strong") }
    @objc private func italicSelection() { formatter?.format("em") }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if formatter?.canFormat == true, let menu {
            menu.addItem(.separator())
            for (name, selector) in [("Bold", #selector(boldSelection)), ("Italic", #selector(italicSelection))] {
                let item = NSMenuItem(title: name, action: selector, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
        }
        return menu
    }
    var nativeText: String { string }
    var nativeStorage: NSTextStorage { textStorage! }
    var selectionRange: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }
    var composing: Bool { hasMarkedText() }
    func focus() { window?.makeFirstResponder(self) }
}
#else
private final class DocumentTextView: UITextView {
    // UIKit computes editing and keyboard-focus traits as first responder changes.
    // Adjust the read-only state without storing a snapshot of those system traits.
    override var accessibilityTraits: UIAccessibilityTraits {
        get { isEditable ? super.accessibilityTraits : super.accessibilityTraits.union(.notEnabled) }
        set { super.accessibilityTraits = newValue }
    }

    fileprivate let documentUndo = DocumentUndoManager()
    override var undoManager: UndoManager? { documentUndo }
    private var formatter: DocumentTextCoordinator? { delegate as? DocumentTextCoordinator }
    @objc private func boldSelection() { formatter?.format("strong") }
    @objc private func italicSelection() { formatter?.format("em") }
    override func insertText(_ text: String) {
        // The title/body separator is already visible. Return at the title's end
        // moves the insertion point to the body before UIKit can insert a second newline.
        if text == "\n", formatter?.advanceFromTitle(selectedRange) == true { return }
        super.insertText(text)
    }

    override var keyCommands: [UIKeyCommand]? {
        guard formatter?.canFormat == true else { return super.keyCommands }
        return (super.keyCommands ?? []) + [
            UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(boldSelection)),
            UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(italicSelection))
        ]
    }

    var nativeText: String { text ?? "" }
    var nativeStorage: NSTextStorage { textStorage }
    var selectionRange: NSRange {
        get { selectedRange }
        set { selectedRange = newValue }
    }
    var composing: Bool { markedTextRange != nil }
    func focus() { becomeFirstResponder() }
}
#endif

private struct DocumentTextSurface {
    @Binding var document: String
    let sourceMode: Bool
    let editable: Bool
    let focusLine: Int?
}

@MainActor
private final class DocumentTextCoordinator: NSObject {
    var host: DocumentTextSurface
    weak var view: DocumentTextView?
    private let sessionID = UUID().uuidString
    deinit { NativeCardDocumentCodec.endEditingSession(sessionID) }

    private var source: String?
    private var visible = ""
    private var raw = false
    private var lastMode: Bool?
    private var lastLine: Int?
    private var changing = false
    private var pending: (viewText: String, edit: NativeDocumentEdit, presentation: (text: NSAttributedString, raw: Bool))?
    private var previousSelection: NSRange?
    private var lastFontSize: CGFloat?

    init(_ host: DocumentTextSurface) { self.host = host }

    private var bodySize: CGFloat {
        #if os(macOS)
        return NSFont.systemFontSize
        #else
        return UIFont.preferredFont(forTextStyle: .body).pointSize
        #endif
    }

    private func font(for run: NativeDocumentRun, raw: Bool) -> DocumentFont {
        let size = bodySize
        if raw || run.role == "code" || run.mono == true {
            return .monospacedSystemFont(ofSize: size * 0.94, weight: run.strong == true ? .bold : .regular)
        }
        let heading = run.role == "heading"
        let scale: CGFloat = run.role == "title" ? 1.75 : heading ? max(1.05, 1.5 - 0.12 * CGFloat(run.level ?? 2)) : 1
        let weight: DocumentFont.Weight = run.role == "title" || heading || run.strong == true ? .bold : .regular
        let font = DocumentFont.systemFont(ofSize: size * scale, weight: weight)
        guard run.emphasis == true else { return font }
        #if os(macOS)
        return NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        #else
        if let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            return UIFont(descriptor: descriptor, size: font.pointSize)
        }
        return font
        #endif
    }

    private func attributes(_ run: NativeDocumentRun, raw: Bool) -> [NSAttributedString.Key: Any] {
        #if os(macOS)
        let normal = DocumentColor.labelColor, secondary = DocumentColor.secondaryLabelColor
        #else
        let normal = DocumentColor.label, secondary = DocumentColor.secondaryLabel
        #endif
        var result: [NSAttributedString.Key: Any] = [
            .font: font(for: run, raw: raw), .foregroundColor: run.quote == true ? secondary : normal
        ]
        if run.link == true { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }

    private func presentation(_ document: String) -> (text: NSAttributedString, raw: Bool) {
        let model = host.sourceMode ? NativeDocumentRendering(raw: true, runs: [.init(text: document)])
            : NativeCardDocumentCodec.rendering(document, session: sessionID)
        let buffer = NSMutableAttributedString()
        for run in model.runs { buffer.append(NSAttributedString(string: run.text, attributes: attributes(run, raw: model.raw))) }
        return (buffer, model.raw)
    }

    func refresh(_ host: DocumentTextSurface, in view: DocumentTextView) {
        self.host = host
        self.view = view
        let newDocument = host.document
        let modeChanged = lastMode != host.sourceMode
        let newFocus = host.sourceMode && host.focusLine != nil && (modeChanged || lastLine != host.focusLine)
        let externalEdit = source.map { !$0.utf8.elementsEqual(newDocument.utf8) } ?? true
        if externalEdit || modeChanged || lastFontSize != bodySize {
            if externalEdit || modeChanged { view.documentUndo.history.removeAllActions() }
            pending = nil
            previousSelection = nil
            let rendered = presentation(newDocument)
            let oldRange = view.selectionRange
            source = newDocument
            install(rendered, in: view, selection: modeChanged ? NSRange(location: 0, length: 0) : oldRange)
            lastFontSize = bodySize
        }
        lastMode = host.sourceMode
        lastLine = host.focusLine
        if view.isEditable != host.editable { view.isEditable = host.editable }
        #if os(macOS)
        view.setAccessibilityIdentifier(raw ? "card.source" : "card.document")
        view.setAccessibilityLabel(raw ? "Markdown source" : "Card document")
        #else
        view.accessibilityIdentifier = raw ? "card.source" : "card.document"
        view.accessibilityLabel = raw ? "Markdown source" : "Card document"
        view.autocapitalizationType = raw ? .none : .sentences
        view.autocorrectionType = raw ? .no : .default
        view.spellCheckingType = raw ? .no : .default
        #endif
        if newFocus, let line = host.focusLine {
            let string = visible as NSString
            var offset = 0
            if line > 1 {
                for _ in 1..<line where offset < string.length {
                    offset = NSMaxRange(string.lineRange(for: NSRange(location: offset, length: 0)))
                }
            }
            let range = NSRange(location: offset, length: 0)
            view.focus()
            view.selectionRange = range
            view.scrollRangeToVisible(range)
        }
    }

    private func install(_ model: (text: NSAttributedString, raw: Bool), in view: DocumentTextView, selection: NSRange) {
        changing = true
        defer { changing = false }
        raw = model.raw
        visible = model.text.string
        let storage = view.nativeStorage
        if view.nativeText.utf8.elementsEqual(visible.utf8) {
            // Change styles in place so TextKit owns the insertion point and marked text.
            storage.beginEditing()
            model.text.enumerateAttributes(in: NSRange(location: 0, length: model.text.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
        } else {
            storage.setAttributedString(model.text)
        }
        let location = min(selection.location, model.text.length)
        let next = NSRange(location: location, length: min(selection.length, model.text.length-location))
        if view.selectionRange != next { view.selectionRange = next }
        if model.text.length == 0 { view.typingAttributes = attributes(.init(text: ""), raw: model.raw) }
    }

    func advanceFromTitle(_ range: NSRange) -> Bool {
        guard host.editable, !raw, let view, !view.composing, range.length == 0,
              let end = visible.firstIndex(of: "\n"), range.location == end.utf16Offset(in: visible) else { return false }
        let bodyStart = NSRange(location: range.location + 1, length: 0)
        view.selectionRange = bodyStart
        view.scrollRangeToVisible(bodyStart)
        return true
    }

    func shouldEdit(_ range: NSRange, with replacement: String) -> Bool {
        guard !changing, let view, let source, host.editable else { return false }
        guard NSMaxRange(range) <= (visible as NSString).length else { return true }
        pending = nil
        previousSelection = view.selectionRange
        if raw || view.composing { return true }
        guard let edit = NativeCardDocumentCodec.edit(source, range: range, replacement: replacement, session: sessionID) else { return false }
        let proposed = (visible as NSString).replacingCharacters(in: range, with: replacement)
        let model = presentation(edit.document)
        if proposed.utf8.elementsEqual(model.text.string.utf8) {
            pending = (proposed, edit, model)
            return true
        }
        // A structural edit such as splitting a list also draws the next bullet.
        registerUndo(source, selection: view.selectionRange)
        previousSelection = nil
        publish(edit.document, in: view, model: model, selection: .init(location: edit.caret, length: 0))
        return false
    }

    var canFormat: Bool {
        guard host.editable, !raw, let view, let titleEnd = visible.firstIndex(of: "\n") else { return false }
        return view.selectionRange.length > 0 && view.selectionRange.location > titleEnd.utf16Offset(in: visible)
    }

    func format(_ style: String) {
        guard canFormat, let view, let source,
              let updated = NativeCardDocumentCodec.formatting(source, range: view.selectionRange, style: style, session: sessionID),
              !source.utf8.elementsEqual(updated.utf8) else { return }
        restore(updated, selection: view.selectionRange)
    }

    private func restore(_ document: String, selection: NSRange) {
        guard let view, let before = source, host.editable else { return }
        registerUndo(before, selection: view.selectionRange)
        publish(document, in: view, model: presentation(document), selection: selection)
    }

    private func registerUndo(_ document: String, selection: NSRange) {
        guard let manager = view?.documentUndo.history else { return }
        let startGroup = !manager.isUndoing && !manager.isRedoing
        if startGroup { manager.beginUndoGrouping() }
        defer { if startGroup { manager.endUndoGrouping() } }
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restore(document, selection: selection) }
        }
    }

    private func publish(_ value: String, in view: DocumentTextView,
                         model: (text: NSAttributedString, raw: Bool), selection: NSRange) {
        source = value
        install(model, in: view, selection: selection)
        host.document = value
    }

    func changed() {
        guard !changing, let view, let source else { return }
        let text = view.nativeText
        let previous = pending
        pending = nil
        let selectionBefore = previousSelection ?? view.selectionRange
        previousSelection = nil
        guard !visible.utf8.elementsEqual(text.utf8) else { return }
        if raw {
            registerUndo(source, selection: selectionBefore)
            visible = text
            self.source = text
            host.document = text
            return
        }
        let reusable = previous.flatMap { $0.viewText.utf8.elementsEqual(text.utf8) ? $0 : nil }
        let edit: NativeDocumentEdit?
        if let reusable {
            edit = reusable.edit
        } else {
            // Dictation, undo, accessibility replacements and marked text may arrive
            // through TextKit without a single should-change range.
            let change = Self.change(from: visible, to: text, caret: view.selectionRange.location)
            edit = NativeCardDocumentCodec.edit(source, range: change.range, replacement: change.text, session: sessionID)
        }
        guard let edit else {
            install(presentation(source), in: view, selection: view.selectionRange)
            return
        }
        registerUndo(source, selection: selectionBefore)
        if view.composing {
            self.source = edit.document
            visible = text
            host.document = edit.document
        } else {
            let model = reusable?.presentation ?? presentation(edit.document)
            let selection = text.utf8.elementsEqual(model.text.string.utf8)
                ? view.selectionRange : NSRange(location: edit.caret, length: 0)
            publish(edit.document, in: view, model: model, selection: selection)
        }
    }

    private static func change(from old: String, to new: String, caret: Int) -> (range: NSRange, text: String) {
        let a = Array(old.unicodeScalars), b = Array(new.unicodeScalars)
        var left = 0, aEnd = a.count, bEnd = b.count
        // When UIKit has already inserted Return immediately before an existing
        // newline, the native caret identifies which identical newline was typed.
        var prefixLength = 0
        while left < aEnd && left < bEnd && a[left] == b[left] {
            let width = a[left].value > 0xffff ? 2 : 1
            guard prefixLength + width <= caret else { break }
            prefixLength += width
            left += 1
        }
        while aEnd > left && bEnd > left && a[aEnd-1] == b[bEnd-1] { aEnd -= 1; bEnd -= 1 }
        let length = String(String.UnicodeScalarView(a[left..<aEnd])).utf16.count
        return (NSRange(location: prefixLength, length: length), String(String.UnicodeScalarView(b[left..<bEnd])))
    }
}

#if os(macOS)
extension DocumentTextSurface: NSViewRepresentable {
    func makeCoordinator() -> DocumentTextCoordinator { DocumentTextCoordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = DocumentTextView()
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.drawsBackground = false
        view.allowsUndo = true
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.delegate = context.coordinator
        scroll.documentView = view
        context.coordinator.refresh(self, in: view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let view = scroll.documentView as? DocumentTextView { context.coordinator.refresh(self, in: view) }
    }
}

extension DocumentTextCoordinator: NSTextViewDelegate {
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let replacementString else { return false }
        return shouldEdit(affectedCharRange, with: replacementString)
    }
    func textDidChange(_ notification: Notification) { changed() }
}
#else
extension DocumentTextSurface: UIViewRepresentable {
    func makeCoordinator() -> DocumentTextCoordinator { DocumentTextCoordinator(self) }

    func makeUIView(context: Context) -> DocumentTextView {
        let view = DocumentTextView()
        view.backgroundColor = .clear
        view.adjustsFontForContentSizeCategory = true
        view.alwaysBounceVertical = false
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.allowsEditingTextAttributes = false
        let toolbar = UIToolbar()
        let done = UIBarButtonItem(barButtonSystemItem: .done, target: view, action: #selector(UIResponder.resignFirstResponder))
        done.accessibilityIdentifier = "card.dismiss-keyboard"
        done.accessibilityLabel = NSLocalizedString("Done", comment: "Dismiss the card document keyboard")
        toolbar.items = [.flexibleSpace(), done]
        toolbar.sizeToFit()
        view.inputAccessoryView = toolbar
        view.delegate = context.coordinator
        context.coordinator.refresh(self, in: view)
        return view
    }

    func updateUIView(_ view: DocumentTextView, context: Context) {
        context.coordinator.refresh(self, in: view)
    }
}

extension DocumentTextCoordinator: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if text == "\n", advanceFromTitle(range) { return false }
        return shouldEdit(range, with: text)
    }
    func textViewDidChange(_ textView: UITextView) { changed() }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard canFormat else { return UIMenu(children: suggestedActions) }
        let styles = UIMenu(title: "Format", children: [
            UIAction(title: "Bold", image: UIImage(systemName: "bold")) { [weak self] _ in self?.format("strong") },
            UIAction(title: "Italic", image: UIImage(systemName: "italic")) { [weak self] _ in self?.format("em") }
        ])
        return UIMenu(children: suggestedActions + [styles])
    }
}
#endif
