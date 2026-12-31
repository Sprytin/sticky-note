import Foundation
import simd

// MARK: - Easing

/// Smooth in position, speed and acceleration, so nothing starts or stops with a jolt.
func ease(_ u: Float) -> Float { let t = clamp01(u); return t*t*t*(t*(t*6 - 15) + 10) }
func bump(_ t: Float, _ a: Float, _ up: Float, _ b: Float, _ down: Float) -> Float { ease((t-a)/up)*(1 - ease((t-b)/down)) }
/// Constant speed in the middle, eased over the share `r` at both ends.
private func glide(_ u: Float, _ r: Float) -> Float {
    let w = clamp01(u), v = 1/(1-r)
    func I(_ s: Float) -> Float { let c = clamp01(s); return c*c*c*c*(c*(c - 3) + 2.5) }
    return w < r ? v*r*I(w/r) : (w > 1-r ? 1 - v*r*I((1-w)/r) : v*(w - r/2))
}

/// Where the cat stands: x along the note's top edge, y down from it, and how it's turned.
struct Root {
    var x: Float, y: Float = 0, yaw: Float, tilt: Float = 0
    func mirrored(_ width: Float) -> Root { Root(x: width - x, y: y, yaw: .pi - yaw, tilt: -tilt) }
}
extension Pose {
    func with(_ f: (inout Pose) -> Void) -> Pose { var p = self; f(&p); return p }
    /// The same pose seen in a mirror that stands across the cat.
    var mirrored: Pose {
        with { p in
            for k in [\Pose.hip, \.chest, \.mid, \.head] { p[keyPath: k].z *= -1 }
            p.feet = [feet[2], feet[3], feet[0], feet[1]].map { V4($0.x, $0.y, -$0.z, $0.w) }
            p.headYaw *= -1; p.headRoll *= -1; p.look.x *= -1
            p.earL = earR; p.earR = earL
            p.tailSide *= -1; p.tailSideBend *= -1
        }
    }
    static let watching = Pose.sit.with { $0.headYaw = -0.55 }
}

// MARK: - One action

/// A walk with a turn: feet are planted at real points of the edge and only then lifted, so they can't slide.
struct Move {
    let t0, n, x0, x1, yaw0, yawW, yaw1: Float
    var turn: Float = 2.5, turnIn: Float = 1.2
    var t1: Float { t0 + (n + 1.4)*0.535 }
    /// Walking `x1 - x0` takes as many cycles as the stride needs, plus the turn.
    init(at t0: Float, from x0: Float, to x1: Float, yaw yaw0: Float, walking yawW: Float, ending yaw1: Float, turn: Float, turnIn: Float = 1.2) {
        self.t0 = t0; self.x0 = x0; self.x1 = x1; self.yaw0 = yaw0; self.yawW = yawW; self.yaw1 = yaw1; self.turn = turn; self.turnIn = turnIn
        n = max(turn + max(0.8, turnIn*0.8), abs(x1 - x0)/18 + turn*0.45 + (turnIn > 1.2 ? turnIn*0.25 : 0))
    }
    func psi(_ t: Float) -> Float { -0.7 + (n + 1.4)*clamp01((t-t0)/(t1-t0)) }
    func root(_ p: Float) -> Root {
        let walk = max(0.001, 1 - turn*0.45/n)   // the walk is over by the time the turn is half way
        return Root(x: x0 + (x1-x0)*glide(clamp01(p/n)/walk, min(0.3, 1/n)),
                    yaw: yaw0 + (yawW-yaw0)*ease(p/turnIn) + (yaw1-yawW)*ease((p - (n - turn))/turn))
    }
}
/// A jump from one surface to another. `y` grows downwards.
struct Jump {
    let t0, t1: Float, from, to: SIMD2<Float>, height, yaw0, yaw1: Float, tuck: Float, reach: Float
    func at(_ t: Float) -> Root {
        let u = clamp01((t-t0)/(t1-t0)), g = glide(u, 0.24), p = from + (to-from)*g
        return Root(x: p.x, y: p.y - 4*height*g*(1-g), yaw: yaw0 + (yaw1-yaw0)*ease(u))
    }
}
struct Key {
    let at, dur: Float, pose: Pose, landing: Bool, slowFeet: Bool
    init(_ a: Float, _ d: Float, _ p: Pose, landing: Bool = false, slowFeet: Bool = false) { at = a; dur = d; pose = p; self.landing = landing; self.slowFeet = slowFeet }
}

