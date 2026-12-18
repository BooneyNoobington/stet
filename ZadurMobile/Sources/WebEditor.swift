import ObjectiveC
import SwiftUI
import WebKit
import ZadurKit

/// The Mac's writing pane (editor/, CodeMirror 6) in a web view: the same live preview,
/// comments, quotes and dashes as on the Mac, and the text exactly as written (a final line
/// break included). One per app, moved from scene to scene, as on the Mac.
/// Swift → JS through `window.zadur.*` (see editor/src/api.ts), JS → Swift through the
/// `zadur` message handler (`ready`, `changed`, `stats`, `format`, `cursor`, `openWiki`).
@MainActor
@Observable
final class WebEditor: NSObject {
    /// The few formats a novel needs, as the Mac's format buttons have them.
    enum Format: String, CaseIterable, Identifiable {
        case italic, bold, quote, comment

        var id: String { rawValue }
        var label: String {
            switch self {
            case .italic: "Kursiv"
            case .bold: "Fett"
            case .quote: "Zitat"
            case .comment: "Kommentar"
            }
        }
        var symbol: String {
            switch self {
            case .italic: "italic"
            case .bold: "bold"
            case .quote: "text.quote"
            case .comment: "plus.bubble"
            }
        }
    }

    private(set) var isReady = false
    /// Which formats the selection is in (italic, bold, quote), for the format buttons.
    private(set) var activeFormats: Set<Format> = []

    /// A wiki entry whose name the cursor is on.
    struct WikiName: Equatable {
        let id: String
        let title: String
    }
    /// The wiki name at the cursor, and a selection that could become an entry: what a Mac's
    /// right-click offers, here above the keyboard.
    private(set) var wikiAtCursor: WikiName?
    private(set) var selectionForWiki = ""

    /// A word the spelling check marked, with what can be done about it.
    struct SpellingHelp: Equatable {
        /// UTF-16 offsets, as the editor counts.
        let range: NSRange
        let word: String
        let suggestions: [String]
        /// For a hint (the apostrophe in a German genitive): why; nil for a misspelling.
        let reason: String?
    }
    /// The marked word the cursor is on: suggestions above the keyboard, where a Mac has the
    /// right-click menu.
    private(set) var spellingAtCursor: SpellingHelp?
    /// The text has the keyboard (not the search field, say): the format bar shows.
    private(set) var hasFocus = false

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored var onChange: (() -> Void)?
    /// Typing, at most every 15 seconds: the writing minutes count from it.
    @ObservationIgnored var onActivity: (() -> Void)?
    @ObservationIgnored var onWords: ((Int) -> Void)?
    /// A wiki entry is to be opened (by its ID), or a selected name to get one.
    @ObservationIgnored var onOpenWiki: ((String) -> Void)?
    @ObservationIgnored var onAddToWiki: ((String, WikiKind) -> Void)?
    /// Suggestions for a marked word (its range, the word, whether it's a hint); nil: not marked after all.
    @ObservationIgnored var helpWithSpelling: ((NSRange, String, Bool) -> SpellingHelp?)?
    @ObservationIgnored var onAllowWord: ((String) -> Void)?
    @ObservationIgnored var onIgnoreWord: ((String) -> Void)?
    @ObservationIgnored private var readyWaiters: [CheckedContinuation<Void, Never>] = []

    /// The built editor (editor/dist), copied into the app by the build.
    static var directory: URL? { Bundle.main.url(forResource: "editor", withExtension: nil) }

