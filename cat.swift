import AppKit
import Combine
import Metal
import QuartzCore

// MARK: - The cat that lives on the note's top edge. Off until it's picked in the menu.

/// Draws the cat with Metal; the shader is compiled once, away from the main thread.
final class CatPainter {
    let device: MTLDevice, queue: MTLCommandQueue, pipe: MTLRenderPipelineState
    private init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(), let lib = try? d.makeLibrary(source: catShader, options: nil) else { return nil }
        let p = MTLRenderPipelineDescriptor()
        p.vertexFunction = lib.makeFunction(name: "vs"); p.fragmentFunction = lib.makeFunction(name: "fs")
        p.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipe = try? d.makeRenderPipelineState(descriptor: p) else { return nil }
        device = d; queue = q; self.pipe = pipe
    }
    private static let shared = CatPainter()
    static func ready(_ then: @escaping (CatPainter?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { let p = shared; DispatchQueue.main.async { then(p) } }
    }
}

final class CatCompanion {
    /// nil: no cat.
    private(set) var skin: CatSkin? = prefs.string(forKey: "cat").flatMap(CatSkin.init)

    static let above: CGFloat = 72, side: CGFloat = 40, below: CGFloat = 14   // room around the note's edge
    static let catching = 0.9   // how much longer a task stays when the cat jumps for it
    static let headroom: CGFloat = 52   // what a sitting cat needs over the note

    private let store: Store, focus: Focus
    private weak var note: NSWindow?
    private var window: NSPanel?, layer = CAMetalLayer(), painter: CatPainter?, link: CADisplayLink?
    private var watches: Set<AnyCancellable> = [], observers: [NSObjectProtocol] = []

    private var action: CatAction?, rest: Rest?
    private var started = 0.0, nextSign: Float = 3, nextStroll: Float = 150, depth: CGFloat = 0
    private var struck: (y: CGFloat, text: ClosedRange<CGFloat>)?, wantsStretch = false
    private(set) var life = Life()
    private let epoch = CACurrentMediaTime()
    var clock: () -> Double = CACurrentMediaTime
    var reduceMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// The pointer over the note.
    private var over = false, attention = Follow(9), gaze = Follow(12), push = Follow(17, bounce: 0.38), pushed = 0.0, stepped = 0.0
    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    private(set) var frames = 0, jumpCount = 0

