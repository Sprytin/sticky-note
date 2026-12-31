import AppKit
import Carbon.HIToolbox
import SwiftUI

// The details window: a task's notes as markdown, styled while you type and saved by itself.

/// Text colour at a given strength. Resolved when drawn, so it follows the theme.
func ink(_ strength: CGFloat) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: strength) : NSColor(white: 0, alpha: strength) }
}

// MARK: - Markdown styling. The text itself stays plain markdown.

enum Markdown {
    static let size: CGFloat = 13
    static let base: [NSAttributedString.Key: Any] = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        p.paragraphSpacing = 2
        return [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: p]
    }()
    static let schemes: Set<String> = ["http", "https", "mailto", "tel"]   // notes in shared lists are written by others

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: .anchorsMatchLines) }
    private static let fence = rx("^```[^\\n]*\\n(?:.*\\n)*?```[ \\t]*$")
    private static let code = rx("`[^`\\n]+`")
    private static let link = rx("\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)")
    private static let heading = rx("^(#{1,6}[ \\t]+)\\S.*$")
    private static let quote = rx("^>.*$")
    private static let bold = rx("(\\*\\*|__)(?=\\S)(.+?)(?<=\\S)\\1")
    private static let italic = rx("(?<![*_\\w])([*_])(?![\\s*_])([^*_\\n]+?)(?<!\\s)\\1(?![*_\\w])")
    private static let strike = rx("(~~)(?=\\S)(.+?)(?<=\\S)~~")
    static let item = rx("^([ \\t]*)([-*+]|\\d+[.)])([ \\t]+)(\\[[ xX]\\][ \\t]+)?")
    private static let urls = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// By the first letter of the line, not counting a list mark; without letters, as the interface.
    static func isRightToLeft(_ line: String) -> Bool {
        let mark = item.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))?.range.length ?? 0
        let first = (line as NSString).substring(from: mark).unicodeScalars.first { $0.properties.isAlphabetic }
        return first.map { (0x590...0x8FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) } ?? rightToLeft
    }

    static func style(_ st: NSTextStorage) {
        let s = st.string as NSString, all = NSRange(location: 0, length: s.length)
        let faint = ink(0.5)
        var skip: [NSRange] = []
        func each(_ r: NSRegularExpression, _ f: (NSTextCheckingResult) -> Void) {
            for m in r.matches(in: st.string, range: all) where !skip.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { f(m) }
        }
        func trait(_ t: NSFontTraitMask, _ r: NSRange) {
            st.enumerateAttribute(.font, in: r) { f, r, _ in
                if let f = f as? NSFont { st.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: t), range: r) }
            }
        }
        func setLink(_ text: String, _ r: NSRange) {
            guard let u = URL(string: text), schemes.contains(u.scheme?.lowercased() ?? "") else { return }
            st.addAttributes([.link: u, .underlineStyle: NSUnderlineStyle.single.rawValue], range: r)
        }
        st.beginEditing()
        st.setAttributes(base, range: all)
        each(heading) { m in
            let level = s.substring(with: m.range(at: 1)).filter { $0 == "#" }.count
            st.addAttribute(.font, value: NSFont.systemFont(ofSize: level == 1 ? 18 : level == 2 ? 16 : 14, weight: .bold), range: m.range)
            st.addAttribute(.foregroundColor, value: faint, range: m.range(at: 1))
        }
        let mono: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular),
                                                   .backgroundColor: ink(0.09)]
        for r in [fence, code] { each(r) { st.addAttributes(mono, range: $0.range); skip.append($0.range) } }
        each(quote) { st.addAttribute(.foregroundColor, value: ink(0.7), range: $0.range) }
        each(item) { m in
            let p = (base[.paragraphStyle] as! NSParagraphStyle).mutableCopy() as! NSMutableParagraphStyle
            p.headIndent = ceil(st.attributedSubstring(from: m.range).size().width)   // wrapped lines align with the text
            st.addAttribute(.paragraphStyle, value: p, range: s.lineRange(for: m.range))
            st.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: m.range)
            let box = m.range(at: 4)
            if box.location != NSNotFound, s.substring(with: box).lowercased().hasPrefix("[x") {
                var end = 0, start = m.range.upperBound
                s.getLineStart(nil, end: nil, contentsEnd: &end, for: m.range)
                start = min(start, end)
                st.addAttributes([.strikethroughStyle: 1, .foregroundColor: faint], range: NSRange(location: start, length: end - start))
            }
        }
        each(link) { m in
            st.addAttribute(.foregroundColor, value: faint, range: m.range)
            st.addAttribute(.foregroundColor, value: NSColor.labelColor, range: m.range(at: 1))
            setLink(s.substring(with: m.range(at: 2)), m.range(at: 1))
            skip.append(m.range)
        }
        each(urls) { m in setLink(m.url?.absoluteString ?? "", m.range); skip.append(m.range) }
        for (r, t) in [(bold, NSFontTraitMask.boldFontMask), (italic, .italicFontMask), (strike, NSFontTraitMask())] {
            each(r) { m in
                if t.isEmpty { st.addAttribute(.strikethroughStyle, value: 1, range: m.range(at: 2)) } else { trait(t, m.range(at: 2)) }
                let n = m.range(at: 1).length
                for x in [m.range.location, m.range.upperBound - n] { st.addAttribute(.foregroundColor, value: faint, range: NSRange(location: x, length: n)) }
            }
        }
        s.enumerateSubstrings(in: all, options: [.byParagraphs, .substringNotRequired]) { _, line, whole, _ in
            guard whole.length > 0, let old = st.attribute(.paragraphStyle, at: whole.location, effectiveRange: nil) as? NSParagraphStyle else { return }
            let p = old.mutableCopy() as! NSMutableParagraphStyle
            p.baseWritingDirection = isRightToLeft(s.substring(with: line)) ? .rightToLeft : .leftToRight
            st.addAttribute(.paragraphStyle, value: p, range: whole)
        }
        st.endEditing()
    }
}