    override init() {
        let configuration = WKWebViewConfiguration()
        let content = WKUserContentController()
        // No zooming: the text has its size from the settings.
        content.addUserScript(WKUserScript(
            source: "document.querySelector('meta[name=viewport]').content = 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no'",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        configuration.userContentController = content
        // Apple's writing tools show their results in a panel of their own, as on the Mac:
        // rewriting in place could drop text the editor hides (markup, comments).
        if #available(iOS 18.0, *) { configuration.writingToolsBehavior = .limited }
        let webView = EditorWebView(frame: .zero, configuration: configuration)
        self.webView = webView
        super.init()
        webView.onHardwareReturn = { [weak self] shift in self?.hardwareReturn(shift: shift) }
        content.add(WeakMessageHandler(self), name: "zadur")
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        // The editor scrolls itself; the page around it stays put.
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        Self.adaptTextView(of: webView)
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }  // Safari ▸ Develop ▸ Simulator
        #endif
        if let index = Self.directory?.appendingPathComponent("index.html") {
            webView.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
        }
    }

    /// The view that takes the keyboard (WebKit's content view) gets a subclass, as apps commonly
    /// do, with two changes:
    /// - No bar of WebKit's own above the keyboard, for web forms (arrows from field to field,
    ///   a tick): of no use for one text, and the format bar goes there.
    /// - It takes the system's keyboard focus while it has the keyboard. Otherwise, with a
    ///   hardware keyboard, iPadOS leaves that focus on the scene list: Return "selected" the
    ///   scene instead of starting a new line, and the arrow keys went from scene to scene. Only
    ///   once it has the keyboard: focused at the touch, WebKit put the cursor at the start of
    ///   the text instead of where the writer tapped.
    private static func adaptTextView(of webView: WKWebView) {
        guard let content = textView(of: webView) else { return }
        let base: AnyClass = type(of: content)
        let name = NSStringFromClass(base) + "_Zadur"
        var subclass: AnyClass? = NSClassFromString(name)
        if subclass == nil, let made = objc_allocateClassPair(base, name, 0) {
            let selector = #selector(getter: UIResponder.inputAccessoryView)
            let none: @convention(block) (AnyObject) -> UIView? = { _ in nil }
            if let method = class_getInstanceMethod(base, selector) {
                class_addMethod(made, selector, imp_implementationWithBlock(none), method_getTypeEncoding(method))
            }
            let focusable = #selector(getter: UIView.canBecomeFocused)
            let whileTyping: @convention(block) (UIResponder) -> Bool = { view in view.isFirstResponder }
            if let method = class_getInstanceMethod(base, focusable) {
                class_addMethod(made, focusable, imp_implementationWithBlock(whileTyping), method_getTypeEncoding(method))
            }
            objc_registerClassPair(made)
            subclass = made
        }
        if let subclass { object_setClass(content, subclass) }
    }

    private static func textView(of webView: WKWebView) -> UIView? {
        webView.scrollView.subviews.first { NSStringFromClass(type(of: $0)).hasPrefix("WKContent") }
    }

    /// On an iPad, WebKit's arrows from field to field sit in the keyboard's shortcut bar
    /// instead; undo, redo and paste stay.
    func removeFieldArrows() {
        clearFieldArrows()
        DispatchQueue.main.async { [weak self] in self?.clearFieldArrows() }  // WebKit fills the bar as the keyboard comes
    }

    private func clearFieldArrows() {
        for responder in [webView, Self.textView(of: webView)].compactMap({ $0 as UIResponder? }) {
            responder.inputAssistantItem.trailingBarButtonGroups = []
        }
    }

    /// A Return from a hardware keyboard goes to the editor here, once (see `EditorWebView`).
    private func hardwareReturn(shift: Bool) {
        Task { _ = try? await call("window.zadur.enter(s); return true", ["s": shift]) }
    }

    func waitUntilReady() async {
        if isReady { return }
        await withCheckedContinuation { readyWaiters.append($0) }
    }

    // MARK: Swift → JS

    @discardableResult
    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        await waitUntilReady()
        return try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }

    /// Shows a scene's text (a new undo history, at the top).
    func load(_ text: String) async throws {
        try await call("return window.zadur.load(text).length", ["text": text])
    }

    /// Selects a range (UTF-16 offsets) and scrolls it into the middle.
    func select(from: Int, to: Int) async {
        _ = try? await call("window.zadur.select(a, b); return true", ["a": from, "b": to])
    }

    /// Shows a passage: the cursor goes to its start, the passage is scrolled into the middle
    /// and marked for a moment. Not selected: a selection made while the keyboard is down puts
    /// WebKit into a mode where taps no longer reach the text. `focus` false: without bringing
    /// up the keyboard.
    func show(from: Int, to: Int, focus: Bool = true) async {
        let script = "window.zadur[f ? 'select' : 'reveal'](a, a); window.zadur.setSearchMatches([{from: a, to: b}], 0); return true"
        _ = try? await call(script, ["a": from, "b": to, "f": focus])
        try? await Task.sleep(for: .seconds(3))
        _ = try? await call("window.zadur.setSearchMatches([], -1); return true")
    }