    init(_ note: NSWindow, _ store: Store, _ focus: Focus) {
        self.note = note; self.store = store; self.focus = focus
        focus.$phase.removeDuplicates().dropFirst().sink { [weak self] p in if p == .rest { self?.wantsStretch = true }; self?.later() }.store(in: &watches)
        focus.$running.removeDuplicates().dropFirst().sink { [weak self] _ in self?.later() }.store(in: &watches)
        let c = NotificationCenter.default
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] { observers.append(c.addObserver(forName: n, object: note, queue: .main) { [weak self] _ in self?.place() }) }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.settle() })
        show()
    }

    func wear(_ s: CatSkin?) {
        skin = s
        prefs.set(s?.rawValue ?? "off", forKey: "cat")
        show(); update()
    }

    // MARK: Window

    /// Called whenever the note is shown or hidden, too.
    func show() {
        guard skin != nil, let note, note.isVisible else {
            link?.invalidate(); link = nil
            if let w = window { note?.removeChildWindow(w); w.orderOut(nil) }
            if skin == nil { window = nil; action = nil; rest = nil; layer = CAMetalLayer() }
            return
        }
        guard let painter else {
            CatPainter.ready { [weak self] p in if let p, let self, self.painter == nil { self.painter = p; self.show() } }
            return
        }
        if window == nil { makeWindow(note, painter) }
        if window?.parent == nil, let window { place(); note.addChildWindow(window, ordered: .above) }
        settle()
    }
    private func makeWindow(_ note: NSWindow, _ painter: CatPainter) {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true   // clicks go to the note and to whatever is behind the cat
        w.level = note.level; w.collectionBehavior = note.collectionBehavior; w.hidesOnDeactivate = false; w.animationBehavior = .none
        let v = NSView()
        layer.device = painter.device; layer.pixelFormat = .bgra8Unorm; layer.framebufferOnly = true; layer.isOpaque = false
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.contentsGravity = .topLeft; layer.presentsWithTransaction = true
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        v.layer = layer; v.wantsLayer = true
        v.setAccessibilityElement(false)
        w.contentView = v
        window = w
    }
    /// The window hangs from the note's top edge, so it only grows down when the cat jumps.
    private func place() {
        guard let note, let window else { return }
        let n = note.frame, h = Self.above + Self.below + depth
        let f = NSRect(x: n.minX - Self.side, y: n.maxY + Self.above - h, width: n.width + 2*Self.side, height: h)
        if window.frame != f { window.setFrame(f, display: false); if link == nil || link?.isPaused == true { draw() } }
    }

    // MARK: Behaviour

    private var width: Float { Float(note?.frame.width ?? 280) }
    private var still: Bool { reduceMotion() }
    private var awake: Bool { focus.technique != .off && focus.active && focus.running }
    private var now: Float { Float(clock() - epoch) }

    private func later() { DispatchQueue.main.async { [weak self] in self?.update() } }

    func hover(_ inside: Bool) {
        guard over != inside else { return }
        over = inside
        guard skin != nil, !still, link != nil else { return }
        push.goal = (inside ? 1 : -1)*Float(min(1, max(0.15, (clock() - pushed)/2.5))); pushed = clock()   // in and out quickly: hardly a second push
        if !attention.moving, attention.value < 0.01 { gaze.jump(to: pointerX) }
        pace()
    }
    private var pointerX: Float { Float(pointer().x - (note?.frame.minX ?? 0)) }
    private var reacting: Bool { attention.moving || push.moving || push.goal != 0 || (attention.goal > 0 && gaze.moving) }
    private func react() {
        let t = clock(), dt = Float(max(0, t - stepped)); stepped = t
        let before = reacting
        attention.goal = over && action?.length == .infinity ? 1 : 0   // not while it walks or jumps
        if over { let x = pointerX; if abs(x - gaze.goal) > 2 { gaze.goal = x } }
        if push.goal != 0, t - pushed > 0.13 { push.goal = 0 }
        attention.step(dt); gaze.step(dt); push.step(dt)
        life.attention = attention.value; life.pointer = gaze.value; life.push = push.value
        if reacting != before { pace() }
    }

    /// A task has just been crossed out. Points are from the note's top left corner.
    /// Returns whether the cat jumps for it. While it's busy with something, there's no second jump.
    func crossedOut(y: CGFloat, text: ClosedRange<CGFloat>) -> Bool {
        guard skin != nil, !still, action?.length == .infinity else { return false }
        struck = (y, text); update()
        return action?.down != nil
    }

    /// Starts from a resting pose that suits the timer.
    private func settle() {
        guard skin != nil, window?.parent != nil else { return }
        if rest == nil || still {
            let r = Repertoire(width: width), a = still && awake
            rest = Rest(asleep: !a, x: a ? r.spot : width - r.spot, mirrored: false)
            begin(r.rest(rest!))
        }
        if link == nil, let v = window?.contentView {
            let l = v.displayLink(target: self, selector: #selector(tick)); l.add(to: .main, forMode: .common); link = l
        }
        update()
    }
    /// Decides what to do next. Actions are short and always run to the end, so the cat never changes its mind in mid-air.
    private func update() {
        guard skin != nil, link != nil, let r = rest, let note else { return }
        if still {
            if r.asleep == awake { rest = nil; settle(); return }
            link?.isPaused = true; draw(); return
        }
        link?.isPaused = false
        guard action?.length == .infinity else { return }
        let can = Repertoire(width: width)
        if let s = struck {
            struck = nil
            if r.asleep { if !awake { begin(can.peek(r)); return } }
            else if s.y > 24, s.y < 240, s.y < note.frame.height - 8 { depth = s.y + 8; place(); jumpCount += 1; begin(can.pounce(r, y: Float(s.y), text: Float(s.text.lowerBound)...Float(s.text.upperBound))); return }
            else { begin(can.nod(r)); return }
        }
        if awake, r.asleep { wantsStretch = false; begin(can.wake(r)) }
        else if !awake, !r.asleep { begin(can.cross(r, sleep: true)) }
        else if wantsStretch, !r.asleep { wantsStretch = false; begin(can.cross(r, sleep: false, stretch: true)) }
        else if !r.asleep, Float(clock() - started) > nextStroll { begin(can.cross(r, sleep: false)) }
        else { wantsStretch = false }
    }
    private func begin(_ a: CatAction) {
        action = a; started = clock()
        nextStroll = Float.random(in: 120...240)   // almost still while the person works
        pace()
    }
    /// Full speed only while something really moves.
    private func pace() {
        let busy = action?.length != .infinity || reacting || life.sign != nil && rest?.asleep == false, asleep = rest?.asleep ?? true
        link?.preferredFrameRateRange = busy ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60) : asleep ? CAFrameRateRange(minimum: 8, maximum: 12, preferred: 12) : CAFrameRateRange(minimum: 10, maximum: 15, preferred: 15)
    }

    @objc private func tick() {
        guard let a = action else { return }
        guard window?.occlusionState.contains(.visible) == true || a.length != .infinity else { return }   // covered by something or on another display that's off
        if Float(clock() - started) >= a.length {
            rest = a.end
            if depth != 0 { depth = 0; place() }
            begin(Repertoire(width: width).rest(a.end))
            nextSign = now + 2.5
            update()
        }
        react()
        if life.sign != nil, now > life.at + life.length { life.sign = nil; nextSign = now + (rest?.asleep == true ? .random(in: 15...40) : .random(in: 4...9)); pace() }
        if life.sign == nil, now > nextSign, action?.length == .infinity {
            life.sign = rest?.asleep == true ? .ear : (over ? [.blink, .ear] : [.blink, .blink, .blink, .slowBlink, .ear, .glance]).randomElement()!; life.at = now

            pace()
        }
        draw()
    }

    // MARK: Drawing

    private func draw() {
        guard let a = action, let painter, let window, let view = window.contentView, let skin else { return }
        let k = window.backingScaleFactor, size = CGSize(width: view.bounds.width*k, height: view.bounds.height*k)
        guard size.width > 0 else { return }
        if layer.drawableSize != size { layer.drawableSize = size; layer.contentsScale = k }
        guard let d = layer.nextDrawable(), let cb = painter.queue.makeCommandBuffer() else { return }
        let (p, r) = a.pose(a.length == .infinity ? 0 : Float(clock() - started), now, life)
        let s = Float(k), x = (r.x*(a.width > 0 ? width/a.width : 1) + Float(Self.side))*s, y = (r.y + Float(Self.above) + 0.6)*s
        let u = p.uniforms(size: .init(Float(size.width), Float(size.height)), scale: s, origin: .init(x, y), yaw: r.yaw, tilt: r.tilt) + skin.coat
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = d.texture; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        // Only the pixels around the cat are computed.
        let x0 = max(0, Int(x - 50*s)), x1 = min(Int(size.width), Int(x + 50*s)), y0 = max(0, Int(y - 66*s)), y1 = min(Int(size.height), Int(y + 16*s))
        if x1 > x0, y1 > y0 {
            e.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            e.setRenderPipelineState(painter.pipe)
            e.setFragmentBytes(u, length: MemoryLayout<V4>.stride*u.count, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        e.endEncoding()
        cb.commit(); cb.waitUntilScheduled(); d.present()   // together with the window's own changes
        frames += 1
    }
}
