import AppKit
import Combine
import SwiftUI

// MARK: - Focus timer: works on one task of the list at a time

enum Technique: String, CaseIterable { case pomodoro, flowtime, off }

/// Changes every second, so only the digits watch it.
final class Clock: ObservableObject { @Published fileprivate(set) var seconds = 0 }

final class Focus: ObservableObject {
    enum Phase: String { case idle, work, rest }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var running = false
    @Published private(set) var task: String?
    @Published private(set) var rounds = 0      // finished since the last long break
    @Published var technique = Technique(rawValue: prefs.string(forKey: "technique") ?? "") ?? .pomodoro {
        didSet { prefs.set(technique.rawValue, forKey: "technique"); if technique != oldValue { stop() } }
    }
    @Published var workMinutes = prefs.object(forKey: "workMinutes") as? Int ?? 25 { didSet { prefs.set(workMinutes, forKey: "workMinutes") } }
    @Published var restMinutes = prefs.object(forKey: "restMinutes") as? Int ?? 5 { didSet { prefs.set(restMinutes, forKey: "restMinutes") } }
    @Published var sound = prefs.object(forKey: "timerSound") as? Bool ?? true { didSet { prefs.set(sound, forKey: "timerSound") } }
    static let roundsToLongRest = 4

    let clock = Clock()
    var now: () -> Date = Date.init
    var play: (String) -> Void = { NSSound(named: $0)?.play() }
    private let store: Store
    private var length: Double?          // nil counts up
    private var before = 0.0             // seconds counted before the last pause
    private var since: Date?
    private var ticker: Timer?, watch: Any?
    private var restoredTask: String?    // ids of file tasks don't survive a relaunch, the text does

    init(_ store: Store) {
        self.store = store
        restore()
        watch = store.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.follow() } }
        follow()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.phase == .work { self?.pause() }   // time asleep isn't work
        }
    }

    private var elapsed: Double { before + (since.map { max(0, now().timeIntervalSince($0)) } ?? 0) }
    var active: Bool { phase != .idle }
    var current: Item? { store.open.first { $0.id == task && $0.id != store.leaving } }

    // MARK: Actions

    /// On another task's row this moves the running timer to that task.
    func start(_ id: String? = nil) {
        if let id { task = id }
        if phase == .work { if !running { resume() }; save(); return }
        follow()
        begin(.work, technique == .flowtime ? nil : Double(workMinutes) * 60)
    }
    func toggle(_ id: String) { if phase == .work, task == id { running ? pause() : resume() } else { start(id) } }
    func pause() { before = elapsed; since = nil; running = false; tick(); save() }
    func resume() { since = now(); running = true; tick(); save() }
    /// Flowtime: rest for a fifth of the time worked.
    func takeBreak() { begin(.rest, max(60, (elapsed / 5 / 60).rounded() * 60)) }
    func stop() { rounds = 0; task = nil; end(); follow() }   // the next start is from the top of the list
    func skipRest() { finishRest(); start() }

    private func end() { phase = .idle; running = false; since = nil; before = 0; length = nil; tick(); save() }
    private func begin(_ p: Phase, _ seconds: Double?) {
        phase = p; length = seconds; before = 0
        resume()
    }
    private func finishRest() {
        if rounds >= Self.roundsToLongRest { rounds = 0 }
        end()
    }

    // MARK: Time

    func tick() {
        if running, let length, elapsed >= length {
            if phase == .work {
                rounds += 1
                if sound { play("Glass") }
                begin(.rest, Double(restMinutes) * 60 * (rounds >= Self.roundsToLongRest ? 3 : 1))
            } else {
                if sound { play("Hero") }
                finishRest()
            }
            return
        }
        let s = length.map { Int(($0 - elapsed).rounded(.up)) } ?? Int(elapsed)
        if clock.seconds != s { clock.seconds = s }
        if running, ticker == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.05
            RunLoop.main.add(t, forMode: .common)   // also while a menu is open
            ticker = t
        } else if !running { ticker?.invalidate(); ticker = nil }
    }

    /// Keeps the timer on a task that still exists: when one is done, on to the next.
    private func follow() {
        guard store.problem == nil else { return }
        if let text = restoredTask, let i = store.left.first(where: { $0.text == text }) { task = i.id; restoredTask = nil }
        guard !store.items.isEmpty else { return }
        restoredTask = nil
        if task == nil || current == nil {
            let next = store.left.first?.id
            if task != next { task = next }
            if next == nil, phase == .work { rounds = 0; end() }
        }
        save()
    }

    // MARK: Survives a relaunch

    private func save() {
        guard active else { prefs.removeObject(forKey: "timer"); return }
        var d: [String: Any] = ["phase": phase.rawValue, "before": before, "rounds": rounds]
        d["length"] = length; d["since"] = since; d["task"] = restoredTask ?? current?.text
        prefs.set(d, forKey: "timer")
    }
    private func restore() {
        guard technique != .off, let d = prefs.dictionary(forKey: "timer"), let p = (d["phase"] as? String).flatMap(Phase.init) else { return }
        length = d["length"] as? Double; before = d["before"] as? Double ?? 0
        since = d["since"] as? Date; rounds = d["rounds"] as? Int ?? 0; restoredTask = d["task"] as? String
        if let length, elapsed >= length { rounds = 0; end(); return }   // ran out while the app was closed
        phase = p
        running = since != nil
        tick()
    }
}