    /// Highlights what a search found in the scene, the current match stronger.
    func setSearchMatches(_ ranges: [NSRange], current: Int?) async {
        let list = ranges.map { ["from": $0.location, "to": NSMaxRange($0)] }
        _ = try? await call("window.zadur.setSearchMatches(l, c); return true", ["l": list, "c": current ?? -1])
    }

    /// Scrolls a passage into the middle and puts the cursor at its start, without taking the
    /// keyboard (and without selecting it, see `show`).
    func reveal(_ range: NSRange) async {
        _ = try? await call("window.zadur.reveal(a, a); return true", ["a": range.location])
    }

    /// The selection, or the cursor.
    func selection() async -> NSRange {
        guard isReady, let value = (try? await call("return window.zadur.selection()")) as? [String: Any],
              let from = (value["from"] as? NSNumber)?.intValue, let to = (value["to"] as? NSNumber)?.intValue
        else { return NSRange(location: 0, length: 0) }
        return NSRange(location: from, length: max(0, to - from))
    }

    /// The wiki's names, for underlining (see editor/src/wiki.ts).
    func setWikiTerms(_ terms: [[String: Any]]) async {
        _ = try? await call("window.zadur.setWikiTerms(t); return true", ["t": terms])
    }

    /// Replaces a range (UTF-16 offsets) as one edit that can be undone.
    func replaceRange(from: Int, to: Int, with text: String) async throws {
        try await call("window.zadur.replaceRange(a, b, t); return true", ["a": from, "b": to, "t": text])
    }

    /// The red and the quieter blue lines of the spelling check (UTF-16 ranges); a word that has
    /// changed since is left alone.
    func setMisspellings(_ list: [(range: NSRange, word: String)], hints: [(range: NSRange, word: String)] = []) async {
        let items = list.map { ["from": $0.range.location, "to": NSMaxRange($0.range), "word": $0.word] as [String: Any] }
            + hints.map { ["from": $0.range.location, "to": NSMaxRange($0.range), "word": $0.word, "kind": "hint"] as [String: Any] }
        _ = try? await call("window.zadur.setMisspellings(l); return true", ["l": items])
    }

    /// A suggestion for the marked word at the cursor (one edit that can be undone), if the word
    /// is still there.
    func replaceMarked(_ help: SpellingHelp, with replacement: String) {
        Task {
            guard let text = try? await text(), NSMaxRange(help.range) <= (text as NSString).length,
                  (text as NSString).substring(with: help.range) == help.word
            else { return }
            try? await replaceRange(from: help.range.location, to: NSMaxRange(help.range), with: replacement)
        }
    }

    /// In someone else's book, new comments carry this name (`{>>@Name: …<<}`); nil: none.
    func setCommentAuthor(_ name: String?) async {
        _ = try? await call("window.zadur.setCommentAuthor(n); return true", ["n": name ?? NSNull()])
    }

    /// A TODO at the cursor, or on the selection (the Mac's ⌥⌘T).
    func insertTodo() {
        Task { _ = try? await call("return window.zadur.format('todo')") }
    }

    /// Replaces the whole text as one edit that can be undone (an older version brought back).
    func replaceText(_ text: String) async throws {
        try await call("window.zadur.replaceText(text); return true", ["text": text])
    }

    /// As `replaceText`, but only from the first to the last place that differs: the cursor and
    /// what's on screen stay where they are.
    func change(to new: String) async throws {
        let old = try await text()
        guard let (range, replacement) = Self.difference(from: old, to: new) else { return }
        try await replaceRange(from: range.location, to: NSMaxRange(range), with: replacement)
    }

    /// What turns `old` into `new`: one range and its replacement; nil if they're the same.
    nonisolated static func difference(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
        let a = Array(old.utf16), b = Array(new.utf16)
        guard a != b else { return nil }
        var start = 0
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        if start > 0, UTF16.isLeadSurrogate(a[start - 1]) { start -= 1 }  // not through an emoji
        var end = 0
        while end < min(a.count, b.count) - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        if end > 0, UTF16.isTrailSurrogate(a[a.count - end]) { end -= 1 }
        return (NSRange(location: start, length: a.count - end - start), String(decoding: b[start..<(b.count - end)], as: UTF16.self))
    }