/// The spot on the note's edge between actions. Mirrored rests are on the other side, facing the other way.
struct Rest: Equatable { var asleep: Bool, x: Float, mirrored: Bool }

struct CatAction {
    var start: Pose, root: Root
    var keys: [Key] = []
    var move: Move?, down: Jump?, up: Jump?
    var length: Float
    /// How sleepy the cat is before and after, and when that changes.
    var sleepy: (from: Float, to: Float, at: Float) = (0, 0, 0)
    var end: Rest
    var mirrored = false, width: Float = 0
    var blinks: [(at: Float, down: Float, hold: Float)] = []
    var wiggle: Float?

    /// `time` runs on across actions: breathing and the tail don't restart with each one.
    func pose(_ t: Float, _ time: Float, _ life: Life) -> (Pose, Root) {
        var (p, r) = canonical(t, time, life)
        if mirrored { p = p.mirrored; r = r.mirrored(width) }
        return (p, r)
    }

    private func rootAt(_ t: Float) -> Root {
        if let u = up, t >= u.t0 {
            if let m = move, t >= m.t0 { return m.root(m.psi(t)) }
            var r = u.at(t); r.tilt = -0.62*bump(t,u.t0-0.18,0.32,u.t0+0.16,0.34) + 0.18*bump(t,u.t0+0.26,0.26,u.t1-0.12,0.22); return r
        }
        if let d = down {
            var r = d.at(t)
            r.tilt = -0.24*bump(t,d.t0-0.14,0.26,d.t0+0.10,0.28) + 0.58*bump(t,d.t0+0.10,0.34,d.t1-0.06,0.32)
            if let u = up { r.tilt += -0.62*bump(t,u.t0-0.18,0.32,u.t0+0.16,0.34) }
            return r
        }
        if let m = move, t >= m.t0 { return m.root(m.psi(t)) }
        return root
    }

