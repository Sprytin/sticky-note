import AppKit
import Carbon.HIToolbox
import EventKit
import ServiceManagement
import Combine
import SwiftUI

let env = ProcessInfo.processInfo.environment
let fileURL = env["STICKY_FILE"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("work/todo.md")

var prefs: UserDefaults { .standard }

// MARK: - Localization: Resources/<language>.lproj/Localizable.strings

let languages: [(code: String, name: String)] = [
    ("en", "English"), ("id", "Bahasa Indonesia"), ("de", "Deutsch"), ("es", "Español"), ("fr", "Français"), ("it", "Italiano"),
    ("pt-BR", "Português (Brasil)"), ("tr", "Türkçe"), ("kk", "Қазақша"), ("ru", "Русский"), ("ar", "العربية"), ("hi", "हिन्दी"),
    ("ko", "한국어"), ("zh-Hans", "简体中文"), ("ja", "日本語"),
]

/// Follows the system (or the per-app language in System Settings) unless one is picked in the menu.
func L(_ key: String) -> String {
    let code = UserDefaults.standard.string(forKey: "language") ?? "system"
    let bundle = Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    return bundle.localizedString(forKey: key, value: nil, table: nil)
}

var uiLocale: Locale {
    let code = prefs.string(forKey: "language") ?? "system"
    return Locale(identifier: code == "system" ? Bundle.main.preferredLocalizations.first ?? "en" : code)
}

var rightToLeft: Bool { uiLocale.language.characterDirection == .rightToLeft }
extension View {
    /// The language picked in the menu sets the direction, not only the system's one.
    func uiDirection() -> some View { environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight) }
}
extension NSMenu {
    func setDirection() {
        userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        items.forEach { $0.submenu?.setDirection() }
    }
}

// MARK: - Where tasks live

struct Item: Identifiable, Equatable {
    let id: String
    var text: String
    var done: Bool
    var due: Date?
    var hasTime = false
    var notes = ""   // markdown
    var doneAt: Date?        // nil when the source doesn't keep it

    var overdue: Bool {
        guard let due, !done else { return false }
        return due < (hasTime ? Date() : Calendar.current.startOfDay(for: Date()))
    }
    var dueText: String? {
        guard let due else { return nil }
        let f = DateFormatter()
        f.locale = uiLocale
        f.dateStyle = .medium
        f.timeStyle = hasTime ? .short : .none
        f.doesRelativeDateFormatting = true
        return f.string(from: due)
    }
}

protocol Source: AnyObject {
    var items: [Item] { get }
    /// A localization key, or nil when all is well.
    var problem: String? { get }
    var onChange: () -> Void { get set }
    func add(_ text: String) -> Bool
    func rename(_ id: String, _ text: String)
    func setDone(_ id: String, _ done: Bool)
    func setNotes(_ id: String, _ notes: String) -> Bool
    func remove(_ id: String)
}

// MARK: - Reminders

final class RemindersSource: Source {
    static let ek = EKEventStore()
    static var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .reminder) }
    static var lists: [EKCalendar] {
        status == .fullAccess ? ek.calendars(for: .reminder).filter(\.allowsContentModifications) : []
    }

    private(set) var items: [Item] = []
    private(set) var problem: String?
    var onChange: () -> Void = {}
    private var reminders: [String: EKReminder] = [:]
    private var generation = 0
    private var observer: NSObjectProtocol?
    private var midnight: NSObjectProtocol?

    /// The list picked in the menu, or the default one from Reminders settings.
    var calendar: EKCalendar? {
        guard Self.status == .fullAccess else { return nil }
        return prefs.string(forKey: "remindersList").flatMap { id in Self.lists.first { $0.calendarIdentifier == id } }
            ?? Self.ek.defaultCalendarForNewReminders()
    }

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: Self.ek, queue: .main) { [weak self] _ in self?.reload() }
        midnight = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        if Self.status == .notDetermined {
            problem = "access.waiting"
            NSApp.activate()
            Self.ek.requestFullAccessToReminders { [weak self] _, error in
                if let error { NSLog("Reminders access request failed: \(error)") }
                DispatchQueue.main.async { self?.reload() }
            }
        } else {
            reload()
        }
    }
    deinit { [observer, midnight].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver) }

    func reload() {
        generation += 1
        let current = generation
        guard Self.status == .fullAccess else { return fail(Self.status == .notDetermined ? "access.waiting" : "access.denied") }
        guard let calendar else { return fail("reminders.noList") }
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date())
        let open = Self.ek.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [calendar])
        let done = Self.ek.predicateForCompletedReminders(withCompletionDateStarting: weekAgo, ending: nil, calendars: [calendar])
        Self.ek.fetchReminders(matching: open) { [weak self] a in
            Self.ek.fetchReminders(matching: done) { b in
                DispatchQueue.main.async {
                    guard let self, current == self.generation else { return }   // a newer reload is on its way
                    guard let a, let b else { return self.fail("reminders.read") }
                    let sorted = a.sorted(by: Self.before) + b.sorted { ($0.completionDate ?? .distantPast) > ($1.completionDate ?? .distantPast) }
                    self.reminders = Dictionary(sorted.map { ($0.calendarItemIdentifier, $0) }, uniquingKeysWith: { x, _ in x })
                    self.items = sorted.map(Self.item)
                    self.problem = nil
                    self.onChange()
                }
            }
        }
    }
    private func fail(_ key: String) {
        items = []
        reminders = [:]
        problem = key
        onChange()
    }

    static func item(_ r: EKReminder) -> Item {
        Item(id: r.calendarItemIdentifier, text: r.title ?? "", done: r.isCompleted,
             due: r.dueDateComponents.flatMap(Calendar.current.date(from:)), hasTime: r.dueDateComponents?.hour != nil, notes: r.notes ?? "", doneAt: r.completionDate)
    }
    /// Dated tasks first, soonest on top; then the rest, newest on top. Apps can't read the manual order.
    static func before(_ a: EKReminder, _ b: EKReminder) -> Bool {
        switch (item(a).due, item(b).due) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return (a.creationDate ?? .distantPast) > (b.creationDate ?? .distantPast)
        }
    }

    private func commit(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            reload()
            return true
        } catch {
            NSLog("Reminders save failed: \(error)")
            Self.ek.reset()
            problem = "reminders.save"
            onChange()
            return false
        }
    }
    func add(_ text: String) -> Bool {
        guard let calendar else { reload(); return false }
        return commit {
            let r = EKReminder(eventStore: Self.ek)
            r.title = text
            r.calendar = calendar
            try Self.ek.save(r, commit: true)
        }
    }
    func rename(_ id: String, _ text: String) { _ = edit(id) { $0.title = text } }
    func setDone(_ id: String, _ done: Bool) { _ = edit(id) { $0.isCompleted = done } }
    func setNotes(_ id: String, _ notes: String) -> Bool { edit(id) { $0.notes = notes.isEmpty ? nil : notes } }
    private func edit(_ id: String, _ body: (EKReminder) -> Void) -> Bool {
        guard let r = reminders[id] else { reload(); return false }
        return commit { body(r); try Self.ek.save(r, commit: true) }
    }
    func remove(_ id: String) {
        guard let r = reminders[id] else { return reload() }
        _ = commit { try Self.ek.remove(r, commit: true) }
    }
}