// MARK: - Editor

final class Editor: NSTextView {
    var onClose: () -> Void = {}
    private var ns: NSString { string as NSString }

    /// One undoable change.
    private func replace(_ r: NSRange, _ new: String, select: NSRange) {
        guard shouldChangeText(in: r, replacementString: new) else { return }
        textStorage?.replaceCharacters(in: r, with: new)
        didChangeText()
        setSelectedRange(select)
        scrollRangeToVisible(select)
    }

    func wrap(_ mark: String) {
        let r = selectedRange(), n = (mark as NSString).length
        let before = NSRange(location: r.location - n, length: n), after = NSRange(location: r.upperBound, length: n)
        // Stars before the selection: one is italic, two bold, three both.
        var stars = 0
        while stars < r.location, ns.character(at: r.location - stars - 1) == 42 { stars += 1 }
        if before.location >= 0, after.upperBound <= ns.length, ns.substring(with: before) == mark, ns.substring(with: after) == mark,
           mark != "*" || stars % 2 == 1 {
            replace(NSRange(location: before.location, length: r.length + 2 * n), ns.substring(with: r), select: NSRange(location: before.location, length: r.length))
        } else {
            replace(r, mark + ns.substring(with: r) + mark, select: NSRange(location: r.location + n, length: r.length))
        }
    }

    /// Adds the marker to every selected line, replacing another kind; removes it when all have it already.
    func prefixLines(_ marker: String) {
        var area = ns.lineRange(for: selectedRange())
        if area.length > 0, ns.character(at: area.upperBound - 1) == 10 { area.length -= 1 }
        let lines = ns.substring(with: area).components(separatedBy: "\n")
        func split(_ l: String) -> (indent: String, marker: String, text: String) {
            let indent = String(l.prefix { $0 == " " || $0 == "\t" }), rest = String(l.dropFirst(indent.count))
            let m = rest.range(of: "^(#{1,6} +|([-*+]|\\d+[.)]) +(\\[[ xX]\\] +)?)", options: .regularExpression)
            return (indent, m.map { String(rest[$0]) } ?? "", m.map { String(rest[$0.upperBound...]) } ?? rest)
        }
        func same(_ m: String) -> Bool { m.lowercased().replacingOccurrences(of: "[x]", with: "[ ]") == marker }
        let parts = lines.map(split), blank = { (p: (indent: String, marker: String, text: String)) in lines.count > 1 && p.marker.isEmpty && p.text.isEmpty }
        let off = parts.allSatisfy { blank($0) || same($0.marker) }
        let new = parts.map { blank($0) ? $0.indent : $0.indent + (off ? "" : marker) + $0.text }.joined(separator: "\n")
        let end = area.location + (new as NSString).length
        replace(area, new, select: lines.count > 1 ? NSRange(location: area.location, length: end - area.location) : NSRange(location: end, length: 0))
    }