    private func canonical(_ t: Float, _ time: Float, _ life: Life) -> (Pose, Root) {
        var p = start
        let r = rootAt(t)
        for k in keys where t > k.at {
            let air = [down, up].contains { j in j.map { abs(k.at - ($0.t0 - 0.14)) < 0.02 } ?? false }
            let before = p.feet
            p = Pose.mix(p, k.pose) { ch in ease((t - k.at - [0, 0.05, 0.10, k.landing ? 0.07 : 0.02][ch])/(k.dur*[1, 1, 1.35, 1][ch])) }
            if air { continue }
            let begin = move.map { k.at > $0.t0 && k.at < $0.t1 ? $0.t1 : k.at } ?? k.at   // paws wait until the walk has put them down
            for i in 0..<4 {   // one paw after another, lifted while it moves
                let order: Float = [0.0, 0.22, 0.38, 0.5][i], u = (t-begin)/k.dur, d = simd_length(k.pose.feet[i] - before[i])
                let e = k.landing ? ease(u*1.15) : ease((u - order*0.6)/0.62)
                p.feet[i] = before[i] + (k.pose.feet[i]-before[i])*e
                if !k.landing { p.feet[i].y += (k.slowFeet ? 0.3 : 1)*min(2.4, d*0.3)*sin(.pi*e)*sin(.pi*e) }
            }
        }
        if let m = move, t > m.t0, t < m.t1 { step(&p, m, t) }

        let s = sleepy.from + (sleepy.to - sleepy.from)*ease((t - sleepy.at)/1.0), br = sin(2*Float.pi*time/2.5)
        p.mid.y += (0.32*s + 0.10)*br; p.midR += (0.38*s + 0.10)*br; p.chestR += (0.12*s + 0.10)*br; p.hip.y += 0.2*s*br
        p.head.y += (0.30*s + 0.14)*sin(2*Float.pi*time/2.5 - 0.7)
        p.wagPhase = 2*Float.pi*time*0.8; p.wag += 0.10*(1-s)
        if sleepy.from > sleepy.to { p.tailSideBend += 0.55*bump(t,0.05,0.22,0.27,0.4) + 0.4*bump(t,0.6,0.22,0.82,0.45) }   // the tail wakes first

        func shut(_ a: Float, _ d: Float, _ hold: Float) -> Float { bump(t, a, d, a+d+hold, d*1.3) }
        for b in blinks { let v = shut(b.at, b.down, b.hold); p.eye *= 1 - v; if b.hold > 0.2 { p.headRoll += 0.09*v }; if b.hold > 0.2, v > 0.5 { p.happy = 1 } }
        life.apply(&p, time, awake: 1 - s)
        life.notice(&p, r, pointer: mirrored ? width - life.pointer : life.pointer, asleep: s)
        if let w = wiggle { let a = bump(t,w,0.12,w+0.26,0.14), f = sin(2*Float.pi*5.2*(t-w)); p.hip.z += 1.5*a*f; p.tailSideBend += 0.5*a*sin(2*Float.pi*5.2*(t-w) - 1) }
        if let d = down, let u = up { paws(&p, r, d, u, t) }
        return (p, r)
    }

    /// Feet and body of a walking cat.
    private func step(_ p: inout Pose, _ m: Move, _ t: Float) {
        let gait: [Float] = [0, 0.25, 0.5, 0.75], duty: Float = 0.64, walkFeet = Pose.stand.feet
        let ps = m.psi(t), here = m.root(ps), w = bump(t, m.t0+0.1, 0.55, m.t1-0.75, 0.6), c = cos(here.yaw), s = sin(here.yaw)
        func plant(_ i: Int, _ k: Float) -> V3 {
            let q = m.root(k + gait[i]), n = walkFeet[i]
            let f = V3(n.x, 0, n.z*(1 + (i % 2 == 0 ? 0.30 : 0.45)*ease((abs(sin(q.yaw)) - 0.6)/0.35))), a = cos(q.yaw), b = sin(q.yaw)
            return V3(q.x + a*f.x - b*f.z, 0, b*f.x + a*f.z)
        }
        for i in 0..<4 {
            let z = ps - gait[i], k = floor(z + 0.5), rel = z - k, hind = i % 2 == 0
            var g: V3, lift: Float = 0, tip: Float = 0
            if abs(rel) <= duty/2 {
                g = plant(i,k)
                let r = ease((rel - 0.16)/0.16)*min(1, simd_length(plant(i,k+1)-g)/7); tip = 0.18*r; lift = 0.5*r
            } else {
                let from = rel > 0 ? k : k-1, u = (rel > 0 ? rel - duty/2 : rel + 1 - duty/2)/(1-duty)
                let a = plant(i,from), b = plant(i,from+1), e = ease(u)*0.6 + (u*u*(3-2*u))*0.4, amt = min(1, simd_length(b-a)/7)
                g = a + (b-a)*e
                lift = (hind ? 2.3 : 3.3)*amt*pow(sin(.pi*pow(u,0.85)),1.5) + 0.5*amt*(1-ease(u*1.6))
                tip = (hind ? 0.42 : 0.55)*amt*pow(sin(.pi*pow(u,0.7)),2)*(1-u*0.6) + 0.18*amt*(1-ease(u*1.6))
            }
            let X = g.x - here.x
            p.feet[i] = V4(c*X + s*g.z, 2.6 + lift, -s*X + c*g.z, tip)
        }
        let a = ps*2*Float.pi
        p.hip.y += w*(0.85*sin(2*a + 0.4) + 0.2*sin(4*a)); p.chest.y += w*(0.95*sin(2*a - 1.2) + 0.2*sin(4*a - 1.6)); p.mid.y += w*0.3*sin(2*a - 0.4)
        p.hip.z += w*0.8*sin(a); p.chest.z -= w*0.6*sin(a)
        p.head.y += w*0.55*sin(2*a - 2.0); p.head.x += w*0.4*sin(2*a - 0.6); p.headPitch += w*0.028*sin(2*a - 2.4); p.wag += w*0.16
        // The head looks where the cat is about to go, before the body follows.
        let at = m.t0 + (m.n - m.turn + 0.7)/(m.n+1.4)*(m.t1-m.t0), sw = bump(t, at-0.1, 0.5, at+0.6, 0.6), side: Float = m.yaw1 > m.yawW ? 1 : -1
        p.tailSide += 1.15*side*sw; p.tailUp += 0.42*sw; p.headYaw += side*0.42*bump(t, at-0.32, 0.5, at+0.25, 0.7)
    }