// MARK: - Header

struct Digits: View {
    @ObservedObject var clock: Clock
    var size: CGFloat = 28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let s = max(0, clock.seconds)
        Text("\(Text("\(s / 60)"))\(Text(String(format: ":%02d", s % 60)).foregroundStyle(soft))")
            .font(.system(size: s >= 6000 ? size * 0.82 : size, weight: .semibold, design: .rounded)).monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText())   // rolls when the phase changes; plain seconds aren't animated
            .environment(\.layoutDirection, .leftToRight)   // 24:12 reads the same everywhere
            .fixedSize()
    }
}

struct RoundButton: View {
    let symbol: String, label: String
    var size: CGFloat = 28
    var prominent = false   // filled only when pressing it is what the person is expected to do
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace, options: .speed(1.8)))   // in step with the fill
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(prominent ? Color.white : .primary)
                .frame(width: size, height: size)
                .background(prominent ? Color.accentColor.opacity(over ? 0.85 : 1) : .primary.opacity(over ? 0.24 : 0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(Press())
        .onHover { over = $0 }
        .animation(.easeOut(duration: 0.12), value: over)
        .accessibilityLabel(label).help(label)
    }
}
struct Press: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed ? 0.92 : 1).animation(.spring(duration: 0.2), value: c.isPressed)
    }
}

struct FocusHeader: View {
    @ObservedObject var focus: Focus
    let hover: Bool, collapsed: Bool
    let next: Item?
    let menu: () -> Void
    @State private var overStart = false
    @State private var digitsWidth: CGFloat = 0

    var body: some View {
        if focus.active {
            // The same digits and button in both sizes, so that they move instead of blinking.
            let scale: CGFloat = collapsed ? 15 / 28 : 1
            Digits(clock: focus.clock).opacity(focus.running ? 1 : 0.55)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { digitsWidth = $0 }
                .scaleEffect(scale, anchor: .leading)
                .frame(width: digitsWidth > 0 ? digitsWidth * scale : nil, alignment: .leading)
                .transition(NoteView.swap)
            ZStack(alignment: .leading) {
                if collapsed {
                    Text(focus.phase == .rest ? L("focus.rest") : focus.current?.text ?? "")
                        .font(.system(size: 13, weight: .medium)).lineLimit(1).transition(NoteView.late)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        let state = !focus.running ? "focus.paused" : focus.phase == .rest ? "focus.rest" : "focus.work"
                        Text(L(state)).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(soft).id(state).transition(NoteView.swap)
                        if focus.technique == .pomodoro { dots }
                    }
                    .transition(NoteView.swap)
                }
            }
            .transition(NoteView.swap)
            Spacer(minLength: 0)
            if hover, !collapsed {
                RoundButton(symbol: "stop.fill", label: L("focus.stop"), size: 26) { focus.stop() }.transition(NoteView.swap)
            }
            main.transition(NoteView.swap)
        } else {
            if collapsed, let next {
                Text(next.text).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                RoundButton(symbol: "play.fill", label: L("focus.start"), size: 24) { focus.start() }
            } else {
                Button { focus.start() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").font(.system(size: 10, weight: .bold))
                        Text(L(focus.rounds > 0 ? "focus.continue" : "focus.start")).font(.system(size: 13, weight: .semibold))
                    }
                    .fixedSize()
                    .padding(.horizontal, 11).frame(height: 26)
                    .background(.primary.opacity(overStart ? 0.24 : 0.14), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(Press()).onHover { overStart = $0 }
                .padding(.leading, -6)
                Button(action: menu) {
                    HStack(spacing: 3) {
                        Text(focus.technique == .pomodoro ? String(format: L("focus.minutes"), focus.workMinutes) : L("technique.flowtime"))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).opacity(hover ? 1 : 0)
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(soft).fixedSize().contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(L("menu.focus"))
                Spacer(minLength: 0)
                if focus.rounds > 0, !hover { dots }
            }
        }
    }

    /// The one thing that makes sense now.
    private var main: some View {
        let (symbol, label, action): (String, String, () -> Void) =
            focus.phase == .rest ? ("forward.fill", "focus.skip", focus.skipRest)
            : !focus.running ? ("play.fill", "focus.resume", focus.resume)
            : focus.technique == .flowtime ? ("cup.and.saucer.fill", "focus.takeBreak", focus.takeBreak)
            : ("pause.fill", "focus.pause", focus.pause)
        return RoundButton(symbol: symbol, label: L(label), size: 26, prominent: focus.phase == .work && !focus.running, action: action)
    }
    private var dots: some View {
        HStack(spacing: 4) {
            ForEach(0..<Focus.roundsToLongRest, id: \.self) { i in
                Circle().fill(Color.primary.opacity(i < focus.rounds ? 0.9 : 0.25)).frame(width: 6, height: 6)
                    .overlay { if focus.phase == .work, i == focus.rounds { Circle().strokeBorder(Color.primary.opacity(0.9), lineWidth: 1.2) } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: L("focus.rounds"), focus.rounds, Focus.roundsToLongRest))
        .help(String(format: L("focus.rounds"), focus.rounds, Focus.roundsToLongRest))
    }
}