    private func webURL(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.contains(where: \.isWhitespace),
              let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return nil }
        return t
    }
    /// Uses the address on the clipboard, if there is one.
    func link(_ url: String? = nil) {
        let r = selectedRange(), text = ns.substring(with: r), length = (text as NSString).length
        let address = url ?? webURL(NSPasteboard.general.string(forType: .string)) ?? "https://"
        let whole = "[\(text)](\(address))", n = (whole as NSString).length
        // Next to be typed: the name if it's missing, else the address, else what follows the link.
        let select = length == 0 ? NSRange(location: r.location + 1, length: 0)
            : NSRange(location: r.location + (address == "https://" ? n - 1 : n), length: 0)
        replace(r, whole, select: select)
    }
    override func paste(_ sender: Any?) {
        if selectedRange().length > 0, !ns.substring(with: selectedRange()).contains("\n"),
           let u = webURL(NSPasteboard.general.string(forType: .string)) { return link(u) }
        pasteAsPlainText(sender)
    }

    /// The list marker of the line the caret is in, when the caret is past it.
    private func marker() -> (line: NSRange, match: NSTextCheckingResult)? {
        let r = selectedRange(), line = ns.lineRange(for: NSRange(location: r.location, length: 0))
        guard let m = Markdown.item.firstMatch(in: string, range: line), r.location >= m.range.upperBound else { return nil }
        return (line, m)
    }
    override func insertNewline(_ sender: Any?) {
        guard let (line, m) = marker() else { return super.insertNewline(sender) }
        let rest = ns.substring(with: NSRange(location: m.range.upperBound, length: line.upperBound - m.range.upperBound))
        if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {   // Return on an empty item ends the list
            return replace(m.range, "", select: NSRange(location: m.range.location, length: 0))
        }
        var bullet = ns.substring(with: m.range(at: 2))
        if let n = Int(bullet.dropLast()) { bullet = "\(n + 1)\(bullet.last!)" }
        let next = "\n" + ns.substring(with: m.range(at: 1)) + bullet + " " + (m.range(at: 4).location == NSNotFound ? "" : "[ ] ")
        let r = selectedRange()
        replace(r, next, select: NSRange(location: r.location + (next as NSString).length, length: 0))
    }
    override func insertTab(_ sender: Any?) {
        guard let (line, _) = marker() else { return super.insertTab(sender) }
        let r = selectedRange()
        replace(NSRange(location: line.location, length: 0), "  ", select: NSRange(location: r.location + 2, length: r.length))
    }
    override func insertBacktab(_ sender: Any?) {
        guard let (line, m) = marker() else { return }
        let n = min(2, m.range(at: 1).length), r = selectedRange()
        if n > 0 { replace(NSRange(location: line.location, length: n), "", select: NSRange(location: r.location - n, length: r.length)) }
    }

    /// The box under the mouse, so that a click ticks it.
    private func box(at e: NSEvent) -> NSRange? {
        guard let lm = layoutManager, let tc = textContainer, ns.length > 0 else { return nil }
        var p = convert(e.locationInWindow, from: nil)
        p.x -= textContainerOrigin.x; p.y -= textContainerOrigin.y
        let i = lm.characterIndexForGlyph(at: lm.glyphIndex(for: p, in: tc))
        guard let m = Markdown.item.firstMatch(in: string, range: ns.lineRange(for: NSRange(location: i, length: 0))), m.range(at: 4).location != NSNotFound else { return nil }
        let b = NSRange(location: m.range(at: 4).location, length: 3)
        let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: b, actualCharacterRange: nil), in: tc)
        return rect.insetBy(dx: -3, dy: -2).contains(p) ? b : nil
    }
    override func mouseDown(with e: NSEvent) {
        guard e.clickCount == 1, let b = box(at: e) else { return super.mouseDown(with: e) }
        replace(NSRange(location: b.location + 1, length: 1), ns.substring(with: b) == "[ ]" ? "x" : " ", select: selectedRange())
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        // Key codes, so that the shortcuts work in any keyboard layout.
        switch (Int(e.keyCode), flags) {
        case (kVK_ANSI_B, .command): wrap("**")
        case (kVK_ANSI_I, .command): wrap("*")
        case (kVK_ANSI_K, .command): link()
        case (kVK_ANSI_W, .command): onClose()
        case (kVK_ANSI_Z, [.command, .shift]): undoManager?.redo()
        default: return super.performKeyEquivalent(with: e)
        }
        return true
    }
    override func cancelOperation(_ sender: Any?) { onClose() }

    override func draw(_ r: NSRect) {
        super.draw(r)
        guard string.isEmpty else { return }
        (L("details.placeholder") as NSString).draw(at: NSPoint(x: textContainerOrigin.x + 5, y: textContainerOrigin.y),
            withAttributes: [.font: NSFont.systemFont(ofSize: Markdown.size), .foregroundColor: ink(0.6)])
    }
}