    /// Take-off and landing: paws hold real points of the surface, hind paws leave last, front paws land first.
    private func paws(_ p: inout Pose, _ r: Root, _ d: Jump, _ u: Jump, _ t: Float) {
        for j in [d, u] {   // in the air the hind paws tuck in and the front paws come down onto the surface from above
            let tuck = bump(t, j.t0+0.24, 0.18, j.t1-0.08, 0.16), reach = bump(t, j.t1-0.32, 0.12, j.t1-0.18, 0.14)
            for i in [0,2] { p.feet[i].x += 5*tuck; p.feet[i].y += j.tuck*tuck }
            for i in [1,3] { p.feet[i].y += j.reach*reach }
        }
        func hold(_ i: Int, _ q: Pose, _ at: Root, _ w: Float) {
            if w <= 0 { return }
            let f = q.feet[i], X = at.x + cos(at.yaw)*f.x - sin(at.yaw)*f.z, Z = sin(at.yaw)*f.x + cos(at.yaw)*f.z, H = r.y - at.y + f.y
            let sx = X - r.x, sy = H - 16, ux = cos(r.tilt)*sx + sin(r.tilt)*sy, uy = -sin(r.tilt)*sx + cos(r.tilt)*sy + 16
            p.feet[i] += (V4(cos(r.yaw)*ux + sin(r.yaw)*Z, uy, -sin(r.yaw)*ux + cos(r.yaw)*Z, 0) - p.feet[i])*w
        }
        let a = Root(x: d.from.x, y: d.from.y, yaw: d.yaw0), b = Root(x: d.to.x, y: d.to.y, yaw: d.yaw1), c = Root(x: u.to.x, y: u.to.y, yaw: u.yaw1)
        for i in 0..<4 {
            let hind = i % 2 == 0, far: Float = i > 1 ? 0.03 : 0
            hold(i, .crouched, a, ease((t - d.t0 + 0.24)/0.15)*(1 - ease((t - (hind ? d.t0+0.10+far*2 : d.t0-0.10+far))/0.15)))
            hold(i, .pin, b, ease((t - (hind ? d.t1-0.06+far : d.t1-0.20-far))/0.15)*(1 - ease((t-d.t1-0.28)/0.2)))
            hold(i, .crouched, b, ease((t - u.t0 + 0.26)/0.12)*(1 - ease((t - (hind ? u.t0+0.10+far*2 : u.t0-0.12+far))/0.15)))
            hold(i, .crouched, c, ease((t - (hind ? u.t1-0.08+far : u.t1-0.30-far))/0.15)*(1 - ease((t - u.t1 - 0.12)/0.2)))
        }
    }
}