// MARK: - File: markdown checkboxes, with details indented by four spaces below their task.
// Any other lines in the file are kept as they are.

struct Line: Identifiable {
    var id = UUID()
    var raw: String
    var isTask = false
    var done = false
    var text = ""
    private var noteLines: [String] = []   // as they are in the file
    private var indent: Substring { raw.prefix { $0 == " " || $0 == "\t" } }

    var notes: String {
        get { noteLines.map { l in [indent + "    ", indent + "\t"].first { l.hasPrefix($0) }.map { String(l.dropFirst($0.count)) } ?? "" }.joined(separator: "\n") }
        set { noteLines = newValue.isEmpty ? [] : newValue.components(separatedBy: "\n").map { $0.isEmpty ? "" : indent + "    " + $0 } }
    }

    /// Splits a file into lines, folding each task's indented block into the task.
    static func parse(_ parts: [String]) -> [Line] {
        var result: [Line] = [], blanks: [String] = []
        for p in parts {
            if let t = result.last, t.isTask {
                if p.trimmingCharacters(in: .whitespaces).isEmpty { blanks.append(p); continue }
                if p.hasPrefix(t.indent + "    ") || p.hasPrefix(t.indent + "\t") {
                    result[result.count - 1].noteLines += blanks + [p]
                    blanks = []
                    continue
                }
            }
            result += blanks.map(Line.init(raw:)) + [Line(raw: p)]
            blanks = []
        }
        return result + blanks.map(Line.init(raw:))
    }

    init(raw: String) {
        self.raw = raw
        let t = raw.trimmingCharacters(in: .whitespaces)
        for (prefix, d) in [("- [ ] ", false), ("- [x] ", true), ("- [X] ", true)] where t.hasPrefix(prefix) {
            isTask = true
            done = d
            text = String(t.dropFirst(prefix.count))
        }
    }
    init(text: String) { self.raw = ""; self.text = text; isTask = true }

    var output: String {
        guard isTask else { return raw }
        return (["\(indent)- [\(done ? "x" : " ")] \(text)"] + noteLines).joined(separator: "\n")
    }
}

final class FileSource: Source {
    private var lines: [Line] = []
    private(set) var problem: String?
    var onChange: () -> Void = {}
    private var timer: Timer?
    private var lastContent: String?

    var items: [Item] { lines.filter(\.isTask).map { Item(id: $0.id.uuidString, text: $0.text, done: $0.done, notes: $0.notes) } }

    init() {
        reload()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.reload() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    deinit { timer?.invalidate() }

    /// Returns false when the file exists but can't be read, so it is never overwritten blindly.
    @discardableResult func reload() -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            if lastContent != nil { lines = []; lastContent = nil; onChange() }
            return true
        }
        guard let s = try? String(contentsOf: fileURL, encoding: .utf8) else {
            if problem != "error.read" { problem = "error.read"; onChange() }
            return false
        }
        if problem != nil { problem = nil; onChange() }
        guard s != lastContent else { return true }
        lastContent = s
        var parts = s.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        var old = lines
        let new = Line.parse(parts), outputs = Set(new.map(\.output))
        lines = new.map { n in   // keep ids stable so an edit in progress survives a reload
            if let i = old.firstIndex(where: { $0.output == n.output }) { return old.remove(at: i) }
            var n = n   // the same task with a new state or new details
            if n.isTask, let i = old.firstIndex(where: { $0.isTask && $0.text == n.text && !outputs.contains($0.output) }) { n.id = old.remove(at: i).id }
            return n
        }
        onChange()
        return true
    }

    private func change(_ body: () -> Void) -> Bool {
        guard reload() else { return false }
        body()
        let s = lines.map(\.output).joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try s.write(to: fileURL, atomically: true, encoding: .utf8)
            lastContent = s
            onChange()
            return true
        } catch {
            lastContent = nil
            reload()
            problem = "error.save"
            onChange()
            return false
        }
    }
    func add(_ text: String) -> Bool {
        change { lines.insert(Line(text: text), at: lines.firstIndex { $0.isTask } ?? lines.count) }
    }
    func rename(_ id: String, _ text: String) { _ = edit(id) { $0.text = text } }
    func setDone(_ id: String, _ done: Bool) { _ = edit(id) { $0.done = done } }
    func setNotes(_ id: String, _ notes: String) -> Bool { edit(id) { $0.notes = notes } }
    private func edit(_ id: String, _ body: (inout Line) -> Void) -> Bool {
        var found = false
        let saved = change { if let i = lines.firstIndex(where: { $0.id.uuidString == id }) { body(&lines[i]); found = true } }
        return saved && found
    }
    func remove(_ id: String) { _ = change { lines.removeAll { $0.id.uuidString == id } } }
}