    func text() async throws -> String {
        guard let text = try await call("return window.zadur.getText()") as? String else { throw EditorError.noText }
        return text
    }

    /// The book's quotation marks and language (see editor/src/settings.ts).
    func apply(quotes: String, language: String) async {
        _ = try? await call("window.zadur.setSettings(s); return true", ["s": ["quotes": quotes, "language": language]])
    }

    /// Below this width the comments' margin would squeeze the text (a phone; an iPad with the
    /// contents beside the text, upright): their markers stay, and a comment shows in the text
    /// when the cursor is next to it.
    static let narrowWidth: CGFloat = 780

    /// The text's size and the room for comments, from the editor's width and the text size iOS
    /// is set to (Settings › Display & Brightness › Text Size, `category`).
    func fit(width: CGFloat, category: UIContentSizeCategory) {
        guard width > 0 else { return }
        fitted = (width, category)
        refit()
    }

    /// The writer's own factor on top of iOS's text size (the library's slider, the scene's
    /// title menu): 1 is as iOS has it.
    var textScale: Double = 1 {
        didSet { if textScale != oldValue { refit() } }
    }

    /// The text's size in points: a little smaller on a phone, as large as iOS's own text has
    /// grown (UIFontMetrics, as for body text), times the writer's factor.
    static func fontSize(phone: Bool, category: UIContentSizeCategory, scale: Double) -> Double {
        let base: CGFloat = phone ? 18 : 19
        let system = UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        return min(max((Double(system) * scale).rounded(), 12), 56)
    }

    private func refit() {
        guard let fitted else { return }
        let narrow = fitted.width < Self.narrowWidth
        let fontSize = Self.fontSize(phone: fitted.width < 500, category: fitted.category, scale: textScale)
        guard (narrow, fontSize) != (lastFit.narrow, lastFit.fontSize) else { return }
        lastFit = (narrow, fontSize)
        Task {
            _ = try? await call("document.documentElement.classList.toggle('zadur-narrow', narrow); window.zadur.setSettings(s); return true",
                                ["s": ["fontSize": fontSize], "narrow": narrow])
        }
    }
    @ObservationIgnored private var fitted: (width: CGFloat, category: UIContentSizeCategory)?
    var fittedWidth: CGFloat { fitted?.width ?? 0 }
    @ObservationIgnored private var lastFit: (narrow: Bool, fontSize: Double) = (false, 0)

    func format(_ format: Format) {
        Task { _ = try? await call("return window.zadur.format(kind)", ["kind": format.rawValue]) }
    }

    func hideKeyboard() {
        webView.endEditing(true)
        Task { _ = try? await call("document.activeElement?.blur(); return true") }
    }

    enum EditorError: LocalizedError {
        case noText
        var errorDescription: String? { "Der Text der Szene war nicht zu lesen." }
    }
}

// MARK: JS → Swift

extension WebEditor: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            readyWaiters.forEach { $0.resume() }
            readyWaiters.removeAll()
        case "changed":
            onChange?()
        case "activity":
            onActivity?()
        case "stats":
            onWords?((body["words"] as? NSNumber)?.intValue ?? 0)
        case "cursor":
            let name = (body["wikiId"] as? String).map { WikiName(id: $0, title: body["wikiTitle"] as? String ?? $0) }
            if name != wikiAtCursor { wikiAtCursor = name }
            let selection = body["selection"] as? String ?? ""
            if selection != selectionForWiki { selectionForWiki = selection }
            var help: SpellingHelp?
            if let marked = body["spelling"] as? [String: Any], let from = (marked["from"] as? NSNumber)?.intValue,
               let to = (marked["to"] as? NSNumber)?.intValue, let word = marked["word"] as? String {
                help = helpWithSpelling?(NSRange(location: from, length: to - from), word, marked["kind"] as? String == "hint")
            }
            if help != spellingAtCursor { spellingAtCursor = help }
        case "focus":
            hasFocus = body["focused"] as? Bool ?? false
        case "openWiki":
            if let id = body["id"] as? String { onOpenWiki?(id) }
        case "format":
            let active = Set([Format.italic, .bold, .quote].filter { body[$0.rawValue] as? Bool ?? false })
            if active != activeFormats { activeFormats = active }
        default:
            break
        }
    }
}