/// Follows its goal without a jolt, also when the goal changes half way.
struct Follow {
    var goal: Float = 0, value: Float = 0
    private var near: Float = 0, speed: Float = 0
    let quick: Float, bounce: Float
    init(_ quick: Float, bounce: Float = 1) { self.quick = quick; self.bounce = bounce }
    var moving: Bool { abs(goal - value) > 0.002*max(1, abs(goal)) || abs(speed) > 0.01*max(1, abs(goal)) }
    mutating func jump(to v: Float) { goal = v; near = v; value = v; speed = 0 }
    mutating func step(_ dt: Float) {
        var left = min(dt, 0.1)
        while left > 0 { let h = min(left, 1/240); left -= h
            near += (goal - near)*(1 - exp(-h*quick*2))
            speed += ((near - value)*quick*quick - 2*bounce*quick*speed)*h; value += speed*h }
    }
}

/// Small signs of life while the cat rests: blinks, an ear, a glance.
struct Life {
    /// How much the cat minds the pointer, where the pointer is, and the push from the note opening or closing.
    var attention: Float = 0, pointer: Float = 0, push: Float = 0
    enum Sign { case blink, slowBlink, ear, glance }
    var sign: Sign?, at: Float = 0
    var length: Float { switch sign { case .blink: 0.35; case .slowBlink: 1.5; case .ear: 0.7; case .glance: 2.6; case nil: 0 } }
    /// The pointer is over the note: the head comes up and follows it, leaning over the edge. A sleeping cat only opens its eyes.
    func notice(_ p: inout Pose, _ r: Root, pointer: Float, asleep: Float) {
        if attention > 0.0005 {
            let a = attention, aside = tanh((r.x - pointer)/95)   // 1: far to the left of the cat
            var q = Pose.mix(p, .peek.with { $0.eye = 0.86; $0.head.y = 18.6; $0.earL.y = -0.10; $0.earR.y = -0.10; $0.tailSideBend = -2.2 }) { _ in asleep }
            q.feet = p.feet
            let facing = Float.pi/2 + aside*0.78 - r.yaw   // so that the face points there whichever way the body lies
            q.headYaw = asleep*max(0.45, min(1.5, facing)) + (1 - asleep)*max(-1.35, min(0.1, facing))
            q.headPitch += (1 - asleep)*(-0.30 + 0.10*abs(aside)) - asleep*0.12
            q.headRoll += 0.10*aside
            q.head += V3(2.4, -1.6, 0)*(1 - asleep); q.chest += V3(1.1, -0.5, 0)*(1 - asleep)
            q.eye *= 1 + 0.10*(1 - asleep); q.earL.y -= 0.12*(1 - asleep); q.earR.y -= 0.12*(1 - asleep)
            q.wag += 0.16*(1 - asleep)
            let eye = p.eye + (q.eye - p.eye)*(1 - pow(1 - clamp01(a), 3))   // the eyes come first, then the head
            p = Pose.mix(p, q) { _ in a }; p.eye = eye
        }
        // The edge moves under its paws: the body gives a little, the head most of all.
        p.hip.y += 0.5*push; p.mid.y += 0.9*push; p.chest.y += 1.0*push; p.head.y += 1.9*push; p.midR -= 0.25*push
        p.tailUp += 0.10*push; p.earL.x -= 0.10*push; p.earR.x -= 0.10*push
    }
    func apply(_ p: inout Pose, _ time: Float, awake: Float) {
        guard let sign else { return }
        let t = time - at
        switch sign {
        case .blink: p.eye *= 1 - awake*bump(t, 0, 0.09, 0.11, 0.12)
        case .slowBlink: let v = awake*bump(t, 0, 0.42, 0.87, 0.55); p.eye *= 1 - v; p.headRoll += 0.09*v; if v > 0.5 { p.happy = 1 }
        case .ear: p.earR.x += 0.42*(bump(t, 0, 0.09, 0.11, 0.16) + 0.7*bump(t, 0.3, 0.09, 0.4, 0.18))
        case .glance: let v = awake*bump(t, 0, 0.7, 1.7, 0.8); p.headYaw += 0.5*v; p.headPitch += 0.05*v; p.earL.y -= 0.1*v
        }
    }
}