// MARK: - Store: what the note shows

final class Store: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var problem: String?
    /// Hidden at once, but really deleted only after a few seconds, so that Undo loses nothing.
    @Published private(set) var deleting: Item?
    private(set) var source: Source
    private var deletion: Timer?
    static let undoSeconds = 6.0

    /// Just ticked: stays in its place for a moment, so the tick can be seen and taken back.
    @Published private(set) var ticked: [(id: String, place: Int)] = []
    static let tickedSeconds = 0.8, fadeSeconds = 0.14
    /// Fades at the end of that moment, so that the rows below never move over its text.
    @Published private(set) var leaving: String?

    var open: [Item] {
        var a = left
        for t in ticked { if let i = items.first(where: { $0.id == t.id }), i.id != deleting?.id { a.insert(i, at: min(t.place, a.count)) } }
        return a
    }
    var done: [Item] { items.filter { $0.done && $0.id != deleting?.id && !isTicked($0.id) } }
    /// Really still to do.
    var left: [Item] { items.filter { !$0.done && $0.id != deleting?.id && !isTicked($0.id) } }
    func isTicked(_ id: String) -> Bool { ticked.contains { $0.id == id } }

    init(_ source: Source) { self.source = source; attach() }

    func use(_ new: Source) {
        finishDeletion()
        source.onChange = {}
        source = new
        attach()
    }
    private func attach() {
        source.onChange = { [weak self] in self?.sync() }
        sync()
    }
    private func sync() {
        items = source.items
        problem = source.problem
    }

    func add(_ text: String) -> Bool { source.add(text) }
    func rename(_ id: String, _ text: String) { source.rename(id, text) }
    /// `linger`: a little longer in its place, for the cat to catch it.
    func setDone(_ id: String, _ done: Bool, linger: Double = 0) {
        if done, let place = open.firstIndex(where: { $0.id == id }) {
            ticked.append((id, place))
            // Common modes, so that it also runs while a menu is open.
            let t = Timer(timeInterval: Self.tickedSeconds + linger, repeats: false) { [weak self] _ in
                self?.ticked.removeAll { $0.id == id }
                if self?.leaving == id { self?.leaving = nil }
            }
            RunLoop.main.add(t, forMode: .common)
            let fade = Timer(timeInterval: Self.tickedSeconds + linger - Self.fadeSeconds, repeats: false) { [weak self] _ in if self?.isTicked(id) == true { self?.leaving = id } }
            RunLoop.main.add(fade, forMode: .common)
        } else {
            ticked.removeAll { $0.id == id }
            if leaving == id { leaving = nil }
        }
        source.setDone(id, done)
    }
    func setNotes(_ id: String, _ notes: String) -> Bool { source.setNotes(id, notes) }

    func remove(_ item: Item) {
        finishDeletion()
        deleting = item
        let t = Timer(timeInterval: Self.undoSeconds, repeats: false) { [weak self] _ in self?.finishDeletion() }
        RunLoop.main.add(t, forMode: .common)
        deletion = t
    }
    func undoDeletion() {
        deletion?.invalidate()
        deleting = nil
    }
    func finishDeletion() {
        deletion?.invalidate()
        guard let item = deleting else { return }
        source.remove(item.id)
        deleting = nil
    }
}

// MARK: - UI

/// Secondary text: stronger than the system style, which is too faint over clear glass.
let soft = Color.primary.opacity(0.78)