// MARK: - Window

final class Details: NSObject, ObservableObject, NSTextViewDelegate, NSWindowDelegate {
    private let store: Store
    let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 300),
                      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
    let editor: Editor
    let scroll = NSScrollView()
    private let glass = NSGlassEffectView()
    private(set) var id: String?
    @Published private(set) var title = ""
    @Published private(set) var failed = false
    private var saved = "", seen = ""   // last saved from here; last received from the list
    private var pending: Timer?

    init(_ store: Store) {
        self.store = store
        // TextKit 1: it repaints reliably when only the styling changes.
        let storage = NSTextStorage(), lm = NSLayoutManager(), tc = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(lm)
        lm.addTextContainer(tc)
        tc.widthTracksTextView = true
        editor = Editor(frame: .zero, textContainer: tc)
        super.init()
        editor.delegate = self
        editor.onClose = { [weak self] in self?.close() }
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = .width
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = NSSize(width: 13, height: 4)
        editor.isAutomaticQuoteSubstitutionEnabled = false   // these would break markdown and code
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.typingAttributes = Markdown.base
        editor.linkTextAttributes = [.cursor: NSCursor.pointingHand]   // colours come from the styling
        scroll.documentView = editor
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.minSize = NSSize(width: 300, height: 200)
        panel.delegate = self
        if let s = prefs.string(forKey: "detailsSize") {
            let z = NSSizeFromString(s)
            panel.setContentSize(NSSize(width: max(300, z.width), height: max(200, z.height)))
        }
        glass.style = .regular
        glass.keepShade()
        glass.cornerRadius = 16
        let host = Host(rootView: DetailsView(details: self))
        host.safeAreaRegions = []
        host.sizingOptions = []
        glass.contentView = host
        panel.contentView = glass
    }

    func applyTheme(_ look: NSAppearance?, tint: NSColor?) {
        panel.appearance = look
        glass.appearance = look
        glass.contentView?.appearance = look
        glass.tintColor = tint
    }

    func toggle(_ id: String, beside note: NSWindow, top: CGFloat) {
        let same = id == self.id
        close(animated: same)
        guard !same, self.id == nil, let item = store.items.first(where: { $0.id == id }) else { return }
        self.id = id
        title = item.text
        load(item.notes)
        seen = item.notes
        let size = panel.frame.size, gap: CGFloat = 8
        let screen = (note.screen ?? NSScreen.main)?.visibleFrame ?? note.frame
        var x = note.frame.minX - gap - size.width
        if x < screen.minX { x = min(note.frame.maxX + gap, screen.maxX - size.width) }
        let y = max(screen.minY, min(top + 10, screen.maxY) - size.height)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrameOrigin(NSPoint(x: x + (still ? 0 : x < note.frame.minX ? 10 : -10), y: y))   // slides out of the note
        panel.alphaValue = 0
        note.addChildWindow(panel, ordered: .above)   // moves together with the note
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(editor)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = still ? 0 : 0.22
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        }
    }

    private func load(_ text: String) {
        editor.string = text
        saved = clean(text)
        style()
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.undoManager?.removeAllActions()
        failed = false
    }
    private func style() {
        guard let st = editor.textStorage, !editor.hasMarkedText() else { return }
        Markdown.style(st)
        editor.typingAttributes = Markdown.base
        editor.needsDisplay = true
    }
    /// Without trailing blank space, which lists don't keep.
    private func clean(_ s: String) -> String {
        var l = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map { $0.allSatisfy(\.isWhitespace) ? "" : $0 }
        while l.last == "" { l.removeLast() }
        return l.joined(separator: "\n")
    }

    /// The list changed: follow the task, but never replace text that isn't saved yet.
    func refresh() {
        guard let id else { return }
        guard let item = store.items.first(where: { $0.id == id }), store.deleting?.id != id else {
            if store.problem == nil { close() }
            return
        }
        if title != item.text { title = item.text }
        guard item.notes != seen else { return }
        seen = item.notes
        if clean(seen) != saved, clean(editor.string) == saved { load(seen) }
    }

    func textDidChange(_ n: Notification) {
        style()
        pending?.invalidate()
        let t = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in self?.save() }
        RunLoop.main.add(t, forMode: .common)
        pending = t
    }
    @discardableResult func save() -> Bool {
        pending?.invalidate()
        guard let id else { return true }
        let text = clean(editor.string)
        guard text != saved else { failed = false; return true }
        let ok = store.setNotes(id, text)
        if ok { saved = text }
        failed = !ok
        return ok
    }
    /// If saving fails the window stays, so the text can be copied; closing once more gives it up.
    func close(animated: Bool = true) {
        guard id != nil else { return }
        let warned = failed
        guard save() || warned else { NSSound.beep(); return }
        id = nil
        failed = false
        panel.parent?.removeChildWindow(panel)
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in if let self, id == nil { panel.orderOut(nil) } })   // unless opened again meanwhile
    }

    func textView(_ v: NSTextView, clickedOnLink link: Any, at i: Int) -> Bool {
        if let u = link as? URL, Markdown.schemes.contains(u.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(u) }
        return true
    }
    func windowDidResignKey(_ n: Notification) { save() }
    func windowDidEndLiveResize(_ n: Notification) { prefs.set(NSStringFromSize(panel.frame.size), forKey: "detailsSize") }
    func windowShouldZoom(_ w: NSWindow, toFrame f: NSRect) -> Bool { false }
}