/// The editor's web view. A Return from a hardware keyboard could make two new lines: CodeMirror
/// lets WebKit insert the line on iOS and replays the key itself if WebKit takes longer than
/// 50 ms. So the app takes a hardware Return before WebKit does and hands it to the editor, once,
/// with the same bindings as Enter on the Mac. The on-screen keyboard's Return doesn't come as a
/// key command and goes its usual way. While text is being composed (marked text, as with
/// Japanese input or a dead key), Return confirms it and isn't taken.
final class EditorWebView: WKWebView {
    var onHardwareReturn: ((_ shift: Bool) -> Void)?

    private lazy var returnCommands: [UIKeyCommand] = ([[], [.shift]] as [UIKeyModifierFlags]).map { flags in
        let command = UIKeyCommand(input: "\r", modifierFlags: flags, action: #selector(hardwareReturn(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    override var keyCommands: [UIKeyCommand]? {
        let composing = (scrollView.subviews.first { NSStringFromClass(type(of: $0)).hasPrefix("WKContent") }
            as? UITextInput)?.markedTextRange != nil
        return (super.keyCommands ?? []) + (composing ? [] : returnCommands)
    }

    @objc private func hardwareReturn(_ command: UIKeyCommand) {
        onHardwareReturn?(command.modifierFlags.contains(.shift))
    }
}

/// WKUserContentController keeps its handlers; this breaks the cycle with the editor.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Shows the app's one editor; it moves here from wherever it was.
struct EditorHost: UIViewRepresentable {
    let editor: WebEditor
    /// Off while git may change the scenes' files.
    let editable: Bool

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        let webView = editor.webView
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(webView)
        }
        webView.isUserInteractionEnabled = editable
        if !editable { editor.hideKeyboard() }
    }
}

/// Above the keyboard: the formats, and a way to put the keyboard away; on a word the spelling
/// check marked, suggestions for it.
struct FormatBar: View {
    let editor: WebEditor

    var body: some View {
        VStack(spacing: 0) {
            if let help = editor.spellingAtCursor {
                SpellingRow(editor: editor, help: help)
                Divider()
            }
            formats
        }
        .background(.bar)
    }

    private var formats: some View {
        HStack(spacing: 2) {
            ForEach(WebEditor.Format.allCases) { format in
                if format == .comment {
                    // A tap: a comment. Held: a TODO instead.
                    Menu {
                        Button("TODO", systemImage: "checklist") { editor.insertTodo() }
                    } label: {
                        Label(format.label, systemImage: format.symbol).frame(width: 44, height: 40)
                    } primaryAction: {
                        editor.format(format)
                    }
                } else {
                    Button { editor.format(format) } label: {
                        Label(format.label, systemImage: format.symbol)
                            .frame(width: 44, height: 40)
                            .background(editor.activeFormats.contains(format) ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            wikiButton
            Spacer()
            Button { editor.hideKeyboard() } label: {
                Label("Tastatur ausblenden", systemImage: "keyboard.chevron.compact.down").frame(width: 44, height: 40)
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 8)
    }

    /// The name at the cursor opens its wiki entry; a selected name can get one.
    @ViewBuilder private var wikiButton: some View {
        if let name = editor.wikiAtCursor {
            Button { editor.onOpenWiki?(name.id) } label: {
                Label(name.title, systemImage: "text.book.closed")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
            }
            .accessibilityLabel("„\(name.title)“ im Wiki öffnen")
        } else if !editor.selectionForWiki.isEmpty {
            let selection = editor.selectionForWiki
            Menu {
                Section("„\(selection)“ ins Wiki aufnehmen") {
                    ForEach(WikiKind.allCases) { kind in
                        Button(kind.label) { editor.onAddToWiki?(selection, kind) }
                    }
                }
            } label: {
                Label("Ins Wiki", systemImage: "text.book.closed")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
            }
        }
    }
}