struct Row: View {
    let line: Item
    let store: Store
    let ui: UIState
    let focus: Focus
    var inFocus: Bool { focus.technique != .off && focus.phase == .work && focus.task == line.id && (!line.done || store.isTicked(line.id)) }
    private var showButtons: Bool { hover && !editing }
    private var canStart: Bool { !done && focus.technique != .off && focus.phase != .rest && !inFocus }
    let mark: String   // changes when the timer's relation to this row does
    @State private var hover = false
    @State private var editing = false
    @State private var draft = ""
    @State private var original = ""
    @State private var overText = false
    @State private var frame = CGRect.zero
    @State private var textFrame = CGRect.zero
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var done: Bool { line.done || store.isTicked(line.id) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button {
                let caught = !done && !editing && ui.crossedOut(textFrame)
                store.setDone(line.id, !done, linger: caught ? CatCompanion.catching : 0)
            } label: {
                ZStack {   // the circle stays and the tick fills it, so the box is never blank
                    Image(systemName: "circle").foregroundStyle(.primary).opacity(done ? 0 : inFocus ? 1 : 0.78)
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        .scaleEffect(done || reduceMotion ? 1 : 0.3).opacity(done ? 1 : 0)
                }
                .font(.system(size: 16))
                .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.4), value: done)
            }
            .accessibilityLabel("\(L(done ? "task.reopen" : "task.complete")): \(line.text)")
            VStack(alignment: .leading, spacing: 1) {
                if editing {
                    TextField("", text: $draft, axis: .vertical)   // wraps like the text it replaces
                        .textFieldStyle(.plain).focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { draft = original; commit() }
                        .onChange(of: focused) { _, f in if !f { commit() } }
                        .accessibilityLabel(L("task.edit"))
                } else {
                    Text(line.text)
                        .textRenderer(Strike(progress: done ? 1 : 0))
                        .foregroundStyle(done ? soft : .primary)
                        .accessibilityValue(done ? L("note.completed") : "")
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { textFrame = $0 }
                }
                if !done, let due = line.dueText {
                    Label(due, systemImage: line.overdue ? "exclamationmark.circle.fill" : "calendar")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11, weight: line.overdue ? .semibold : .regular))
                        .foregroundStyle(line.overdue ? .primary : soft)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .mask {   // the first line fades out under the buttons
                let w: CGFloat = showButtons ? (canStart ? 62 : 40) - (line.notes.isEmpty ? 0 : 18) : 0
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: rightToLeft ? .trailing : .leading, endPoint: rightToLeft ? .leading : .trailing).frame(width: w > 0 ? 18 : 0)
                        Color.clear.frame(width: w)
                    }
                    .frame(height: 19)
                    Rectangle()
                }
                .padding(.horizontal, w > 0 ? 0 : -6).padding(.vertical, -3)
            }
            .background {   // a hint that the text can be clicked; stronger while editing
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                    .opacity(editing ? 1 : overText ? 0.5 : 0)
                    .padding(.horizontal, -5).padding(.vertical, -2)
            }
            .contentShape(Rectangle())
            .pointerStyle(.horizontalText)
            .onHover { overText = $0 }
            .gesture(SpatialTapGesture().onEnded { edit(at: $0.location) }, isEnabled: !editing)
            .accessibilityAction(named: L("task.edit")) { edit(at: nil) }
            if !line.notes.isEmpty { Color.clear.frame(width: 18, height: 1) }   // room for the mark that there are details
        }
        .overlay(alignment: .topTrailing) {   // over the text, so that a short task never wraps because of them
            HStack(spacing: 0) {
                if canStart {
                    sideButton("play.fill", visible: showButtons) { focus.start(line.id) }
                        .allowsHitTesting(showButtons)
                        .accessibilityLabel("\(L("focus.start")): \(line.text)").help(L("focus.start"))
                }
                sideButton("xmark", visible: showButtons) { store.remove(line) }
                    .allowsHitTesting(showButtons)
                    .accessibilityLabel("\(L("task.delete")): \(line.text)")
                    .help(L("task.delete"))
                // Last, so that it doesn't move when the others appear.
                sideButton("text.alignleft", visible: showButtons || !line.notes.isEmpty) { ui.toggleDetails(line.id, frame) }
                    .accessibilityLabel("\(L("task.details")): \(line.text)")
                    .help(L("task.details"))
            }
            .allowsHitTesting(showButtons || !line.notes.isEmpty)
            .offset(x: 4, y: -3)
        }
        .buttonStyle(.plain)
        .font(.system(size: 14, weight: .medium))
        .padding(.vertical, 5)   // the same for every row, so that nothing shifts when the timer moves on
        .anchorPreference(key: FocusedRow.self, value: .bounds) { inFocus ? $0 : nil }
        .opacity(store.leaving == line.id ? 0 : 1)
        .animation(.easeIn(duration: Store.fadeSeconds), value: store.leaving == line.id)
        .contentShape(Rectangle())   // gaps between the text and the button count as the row too
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .animation(.easeOut(duration: 0.12), value: overText)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: done)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
    private func sideButton(_ symbol: String, visible: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(soft.opacity(visible ? 1 : 0))
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())   // the whole square is clickable, not only the thin glyph
        }
    }
    /// Starts editing with the caret where the text was clicked, or at the end.
    private func edit(at point: CGPoint?) {
        ui.commitEdit?()
        ui.makeKey()
        original = line.text
        draft = line.text
        editing = true
        ui.commitEdit = commit
        ui.editingDone = line.done
        DispatchQueue.main.async {
            focused = true
            DispatchQueue.main.async {
                guard editing, let t = ui.fieldEditor() else { return }
                let i = point.map { t.characterIndexForInsertion(at: $0) } ?? (t.string as NSString).length
                t.setSelectedRange(NSRange(location: i, length: 0))
                t.needsDisplay = true   // the field selects all on focus; without this its highlight stays painted
                t.subviews.forEach { $0.needsDisplay = true }
                t.updateInsertionPointStateAndRestartTimer(true)
            }
        }
    }
    private func commit() {
        guard editing else { return }
        editing = false
        ui.commitEdit = nil
        ui.editingDone = false
        let t = oneLine(draft)
        if !t.isEmpty, t != original { store.rename(line.id, t) }
    }
}

/// Where the row the timer works on is: one highlight glides between the rows.
struct FocusedRow: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// Draws the strikethrough like a pen, line by line.
struct Strike: TextRenderer {
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout { ctx.draw(line) }
        guard progress > 0 else { return }
        var left = progress * layout.reduce(0) { $0 + $1.typographicBounds.width }
        for line in layout where left > 0 {
            let b = line.typographicBounds, y = b.origin.y - b.ascent * 0.32
            let back = line.first?.layoutDirection == .rightToLeft, w = min(left, b.width)
            let start = back ? b.origin.x + b.width : b.origin.x
            var pen = Path()
            pen.move(to: CGPoint(x: start, y: y))
            pen.addLine(to: CGPoint(x: start + (back ? -w : w), y: y))
            ctx.stroke(pen, with: .foreground, lineWidth: 1.2)
            left -= b.width
        }
    }
}

/// A task is a single line, also when the pasted text wasn't.
func oneLine(_ s: String) -> String {
    s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
}

final class UIState: ObservableObject {
    @Published var collapsed = false
    @Published var focusRequest = 0
    @Published var editingDone = false   // keeps the completed tasks open under the caret
    var makeKey: () -> Void = {}
    var fieldEditor: () -> NSTextView? = { nil }
    var toggleDetails: (String, CGRect) -> Void = { _, _ in }
    var showFocusMenu: () -> Void = {}
    var hovered: (Bool) -> Void = { _ in }   // the note opens up under the pointer and closes again
    var crossedOut: (CGRect) -> Bool = { _ in false }   // where the text of a task being ticked is; true if the cat jumps for it
    var commitEdit: (() -> Void)?   // set while a task is being edited
    var fit: (CGFloat) -> Void = { _ in }
    @Published var title: String?   // the Reminders list name; nil means "Today"
}