// MARK: - The repertoire

private let sitYaw: Float = 2.55, sleepYaw: Float = 0.30
/// All actions are written for a cat that sleeps on the left facing right and sits on the right facing left; the other half is their mirror image.
struct Repertoire {
    let width: Float
    var spot: Float { width/2 + min(90, max(0, width*0.22)) }   // where it sits
    private var far: Float { width - spot }

    private func finish(_ a: CatAction, _ rest: Rest) -> CatAction {
        var a = a; a.mirrored = rest.mirrored; a.width = width
        if rest.mirrored { a.end.x = width - a.end.x; a.end.mirrored.toggle() }
        return a
    }
    private func x(_ rest: Rest) -> Float { rest.mirrored ? width - rest.x : rest.x }
    private func pose(_ rest: Rest) -> (Pose, Root) { rest.asleep ? (.sleep, Root(x: x(rest), yaw: sleepYaw)) : (.watching, Root(x: x(rest), yaw: sitYaw)) }

    func rest(_ r: Rest) -> CatAction {
        let (p, root) = pose(r)
        return finish(CatAction(start: p, root: root, length: .infinity, sleepy: r.asleep ? (1, 1, 0) : (0, 0, 0), end: Rest(asleep: r.asleep, x: x(r), mirrored: false)), r)
    }
    /// Opens the eyes, stretches, walks along the edge and sits down.
    func wake(_ r: Rest) -> CatAction {
        let (p, root) = pose(r), m = Move(at: 3.65, from: root.x, to: max(spot, root.x), yaw: sleepYaw, walking: 0.20, ending: sitYaw, turn: 2.2)
        return finish(CatAction(start: p, root: root, keys: [
            Key(0.25,1.0,.peek), Key(1.15,0.70,.sphinx.with { $0.eye = 0.35 }), Key(1.55,0.88,.bow), Key(2.80,0.84,.stand), Key(m.t1-0.45,1.0,.watching,slowFeet: true)],
            move: m, length: m.t1 + 1.0, sleepy: (1, 0, 0.1), end: Rest(asleep: false, x: m.x1, mirrored: false),
            blinks: [(2.95, 0.12, 0.05), (m.t1-0.4, 0.10, 0.03)]), r)
    }
    /// Walks to the other side and either sits down there or curls up.
    func cross(_ r: Rest, sleep: Bool, stretch: Bool = false) -> CatAction {
        let (p, root) = pose(r), begin: Float = stretch ? 2.75 : 0.75
        let m = Move(at: begin, from: root.x, to: min(far, root.x), yaw: sitYaw, walking: .pi - 0.2, ending: sleep ? sleepYaw : .pi - sitYaw, turn: 2.5)
        var keys = stretch ? [Key(0,0.8,.stand), Key(0.7,0.95,.bow), Key(1.95,0.84,.stand)] : [Key(0,0.8,.stand)]
        keys += sleep ? [Key(m.t1-0.35,0.85,.sphinx.with { $0.eye = 0.5 }), Key(m.t1+0.17,0.95,.peek.with { $0.eye = 0.25 }), Key(m.t1+0.80,1.05,.sleep)]
                      : [Key(m.t1-0.45,1.0,Pose.watching.mirrored,slowFeet: true)]
        return finish(CatAction(start: p, root: root, keys: keys, move: m, length: m.t1 + (sleep ? 2.3 : 1.0), sleepy: (0, sleep ? 1 : 0, m.t1 + 0.25),
                                end: sleep ? Rest(asleep: true, x: m.x1, mirrored: false) : Rest(asleep: false, x: m.x1, mirrored: true)), r)
    }
    /// Down onto the line that crosses out a task, then back up. The line is `y` below the edge, its text spans `text`.
    func pounce(_ r: Rest, y: Float, text: ClosedRange<Float>) -> CatAction {
        let (p, root) = pose(r), lo = r.mirrored ? width - text.upperBound : text.lowerBound, hi = r.mirrored ? width - text.lowerBound : text.upperBound
        // Its front paws come down some 14 points ahead of it.
        let pin = max(48, min(root.x - 28, max(root.x - 105, min(max(root.x - 45, lo + 22), hi + 8)))), back = max(34, pin - 34)
        let deep = max(0.9, min(1.35, (y/72).squareRoot())), d0: Float = 0.38, d1 = d0 + 0.58*deep, u0 = d1 + 1.30, u1 = u0 + 0.64*deep
        let down = Jump(t0: d0, t1: d1, from: .init(root.x, 0), to: .init(pin, y), height: 13, yaw0: sitYaw, yaw1: .pi, tuck: 1.5, reach: 1.5)
        let up = Jump(t0: u0, t1: u1, from: .init(pin, y), to: .init(back, 0), height: 23, yaw0: .pi, yaw1: .pi, tuck: 4.5, reach: 5)
        let m = Move(at: u1 + 0.65, from: back, to: max(30, min(far, back - 6)), yaw: .pi, walking: .pi - 0.2, ending: .pi - sitYaw, turn: 2.5)
        return finish(CatAction(start: p, root: root, keys: [
            Key(0.0,0.34,.crouched.with { $0.headPitch = -0.30; $0.eye = 1.15 }), Key(d0-0.14,0.32,.fly),
            Key(d1-0.22,0.36,.pin.with { $0.chest.y = 7.4; $0.hip.y = 9.8; $0.head.y = 18.2 },landing: true), Key(d1+0.08,0.55,.pin),
            Key(d1+0.26,0.42,Pose.pin.with { $0.eye = 0; $0.happy = 1; $0.headYaw = -0.5; $0.headRoll = 0.10; $0.head.y = 21.8 }),
            Key(u0-0.56,0.40,.crouched.with { $0.headPitch = 0.30; $0.head.y = 17.5 }), Key(u0-0.14,0.34,.fly.with { $0.headPitch = 0.2 }),
            Key(u1-0.24,0.36,.crouched.with { $0.hip.y = 11.8; $0.chest.y = 7.4; $0.head.y = 15.6; $0.headPitch = -0.05 },landing: true), Key(u1+0.12,0.53,.stand),
            Key(m.t1-0.45,1.0,Pose.watching.mirrored,slowFeet: true)],
            move: m, down: down, up: up, length: m.t1 + 1.0, end: Rest(asleep: false, x: m.x1, mirrored: true)), r)
    }
    /// A task is done while the cat sleeps: one happy look, and back to sleep.
    func peek(_ r: Rest) -> CatAction {
        let (p, root) = pose(r)
        return finish(CatAction(start: p, root: root, keys: [Key(0.1,0.7,.peek.with { $0.eye = 0.9 }), Key(1.9,0.9,.sleep)], length: 3.2, sleepy: (1, 1, 0),
                                end: Rest(asleep: true, x: root.x, mirrored: false), blinks: [(1.0, 0.25, 0.3)]), r)
    }
    /// Too far to jump, or a second task in a row: a slow, pleased blink.
    func nod(_ r: Rest) -> CatAction {
        let (p, root) = pose(r)
        return finish(CatAction(start: p, root: root, keys: [Key(0,0.5,.watching.with { $0.headPitch = -0.28; $0.headYaw = -0.2 }), Key(1.5,0.7,.watching)], length: 2.6,
                                end: Rest(asleep: false, x: root.x, mirrored: false), blinks: [(0.55, 0.35, 0.35)]), r)
    }
}