struct EditorView: NSViewRepresentable {
    let scroll: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { scroll }
    func updateNSView(_ v: NSScrollView, context: Context) {}
}

struct DetailsView: View {
    @ObservedObject var details: Details
    @AppStorage("language") private var language = "system"

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(details.title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                button("xmark", "details.close") { details.close() }
            }
            .padding(.leading, 18).padding(.trailing, 10).padding(.top, 12).padding(.bottom, 6)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            EditorView(scroll: details.scroll)
            if details.failed {
                Label(L("details.failed"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.top, 6)
            }
            HStack(spacing: 4) {
                button("textformat.size", "md.heading") { details.editor.prefixLines("## ") }
                button("bold", "md.bold", "⌘B") { details.editor.wrap("**") }
                button("italic", "md.italic", "⌘I") { details.editor.wrap("*") }
                button("list.bullet", "md.list") { details.editor.prefixLines("- ") }
                button("checklist", "md.checklist") { details.editor.prefixLines("- [ ] ") }
                button("link", "md.link", "⌘K") { details.editor.link() }
                button("chevron.left.forwardslash.chevron.right", "md.code") { details.editor.wrap("`") }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(language)
        .uiDirection()
        .ignoresSafeArea()
    }
    private func button(_ symbol: String, _ key: String, _ shortcut: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(soft)
                .frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shortcut.isEmpty ? L(key) : "\(L(key)) \(shortcut)")
        .accessibilityLabel(L(key))
    }
}