struct NoteView: View {
    @ObservedObject var store: Store
    @ObservedObject var ui: UIState
    @ObservedObject var focus: Focus
    let toggle: () -> Void
    @State private var new = ""
    @State private var hover = false
    @State private var hoverEnd: DispatchWorkItem?
    @State private var rowsHeight: CGFloat = 0
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The field stays out of the way until it's needed, but never leaves an empty note without it.
    private var showField: Bool {
        (hover || typing || !new.isEmpty || store.open.isEmpty) && !(store.problem ?? "").hasPrefix("access")
    }
    /// Completed tasks show up together with the field, and fold away again when the pointer leaves.
    private var showCompleted: Bool { !store.done.isEmpty && (hover || typing || ui.editingDone || NSWorkspace.shared.isVoiceOverEnabled) }
    private var maxRows: CGFloat { (NSScreen.main?.visibleFrame.height ?? 800) * 0.6 }
    private var motion: Animation? { reduceMotion ? nil : .timingCurve(App.curve.0, App.curve.1, App.curve.2, App.curve.3, duration: App.motion) }
    /// Everything whose change moves things around.
    private var layout: [String] {
        store.open.map(\.id) + ["|"] + store.done.map(\.id) + ["\(showDone) \(showCompleted) \(showField) \(ui.collapsed) \(store.deleting != nil) \(hover) \(focus.phase) \(focus.running) \(focus.technique)", focus.task ?? ""]
    }
    @State private var showDone = false
    @AppStorage("language") private var language = "system"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if focus.technique != .off, focus.active || !store.left.isEmpty {
                    FocusHeader(focus: focus, hover: hover, collapsed: ui.collapsed, next: store.left.first, menu: ui.showFocusMenu)
                        .transition(Self.swap)
                } else if store.left.isEmpty, !store.done.isEmpty {
                    Label(L("note.allDone"), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
                    Spacer(minLength: 0)
                } else {
                    Text(ui.collapsed ? store.left.first?.text ?? "" : ui.title ?? L("note.today"))
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(ui.collapsed ? .primary : soft).lineLimit(1)
                    Spacer(minLength: 0)
                }
                if hover || ui.collapsed {
                    Button(action: toggle) {
                        Image(systemName: "chevron.up").rotationEffect(.degrees(ui.collapsed ? 180 : 0))
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(soft).frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L(ui.collapsed ? "menu.expand" : "menu.collapse"))
                    .transition(Self.late)
                }
            }
            .padding(.leading, 18).padding(.trailing, hover || ui.collapsed ? 12 : 18)
            .frame(height: focus.active && focus.technique != .off && !ui.collapsed ? 54 : 42)
            .background {   // during a break the header is lit instead of a task
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.green.opacity(0.3)).padding(6)
                    .opacity(focus.phase == .rest ? 1 : 0)
            }
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())

            if !ui.collapsed {
                if let p = store.problem {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L(p)).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        if p == "access.denied" {
                            Button(L("access.openSettings")) {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 8)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(store.open) { Row(line: $0, store: store, ui: ui, focus: focus, mark: mark($0)).transition(Self.rowChange) }
                        if showCompleted {
                            Button { showDone.toggle() } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "chevron.forward")
                                        .font(.system(size: 11, weight: .bold))
                                        .rotationEffect(.degrees(showDone ? (rightToLeft ? -90 : 90) : 0))
                                        .frame(width: 16)
                                    Text("\(L("note.completed")) · \(store.done.count)")
                                        .contentTransition(reduceMotion ? .identity : .numericText(value: Double(store.done.count)))
                                    Spacer()
                                }
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(soft)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                                .geometryGroup()   // moves as one piece while the number changes
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(L(showDone ? "a11y.expanded" : "a11y.collapsed"))
                            .transition(Self.swap)
                            if showDone { ForEach(store.done) { Row(line: $0, store: store, ui: ui, focus: focus, mark: "").transition(Self.rowChange) } }
                        }
                    }
                    .backgroundPreferenceValue(FocusedRow.self) { row in
                        GeometryReader { g in
                            if let r = row.map({ g[$0] }) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(focus.running ? 0.15 : 0.08))
                                    .frame(width: r.width + 12, height: r.height)
                                    .offset(x: r.minX - 8, y: r.minY)
                                    .transition(.opacity)
                            }
                        }
                    }
                        .padding(.leading, 18).padding(.trailing, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in withAnimation(rowsHeight == 0 ? nil : motion) { rowsHeight = h } }
                }
                .frame(height: min(rowsHeight, maxRows))
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(rowsHeight > maxRows ? .automatic : .never)   // no flash while the height catches up
                if store.deleting != nil {
                    HStack {
                        Text(L("note.deleted")).foregroundStyle(soft)
                        Spacer()
                        Button(L("edit.undo")) { store.undoDeletion() }
                            .buttonStyle(.plain).fontWeight(.semibold)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 18).padding(.top, 8)
                    .transition(.opacity)
                }
                if showField {
                    TextField("", text: $new, prompt: Text(L("note.newTask")).foregroundStyle(soft))
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused($typing)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.quaternary, in: Capsule())
                        .onSubmit {
                            let t = oneLine(new)
                            if !t.isEmpty, store.add(t) { new = "" }
                            typing = true   // ready for the next one
                        }
                        .onExitCommand { new = ""; typing = false }
                        .padding(.horizontal, 12).padding(.top, 8)
                        .transition(Self.swap)
                }
                Color.clear.frame(height: 12)
            }
        }
        .animation(motion, value: layout)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ui.fit($0) }
        .onChange(of: showCompleted) { if !showCompleted { showDone = false } }
        .onChange(of: hover) { ui.hovered(hover) }
        .onChange(of: ui.focusRequest) { hover = true; DispatchQueue.main.async { typing = true; endHover(after: 1) } }
        .foregroundStyle(.primary)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onHover { inside in
            hoverEnd?.cancel()
            if inside { hover = true } else { endHover(after: 0.35) }   // a brief slip off the edge doesn't close it
        }
        .id(language)
        .uiDirection()
        .ignoresSafeArea()
    }

    private func mark(_ i: Item) -> String { "\(focus.technique) \(focus.phase) \(focus.task == i.id ? "\(focus.running)" : "") \(store.isTicked(i.id)) \(store.leaving == i.id)" }
    /// The old one is nearly gone when the new one appears: neither a pile of letters nor an empty header.
    static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.05)),
                                                       removal: .opacity.animation(.easeOut(duration: 0.09)))
    /// Waits until the shrinking digits and the button have made room.
    static let late = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.14)),
                                               removal: .opacity.animation(.easeOut(duration: 0.07)))
    private static let rowChange = AnyTransition.asymmetric(insertion: .opacity.combined(with: .offset(y: -8)),
                                                            removal: .opacity.animation(.easeOut(duration: 0.12)))
    private func endHover(after delay: Double) {
        let w = DispatchWorkItem { hover = false }
        hoverEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
}

// MARK: - Window and app

extension NSGlassEffectView {
    /// Glass that isn't tall takes its shade from what's behind it, whatever the theme, and the text disappears.
    /// There is no public way to turn that off; without this private one the glass just behaves as before.
    func keepShade() {
        if responds(to: NSSelectorFromString("set_adaptiveAppearance:")) { setValue(1, forKey: "_adaptiveAppearance") }
    }
}

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    var clickedOutsideText: () -> Void = {}
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown, let t = firstResponder as? NSTextView,
           !t.bounds.insetBy(dx: -5, dy: -3).contains(t.convert(e.locationInWindow, from: nil)) { clickedOutsideText() }
        super.sendEvent(e)
    }
}
final class Host<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let ui = UIState()
    var store: Store!, titleWatch: Any?
    var details: Details!
    var focus: Focus!
    var cat: CatCompanion!
    var panel: Panel!, item: NSStatusItem!, hotKey: EventHotKeyRef?
    static let motion = 0.34
    /// Starts softly, so that the first frame isn't a jump, but without a delay after the click.
    static let curve = (0.3, 0.15, 0.15, 1.0)
    var top: CGFloat = 0        // where the person put the top edge; the note grows down from it
    var fitting = 0, height: CGFloat = 0
    let glass = NSGlassEffectView()
    var themeObserver: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ n: Notification) {
        store = Store(useFile ? FileSource() : RemindersSource())
        details = Details(store)
        focus = Focus(store)
        ui.showFocusMenu = { [weak self] in self?.showFocusMenu() }
        titleWatch = store.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.sourceChanged() } }
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 330),
                      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        // A titled window with its title bar hidden gets the system's own rounded shape, shadow and
        // key-window outline. A borderless one is outlined as a square when it becomes key.
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true   // ticking a task doesn't take the keyboard from another app
        ui.makeKey = { [weak self] in self?.panel.makeKey() }
        ui.toggleDetails = { [weak self] id, row in
            guard let self else { return }
            ui.commitEdit?()
            details.toggle(id, beside: panel, top: panel.frame.maxY - row.minY)
        }
        ui.fieldEditor = { [weak self] in self?.panel.firstResponder as? NSTextView }
        panel.clickedOutsideText = { [weak self] in self?.ui.commitEdit?() }
        ui.fit = { [weak self] h in self?.fit(h) }
        glass.style = .regular   // the variant Apple recommends for surfaces with a lot of text
        glass.keepShade()
        glass.cornerRadius = 16  // matches the system window corner
        let host = Host(rootView: NoteView(store: store, ui: ui, focus: focus) { [weak self] in self?.toggleCollapsed() })
        host.safeAreaRegions = []
        host.sizingOptions = []   // fit(_:) sets the window size
        glass.contentView = host
        panel.contentView = glass
        if let s = prefs.string(forKey: "frame"), NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRectFromString(s)) }) {
            panel.setFrame(NSRectFromString(s), display: true)
        } else if let v = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: v.maxX - 304, y: v.maxY - 24))
        }
        top = panel.frame.maxY
        panel.delegate = self
        themeObserver = NSApp.observe(\.effectiveAppearance, options: [.initial]) { [weak self] _, _ in self?.applyTheme() }
        panel.orderFrontRegardless()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: "Sticky Note")
        item.menu = NSMenu()
        item.menu?.delegate = self
        registerHotKey()
        installEditMenu()

        cat = CatCompanion(panel, store, focus)
        ui.hovered = { [weak self] over in self?.cat.hover(over) }
        ui.crossedOut = { [weak self] r in self?.cat.crossedOut(y: r.minY + 9, text: r.minX...max(r.minX, r.maxX)) ?? false }   // the middle of the first line
    }

    var useFile: Bool { prefs.string(forKey: "source") == "file" }

    func sourceChanged() {
        let title = (store.source as? RemindersSource)?.calendar?.title
        if ui.title != title { ui.title = title }
        details.refresh()
        offerCopy()
    }

    /// Once, when Reminders is first connected: bring over open tasks written in the file earlier.
    func offerCopy() {
        guard let source = store.source as? RemindersSource, source.problem == nil, let list = source.calendar,
              !prefs.bool(forKey: "copyOffered") else { return }
        prefs.set(true, forKey: "copyOffered")
        let old = FileSource().items.filter { !$0.done }
        guard !old.isEmpty else { return }
        let a = NSAlert()
        a.messageText = L("copy.title")
        a.informativeText = String(format: L("copy.text"), list.title) + "\n\n" + old.prefix(8).map { "• " + $0.text }.joined(separator: "\n") + (old.count > 8 ? "\n…" : "")
        a.addButton(withTitle: L("copy.yes"))
        a.addButton(withTitle: L("copy.no"))
        if show(a) == .alertFirstButtonReturn { for t in old.reversed() where !source.add(t.text) { break } }
    }
    func show(_ a: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        a.window.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)   // above the note itself
        return a.runModal()
    }
    func applicationWillTerminate(_ n: Notification) { ui.commitEdit?(); details.save(); store.finishDeletion() }

    // Without a main menu, copy, paste and undo shortcuts don't reach text fields.
    func installEditMenu() {
        let main = NSMenu(), holder = NSMenuItem(), edit = NSMenu(title: L("edit.title"))
        edit.addItem(withTitle: L("edit.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("edit.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("edit.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("edit.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("edit.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        holder.submenu = edit
        main.addItem(holder)
        NSApp.mainMenu = main
    }

    /// Sizes the window to its content, keeping the top edge still unless the bottom would leave the screen.
    func fit(_ h: CGFloat) {
        guard h > 0, abs(h - height) > 0.5 else { return }
        let first = height == 0
        height = h
        panel.minSize = NSSize(width: 220, height: h)
        panel.maxSize = NSSize(width: 600, height: h)
        var f = panel.frame
        let screen = (panel.screen ?? NSScreen.main)?.visibleFrame ?? f
        f.size.height = h
        f.origin.y = top - h >= screen.minY || top < screen.minY + 38 ? top - h : screen.minY
        fitting += 1
        if first || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(f, display: true)
            finishFit()
        } else {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = Self.motion
                c.timingFunction = CAMediaTimingFunction(controlPoints: Float(Self.curve.0), Float(Self.curve.1), Float(Self.curve.2), Float(Self.curve.3))   // the same curve as the content
                panel.animator().setFrame(f, display: true)
            }, completionHandler: { [weak self] in self?.finishFit() })
        }
    }
    func finishFit() {
        fitting -= 1
        panel.invalidateShadow()
        saveFrame()
    }
    func saveFrame() {
        let f = panel.frame
        prefs.set(NSStringFromRect(NSRect(x: f.minX, y: top - f.height, width: f.width, height: f.height)), forKey: "frame")
    }
    func windowShouldZoom(_ w: NSWindow, toFrame f: NSRect) -> Bool { false }
    func windowDidMove(_ n: Notification) {
        guard fitting == 0 else { return }
        top = panel.frame.maxY
        saveFrame()
    }
    func windowDidEndLiveResize(_ n: Notification) { saveFrame() }
    func windowDidResignKey(_ n: Notification) { panel.makeFirstResponder(nil) }

    @objc func toggleCollapsed() { ui.commitEdit?(); details.close(); ui.collapsed.toggle() }
    @objc func newTask() {
        if !panel.isVisible { toggleVisible() }
        ui.collapsed = false
        panel.makeKey()
        ui.focusRequest += 1
    }

    var theme: String { prefs.string(forKey: "theme") ?? "system" }
    var glassStyle: String { prefs.string(forKey: "glass") ?? "clear" }
    var language: String { prefs.string(forKey: "language") ?? "system" }

    func applyTheme() {
        let dark = theme == "dark" || theme == "system" && NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let tint = glassStyle == "tinted" ? (dark ? NSColor(white: 0.12, alpha: 0.7) : NSColor(white: 1, alpha: 0.7)) : nil
        let look = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.appearance = look
        glass.appearance = look
        details.applyTheme(look, tint: tint)
        glass.contentView?.appearance = look   // glass may otherwise flip its content to suit what's behind it
        glass.tintColor = tint
    }

    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            Unmanaged<App>.fromOpaque(ctx!).takeUnretainedValue().toggleVisible()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: 0x53544B59, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("Hot key registration failed: \(status)") }
    }

    func add(_ title: String, _ action: Selector, to m: NSMenu, symbol: String? = nil, on: Bool = false, value: Any? = nil) -> NSMenuItem {
        let i = m.addItem(withTitle: title, action: action, keyEquivalent: "")
        i.target = self
        i.state = on ? .on : .off
        i.representedObject = value
        i.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return i
    }
    /// The same settings from the menu bar and from the header.
    func fillFocusMenu(_ m: NSMenu) {
        m.addItem(.sectionHeader(title: L("focus.technique")))
        for t in Technique.allCases {
            let i = add(L("technique.\(t)"), #selector(setTechnique), to: m, on: focus.technique == t, value: t.rawValue)
            if t != .off { i.subtitle = L("technique.\(t).about") }
        }
        guard focus.technique == .pomodoro else { if focus.technique == .flowtime { addSound(m) }; return }
        m.addItem(.sectionHeader(title: L("focus.work")))
        for n in [15, 25, 45, 60] { _ = add(String(format: L("focus.minutes"), n), #selector(setWork), to: m, on: focus.workMinutes == n, value: n) }
        m.addItem(.sectionHeader(title: L("focus.rest")))
        for n in [5, 10, 15] { _ = add(String(format: L("focus.minutes"), n), #selector(setRest), to: m, on: focus.restMinutes == n, value: n) }
        addSound(m)
    }
    func addSound(_ m: NSMenu) { m.addItem(.separator()); _ = add(L("focus.sound"), #selector(toggleSound), to: m, on: focus.sound) }
    func showFocusMenu() {
        ui.commitEdit?()
        let m = NSMenu(); fillFocusMenu(m); m.setDirection()
        m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
    @objc func setTechnique(_ i: NSMenuItem) { if let t = (i.representedObject as? String).flatMap(Technique.init) { focus.technique = t } }
    @objc func setWork(_ i: NSMenuItem) { if let n = i.representedObject as? Int { focus.workMinutes = n } }
    @objc func setRest(_ i: NSMenuItem) { if let n = i.representedObject as? Int { focus.restMinutes = n } }
    @objc func toggleSound() { focus.sound.toggle() }
    @objc func setCat(_ i: NSMenuItem) {
        let skin = (i.representedObject as? String).flatMap(CatSkin.init)
        if cat.skin == nil, skin != nil { makeRoomForCat() }
        cat.wear(skin)
    }
    /// A note right under the menu bar moves down a little, so that the cat isn't cut off by the top of the screen.
    func makeRoomForCat() {
        guard let v = panel.screen?.visibleFrame, top > v.maxY - CatCompanion.headroom, height + CatCompanion.headroom < v.height else { return }
        top = v.maxY - CatCompanion.headroom
        var f = panel.frame; f.origin.y = max(v.minY, top - f.height)
        panel.setFrame(f, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        top = panel.frame.maxY
        saveFrame()
    }

    func menuWillOpen(_ menu: NSMenu) { ui.commitEdit?(); details.save() }   // also covers quitting and switching lists
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func submenu(_ title: String) -> NSMenu {
            let i = menu.addItem(withTitle: title, action: nil, keyEquivalent: ""), m = NSMenu(title: title)
            i.submenu = m
            return m
        }
        _ = add(L("note.newTask"), #selector(newTask), to: menu, symbol: "plus")
        menu.addItem(.separator())
        let visible = panel.isVisible
        let show = add(L(visible ? "menu.hide" : "menu.show"), #selector(toggleVisible), to: menu, symbol: visible ? "eye.slash" : "eye")
        show.keyEquivalent = "n"
        show.keyEquivalentModifierMask = [.control, .option]
        _ = add(L(ui.collapsed ? "menu.expand" : "menu.collapse"), #selector(toggleCollapsed), to: menu,
                symbol: ui.collapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
        _ = add(L(useFile ? "menu.openFile" : "menu.openReminders"), #selector(openSource), to: menu, symbol: useFile ? "doc.text" : "list.bullet")
        menu.addItem(.separator())

        let list = submenu(L("menu.list"))
        list.addItem(.sectionHeader(title: L("reminders.name")))
        let current = (store.source as? RemindersSource)?.calendar?.calendarIdentifier
        for c in RemindersSource.lists {
            let i = add(c.title, #selector(setList), to: list, on: c.calendarIdentifier == current, value: c.calendarIdentifier)
            i.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [c.color]).applying(.init(pointSize: 9, weight: .regular)))
        }
        if RemindersSource.lists.isEmpty { _ = add(L("menu.connect"), #selector(setList), to: list) }
        list.addItem(.separator())
        _ = add(L("menu.fileSource"), #selector(setFile), to: list, on: useFile)

        fillFocusMenu(submenu(L("menu.focus")))

        let pet = submenu(L("menu.cat"))
        _ = add(L("cat.off"), #selector(setCat), to: pet, on: cat.skin == nil)
        pet.addItem(.separator())
        for s in CatSkin.allCases {
            let i = add(L("cat.\(s)"), #selector(setCat), to: pet, on: cat.skin == s, value: s.rawValue)
            i.image = NSImage(named: "cat-\(s)")
        }

        let look = submenu(L("menu.appearance"))
        look.addItem(.sectionHeader(title: L("menu.theme")))
        for t in ["system", "light", "dark"] { _ = add(L("theme.\(t)"), #selector(setTheme), to: look, on: theme == t, value: t) }
        look.addItem(.sectionHeader(title: L("menu.glass")))
        for g in ["clear", "tinted"] { _ = add(L("glass.\(g)"), #selector(setGlass), to: look, on: glassStyle == g, value: g) }

        let lang = submenu(L("menu.language"))
        _ = add(L("language.system"), #selector(setLanguage), to: lang, on: language == "system", value: "system")
        lang.addItem(.separator())
        for l in languages { _ = add(l.name, #selector(setLanguage), to: lang, on: language == l.code, value: l.code) }

        _ = add(L("menu.login"), #selector(toggleLogin), to: menu, on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add(L("menu.quit"), #selector(quit), to: menu).keyEquivalent = "q"
        menu.setDirection()
    }
    @objc func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(openSource): return !useFile || FileManager.default.fileExists(atPath: fileURL.path)
        case #selector(toggleCollapsed): return panel.isVisible
        default: return true
        }
    }
    @objc func toggleVisible() { details.close(); panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless(); cat.show() }
    @objc func openSource() {
        let app = useFile ? "com.apple.TextEdit" : "com.apple.reminders"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return }
        if useFile { NSWorkspace.shared.open([fileURL], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration()) }
        else { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) }
    }
    @objc func setList(_ i: NSMenuItem) {
        prefs.set("reminders", forKey: "source")
        if let id = i.representedObject { prefs.set(id, forKey: "remindersList") }
        details.close(); store.use(RemindersSource())
        sourceChanged()
    }
    @objc func setFile() {
        prefs.set("file", forKey: "source")
        details.close(); store.use(FileSource())
        sourceChanged()
    }
    @objc func setTheme(_ i: NSMenuItem) { prefs.set(i.representedObject, forKey: "theme"); applyTheme() }
    @objc func setGlass(_ i: NSMenuItem) { prefs.set(i.representedObject, forKey: "glass"); applyTheme() }
    @objc func setLanguage(_ i: NSMenuItem) { prefs.set(i.representedObject, forKey: "language"); installEditMenu(); details.close(); store.objectWillChange.send() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { _ = show(NSAlert(error: error)) }
    }
    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
