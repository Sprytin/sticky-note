import Foundation
import simd

// MARK: - The cat: its shape and paint

// The cat is a real solid shape (distance field) painted flat, so any angle and any pose is a smooth drawing.
// Cat space: x forward, y up, z to the cat's right side; 1 unit = 1 pt, about 40 tall.
let catShader = """
#include <metal_stdlib>
using namespace metal;
constant int LEG = 9, TAIL = 25, TN = 14;
float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h*h*h*k/6.0; }
float ell(float3 p, float3 r) { float k0 = length(p/r), k1 = length(p/(r*r)); return k0*(k0 - 1.0)/max(k1, 1e-4); }
float cone(float3 p, float3 a, float3 b, float r1, float r2) {
  float3 ba = b - a; float l2 = max(dot(ba,ba), 1e-4), rr = r1 - r2, a2 = l2 - rr*rr, il2 = 1.0/l2;
  if (a2 <= 0.0) return r1 > r2 ? length(p-a) - r1 : length(p-b) - r2;
  float3 pa = p - a; float y = dot(pa,ba), z = y - l2; float3 q = pa*l2 - ba*y; float x2 = dot(q,q), y2 = y*y*l2, z2 = z*z*l2, k = sign(rr)*rr*rr*x2;
  if (sign(z)*a2*z2 > k) return sqrt(x2 + z2)*il2 - r2;
  if (sign(y)*a2*y2 < k) return sqrt(x2 + y2)*il2 - r1;
  return (sqrt(x2*a2*il2) + y*rr)*il2 - r1; }
float3x3 ry(float a) { float c = cos(a), s = sin(a); return float3x3(float3(c,0,-s), float3(0,1,0), float3(s,0,c)); }
float3x3 rz(float a) { float c = cos(a), s = sin(a); return float3x3(float3(c,s,0), float3(-s,c,0), float3(0,0,1)); }
float3x3 rx(float a) { float c = cos(a), s = sin(a); return float3x3(float3(1,0,0), float3(0,c,s), float3(0,-s,c)); }
struct Cat { constant float4 *u; float3x3 head; };
float3 toHead(float3 p, thread const Cat &c) { return transpose(c.head) * (p - c.u[5].xyz); }
float headShape(float3 q) {
  float d = ell(q - float3(-.6,.6,0), float3(10.4,9.9,12.0));
  d = smin(d, ell(q - float3(.4,-3.0,0), float3(9.8,7.0,13.0)), 4.0);
  return smin(d, ell(q - float3(8.6,-3.2,0), float3(2.9,2.5,3.6)), 3.0); }
float ear(float3 q, float m, float2 e) {
  q.z *= m; q -= float3(-1.4,6.2,6.4); q = transpose(rx(.20 + e.x)) * q; q = transpose(rz(e.y + .06)) * q; q.x /= .74;
  return cone(q, float3(0,-.5,0), float3(0,8.6,.5), 5.0, .95)*.74; }
float legShape(float3 p, thread const Cat &c, int i) {   // a soft tube that ends in a round mitten
  constant float4 *L = c.u + LEG + i*4;
  float d = cone(p, L[0].xyz, L[1].xyz, L[0].w, L[1].w);
  d = smin(d, cone(p, L[1].xyz, L[2].xyz, L[1].w, L[2].w), 2.6);
  float3 q = transpose(rz(L[3].w)) * (p - L[3].xyz); return smin(d, ell(q - float3(.75,.1,0), float3(3.75,2.75,3.3)), 1.0); }
float tailShape(float3 p, thread const Cat &c, thread float &t) {
  float d = 1e3; t = 0;
  for (int i = 0; i < TN-1; i++) { float3 a = c.u[TAIL+i].xyz, b = c.u[TAIL+i+1].xyz, ba = b-a; float h = clamp(dot(p-a,ba)/max(dot(ba,ba),1e-4),0.0,1.0);
    float r = mix(c.u[TAIL+i].w, c.u[TAIL+i+1].w, h), e = length(p-a-ba*h) - r; if (e < d) { d = e; t = (float(i)+h)/float(TN-1); } }
  return d; }
float torso(float3 p, thread const Cat &c) {
  float4 h = c.u[2], s = c.u[3], m = c.u[4]; float d = cone(p, h.xyz, m.xyz, h.w, m.w); d = smin(d, cone(p, m.xyz, s.xyz, m.w, s.w), 4.0);
  float3 n = c.u[5].xyz + c.head * float3(-3.0,-4.5,0); return smin(d, cone(p, s.xyz + float3(0,1,0), n, s.w*.82, 5.2), 3.5); }
float map(float3 p, thread const Cat &c, thread int &id) {
  float t, b = torso(p, c); id = 0;
  float legs = 1e3; for (int i = 0; i < 4; i++) legs = min(legs, legShape(p, c, i)); float d = smin(b, legs, 2.6);
  float w = tailShape(p, c, t); d = smin(d, w, 1.4 + 1.6*(1.0 - smoothstep(0.0,.25,t))); if (w < b && w < legs) id = 1;
  float3 q = toHead(p, c); float hd = headShape(q); if (hd < d) id = 2; d = smin(d, hd, .9);
  float e = min(ear(q, 1.0, c.u[8].xy), ear(q, -1.0, c.u[8].zw)); if (e < d && e < hd) id = 3; d = smin(d, e, .5);
  float n = ell(q - float3(11.35,-1.5,0), float3(.85,.85,1.25)); if (n < d) id = 4; return min(d, n); }
float3 mixc(float3 a, float3 b, float d, float w) { return mix(a, b, 1.0 - smoothstep(-w, w, d)); }
// The coat: see CatSkin.
#define FUR c.u[42].xyz
#define EAR c.u[43].xyz
#define BAND c.u[44].xyz
#define CREAM c.u[45].xyz
#define EYE c.u[46].xyz
#define BROWN c.u[47].xyz
#define PAW c.u[48]
#define TIP c.u[49]
#define PUPIL c.u[50]
#define MASK c.u[51]
#define LID c.u[52].xyz
#define PATCH c.u[53]
#define PATCH2 c.u[54].xyz
#define RIM c.u[55]
#define MUZZLE c.u[56].xyz
float3 coat(float3 p, thread const Cat &c) {   // patches lie on the hips and the back and move with them
  if (PATCH.w == 0.0) return FUR;
  float3 a = p - c.u[2].xyz - float3(1.0,3.0,4.5), b = p - c.u[4].xyz - float3(4.0,5.5,-1.0), d = p - c.u[2].xyz - float3(-1.0,4.0,-5.5);
  float3 col = mixc(FUR, PATCH.xyz, min(length(a/float3(1.0,1.15,1.2)) - 5.4, length(d) - 4.6), .1); return mixc(col, PATCH2, length(b/float3(1.1,.9,1.3)) - 4.6, .1); }
float3 paintHead(float3 q, thread const Cat &c, float w) {
  float3 col = FUR; if (PATCH.w > 0.0) { col = mixc(col, PATCH.xyz, length((q - float3(-1.0,8.0,8.0))/float3(1.3,1.0,1.0)) - 7.2, w); col = mixc(col, PATCH2, length((q - float3(-2.0,8.5,-8.0))/float3(1.3,1.0,1.0)) - 6.4, w); }
  float az = abs(q.z), ang = atan2(az, q.x + 1.0)*57.3, side = q.z < 0.0 ? -1.0 : 1.0;
  float st = max(abs(az - 2.05) - 1.0, 5.4 + .25*max(q.x,0.0) - q.y); st = length(max(float2(abs(az-2.05), 6.2 - q.y), 0.0)) - 1.0; if (q.x > -5.0 && PATCH.w == 0.0) col = mixc(col, BAND, max(st, -(q.x + 4.2)), w);
  float f = 2.6 - 3.9*smoothstep(0.0, 24.0, ang) - 1.4*smoothstep(24.0, 52.0, ang) - 2.3*smoothstep(50.0, 100.0, ang);
  float msk = (q.y - f)*.8; float2 k = float2(q.x + 3.6, q.y + 8.4); float bk = (length(float2(min(k.x,0.0), k.y*.75)) - 3.4); msk = q.x < -3.6 ? max(msk, bk) : msk; col = mixc(col, MUZZLE, msk, w); if (MASK.w > 0.0 && q.x > 0.0) col = mix(col, MASK.xyz, 1.0 - smoothstep(-.34, .16, length(float2(az/8.6, (q.y + 1.6)/7.4)) - 1.0));
  if (q.x > -2.0) {
    float4 E = c.u[7]; float slide = side > 0.0 ? E.w : c.u[6].w; float2 e = float2((ang - 27.0 - slide)*.178, q.y - .15); e.x -= side*c.u[38+1].x; e.y -= c.u[39].y;
    float open = E.x, c1 = clamp(1.0 - open/.35, 0.0, 1.0), s = 1.0 - 2.0*E.y, o1 = mix(.55,-.35,E.y);   // lids close into the arc without a switch
    if (open > .03) { float2 v = e + float2(0, c1*(o1 + s*.62)); float k = 1.4*min(1.0,open); col = mixc(col, mix(EYE, LID, c1), (length(v/float2(1.45 + PUPIL.w*.35, (2.15 + PUPIL.w*.1)*open)) - 1.0)*k, w);
      if (PUPIL.w > 0.0) { col = mixc(col, PUPIL.xyz, (length(v/float2(.95, 1.62*open)) - 1.0)*k, w); col = mixc(col, float3(1), max(length(v - float2(-.35, .7*open)) - .42, c1 - .2), w); } }
    if (c1 > 0.0) { float arc = abs(e.y + c1*(o1 + s*(.62 - .21*e.x*e.x))) - .36*min(1.0, c1*3.0); col = mixc(col, LID, max(arc, abs(e.x) - mix(1.2, 2.15, c1)), w); }
    if (q.x > 4.0) { float y = c.u[7].z; float2 m = float2(az, q.y + 3.05);
      { float2 a = m - float2(1.35,0.0); float r = abs(length(a) - 1.3) - .33; col = mixc(col, BROWN, max(r, a.y - .15), w); col = mixc(col, BROWN, max(abs(az) - .3, abs(q.y + 2.6) - .7), w); }
      if (y > .004) { float gr = min(1.0, y/.12); float2 o = float2(az, q.y + 3.4 + 2.2*y)/(gr*float2(1.3 + 1.7*y, .5 + 2.6*y)); col = mixc(col, float3(.60,.25,.22), (length(o) - 1.0)*1.6*gr, w); float2 g = float2(az, q.y + 4.0 + 3.6*y)/(gr*float2(.9+1.2*y, .3+1.3*y)); col = mixc(col, float3(.95,.56,.53), max((length(g) - 1.0)*1.3,(length(o)-1.0)*1.6), w); } } }
  return col; }
struct V { float4 pos [[position]]; };
vertex V vs(uint i [[vertex_id]]) { float2 p = float2((i<<1)&2, i&2); V o; o.pos = float4(p*2.0-1.0, 0, 1); return o; }
fragment float4 fs(V in [[stage_in]], constant float4 *u [[buffer(0)]]) {
  Cat c; c.u = u; c.head = ry(-u[6].x) * rz(u[6].y) * rx(u[6].z);
  float k = u[0].z; float3x3 view = rx(u[1].z) * rz(u[1].w) * ry(-u[0].w), inv = transpose(view); float3 piv = float3(u[40].x,u[40].y,0);
  float4 sum = 0; const int A = 3;
  for (int sy = 0; sy < A; sy++) for (int sx = 0; sx < A; sx++) {
    float2 q = (in.pos.xy - .5 + (float2(sx,sy)+.5)/float(A) - u[1].xy)/k; float3 ro = inv*(float3(q.x,-q.y,60) - float3(0,piv.y,0)*1.0) + piv, rd = inv*float3(0,0,-1);
    float t = 0, d = 0, near = 1e3; int id = 0; bool hit = false;
    for (int i = 0; i < 90; i++) { d = map(ro + rd*t, c, id); if (d < .02) { hit = true; break; } near = min(near, d); t += d*.82; if (t > 120.0) break; }
    if (!hit) { float a = RIM.w*(1.0 - smoothstep(.45, .8, near)); sum += float4(RIM.xyz*a, a); continue; } float3 p = ro + rd*t; float2 e = float2(.03,0); int z;
    float3 n = normalize(float3(map(p+e.xyy,c,z)-map(p-e.xyy,c,z), map(p+e.yxy,c,z)-map(p-e.yxy,c,z), map(p+e.yyx,c,z)-map(p-e.yyx,c,z)));
    float w = .05, tt; float3 col = FUR; float3 hq = toHead(p,c);
    if (id == 4) col = BROWN; else if (id == 3) col = PATCH.w > 0.0 ? (hq.z > 0.0 ? PATCH.xyz : PATCH2) : EAR; else if (id == 2) col = paintHead(hq, c, w);
    else if (id == 1) { tailShape(p, c, tt); float b = min(abs(tt-.42)-.055, abs(tt-.62)-.055); col = mixc(FUR, BAND, b, .006); col = mixc(col, TIP.xyz, TIP.w - tt, c.u[45].w); }
    else { col = coat(p, c); float3 ch = u[3].xyz; float3 l = p - ch; float bib = length(float2(l.z/4.7, min(l.y + 1.0, 0.0)/6.5)) - 1.0; col = mixc(col, CREAM, max(max(bib*3.0, -(n.x - .12)*6.0), max(ch.x - .5 - p.x, (n.y - .45)*6.0)), .12); float bx = clamp((p.x - u[2].x)/max(ch.x - u[2].x, 1.0), 0.0, 1.0); col = mixc(col, CREAM, max(p.y - mix(u[2].y - .66*u[2].w, ch.y - .66*u[3].w, bx) + .9*max(0.0, abs(ch.y - u[2].y) - 1.5), (n.y - .1)*4.0), .08);
      float best = 1e3; int bi = 0; for (int i = 0; i < 4; i++) { float g = legShape(p,c,i); if (g < best) { best = g; bi = i; } }
      if (best < torso(p,c) + .1) { constant float4 *L = u + LEG + bi*4; float3 up = normalize(normalize(L[1].xyz - L[3].xyz + 1e-4) + float3(0, 1, 0)*.9*(1.0 - u[41][bi])); float3 fp = p - L[3].xyz; col = coat(p, c); col = mixc(col, PAW.xyz, max(dot(fp, up) - PAW.w, length(fp - float3(.4,0,0)) - 2.8 - PAW.w), c.u[54].w);
        float depth = (view*(float3(0,0,L[3].z))).z; col *= mix(float3(1), mix(float3(.955,.895,.84), float3(.88,.89,.92), c.u[42].w), 1.0 - smoothstep(-2.5,-.5,depth)); } }
    float ao = 0; for (int i = 1; i <= 4; i++) { float h = .9*float(i); ao += (h - map(p + n*h, c, z))*(.42/float(i)); } col *= mix(float3(1), mix(float3(.93,.85,.79), float3(.85,.86,.89), c.u[42].w), smoothstep(.3, 1.6, ao));
    sum += float4(col, 1); }
  return sum/float(A*A); }
"""

// MARK: - Poses

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>
func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a)*t }
func clamp01(_ v: Float) -> Float { max(0, min(1, v)) }

/// Everything that describes one pose. All numbers, so poses blend continuously.
struct Pose {
  var hip = V3(-7.4,17.0,0), chest = V3(7.0,17.0,0), mid = V3(0,17.0,0), hipR: Float = 6.6, chestR: Float = 6.6, midR: Float = 6.4
  var head = V3(12.6,28.4,0), headYaw: Float = 0, headPitch: Float = 0, headRoll: Float = 0
  var eye: Float = 1, happy: Float = 0, yawn: Float = 0, earL = SIMD2<Float>(0,0), earR = SIMD2<Float>(0,0), look = SIMD2<Float>(0,0)
  // feet: near hind, near front, far hind, far front; w = paw tilt
  var feet: [V4] = [V4(-9.0,2.6,3.9,0), V4(8.2,2.6,3.7,0), V4(-9.0,2.6,-3.9,0), V4(8.2,2.6,-3.7,0)]
  var crouch: Float = 0   // how far the hind knees fold forward
  var tailUp: Float = 2.45, tailBend: Float = -1.75, tailSide: Float = 0, tailSideBend: Float = 0, tailLen: Float = 25, wag: Float = 0, wagPhase: Float = 0, tailBase = SIMD2<Float>(-5.2,3.2)
  static func mix(_ a: Pose, _ b: Pose, _ t: (Int) -> Float) -> Pose {   // t(0) body, t(1) head, t(2) tail, t(3) hips
    var p = a; let u = t(0), h = t(1), w = t(2), z = t(3)
    p.hip += (b.hip-a.hip)*z; p.chest += (b.chest-a.chest)*u; p.mid += (b.mid-a.mid)*u; p.hipR = mixf(a.hipR,b.hipR,u); p.chestR = mixf(a.chestR,b.chestR,u); p.midR = mixf(a.midR,b.midR,u); p.crouch = mixf(a.crouch,b.crouch,u)
    for i in 0..<4 { p.feet[i] += (b.feet[i]-a.feet[i])*u }
    p.head += (b.head-a.head)*h; p.headYaw = mixf(a.headYaw,b.headYaw,h); p.headPitch = mixf(a.headPitch,b.headPitch,h); p.headRoll = mixf(a.headRoll,b.headRoll,h); p.eye = mixf(a.eye,b.eye,h); p.happy = mixf(a.happy,b.happy,h); p.yawn = mixf(a.yawn,b.yawn,h); p.earL += (b.earL-a.earL)*h; p.earR += (b.earR-a.earR)*h; p.look += (b.look-a.look)*h
    p.tailUp = mixf(a.tailUp,b.tailUp,w); p.tailBend = mixf(a.tailBend,b.tailBend,w); p.tailSide = mixf(a.tailSide,b.tailSide,w); p.tailSideBend = mixf(a.tailSideBend,b.tailSideBend,w); p.tailLen = mixf(a.tailLen,b.tailLen,w); p.tailBase += (b.tailBase-a.tailBase)*w; p.wag = mixf(a.wag,b.wag,w)
    return p }
  func uniforms(size: SIMD2<Float>, scale: Float, origin: SIMD2<Float>, yaw: Float, tilt: Float = 0) -> [V4] {
    var u = [V4](repeating: .zero, count: 42)
    u[0] = V4(size.x,size.y,scale,yaw); u[1] = V4(origin.x,origin.y,0.10,tilt); u[40] = V4(0,tilt == 0 ? 0 : 16,0,0)
    u[2] = V4(hip,hipR); u[3] = V4(chest,chestR*(1 + 0.13*pow(sin(yaw),4))); u[4] = V4(mid,midR); u[5] = V4(head,0)
    // On a pure profile the eye sits further back, as illustrators draw it.
    let total = yaw + headYaw, prof = abs(cos(total)), slide = 17*pow(prof,3)
    u[6] = V4(headYaw,headPitch,headRoll,slide); u[7] = V4(eye,happy,yawn,slide); u[8] = V4(earR.x,earR.y,earL.x,earL.y); u[39] = V4(look.x,look.y,0,0)
    for i in 0..<4 { let hind = i % 2 == 0, f = feet[i]; var foot = V3(f.x,f.y,f.z)   // f.w: 0 = paw flat on the ground, 1 = paw relaxed, in line with the leg
      let out: Float = i < 2 ? 1 : -1, rz = out*(3.1 + 1.4*tanh(max(0, out*f.z - 3.9)/2.5)); let root = hind ? hip + V3(-0.6,-1.6,rz) : chest + V3(0.5,-1.6,rz)
      var leg = foot - root; let far = max(0.01, simd_length(leg)), limit: Float = hind ? 16.4 : 17.6, k: Float = 2   // a leg never stretches: past its length the paw comes along
      let over = far - limit, kept = over > k ? limit : (over < -k ? far : far - (over+k)*(over+k)/(4*k)); leg *= kept/far; foot = root + leg
      let along = atan2(leg.y, leg.x) > 0.6 ? -Float.pi : atan2(leg.y, leg.x), pitch = f.w*along, back = V3(-cos(pitch), -sin(pitch), 0), dir = leg/kept
      let ankle = foot + (V3(0,1,0)*(1-f.w) - dir*f.w)*2.6 + back*0.5*(1-f.w)
      let d = ankle - root, L = simd_length(d), reach: Float = hind ? 11.4 : 11.0, slack = reach*reach - L*L, bend = sqrt((slack + sqrt(slack*slack + 260))/2)*0.46
      let dn = d/max(L,0.001), v = hind ? V3(0.8,0.6,0) : V3(-0.9,0.35,0), perp = v - dn*simd_dot(v,dn), side = perp/sqrt(simd_length_squared(perp) + 0.06)
      let knee = root + d*0.48 + side*bend*(hind ? 0.85 : 0.5), j = 9 + i*4
      u[j] = V4(root, hind ? 4.5 : 3.9); u[j+1] = V4(knee, hind ? 3.55 : 3.25); u[j+2] = V4(ankle, 2.85); u[j+3] = V4(foot,pitch) }
    u[41] = V4(feet[0].w, feet[1].w, feet[2].w, feet[3].w)
    var p = hip + V3(tailBase.x,tailBase.y,0); let n = 14
    for i in 0..<n { let s = Float(i)/Float(n-1); u[25+i] = V4(p.x,max(p.y,3.1),p.z, 2.7 + 0.75*s)
      let a = tailUp + tailBend*s + wag*sin(wagPhase - s*2.4)*s, b = tailSide + tailSideBend*s, st = tailLen/Float(n-1)
      p += V3(cos(a)*cos(b), sin(a), cos(a)*sin(b))*st }
    return u }
}
extension Pose {
  static let stand = Pose()
  static let sit: Pose = { var p = Pose(); p.hip = V3(-6.0,7.6,0); p.hipR = 7.7; p.mid = V3(-1.6,11.2,0); p.midR = 7.0; p.chest = V3(2.6,14.6,0); p.chestR = 6.1; p.head = V3(5.2,28.0,0)
    p.feet = [V4(-1.6,2.6,6.0,0), V4(5.4,2.6,2.9,0), V4(-1.6,2.6,-6.0,0), V4(5.4,2.6,-2.9,0)]; p.crouch = 1; p.tailUp = 3.3; p.tailBend = -2.1; p.tailSide = 0.25; p.tailBase = .init(-5.6,-2.6); return p }()
  static let sleep: Pose = { var p = Pose(); p.hip = V3(-8.0,8.0,0); p.hipR = 8.3; p.mid = V3(-1,8.4,0); p.midR = 8.0; p.chest = V3(5.0,7.4,0.5); p.chestR = 7.0; p.head = V3(11.4,11.6,3.0); p.headYaw = 0.75; p.headPitch = -0.10; p.headRoll = -0.12; p.eye = 0; p.happy = 1
    p.feet = [V4(-4,2.6,6.4,0), V4(12.0,2.6,8.0,0), V4(-4,2.6,-6,0), V4(18.6,2.6,4.6,0)]; p.tailUp = 3.25; p.tailBend = 0; p.tailSide = -0.75; p.tailSideBend = -2.45; p.tailLen = 34; p.tailBase = .init(-6.0,-3.6); p.earR = .init(0.12,0); p.earL = .init(0.12,0); return p }()
  static let bow: Pose = { var p = Pose(); p.hip = V3(-8.4,19.0,0); p.mid = V3(-0.4,12.2,0); p.midR = 6.0; p.chest = V3(6.6,7.6,0); p.chestR = 6.1; p.head = V3(13.2,14.8,0); p.headPitch = 0.34; p.headYaw = 0.35; p.eye = 0; p.happy = 1; p.yawn = 1
    p.feet = [V4(-9.6,2.6,4.1,0), V4(24.5,2.6,4.6,0), V4(-9.6,2.6,-4.1,0), V4(23.0,2.6,-4.6,0)]; p.tailUp = 1.95; p.tailBend = -0.9; p.earL = .init(0.35,0.3); p.earR = .init(0.35,0.3); return p }()
  static let crouched: Pose = { var p = Pose(); p.hip = V3(-8.5,10.6,0); p.mid = V3(-1,9.6,0); p.chest = V3(6,8.4,0); p.head = V3(13,15.6,0); p.headPitch = -0.16; p.eye = 1.1; p.feet[0].x = -7.0; p.feet[2].x = -7.0; p.feet[1].x = 9.5; p.feet[3].x = 9.5; p.tailUp = 2.95; p.tailBend = -0.9; return p }()
  static let fly: Pose = { var p = Pose(); p.hip = V3(-6.9,14.8,0); p.hipR = 6.9; p.mid = V3(0,15.4,0); p.midR = 6.4; p.chest = V3(6.7,15.2,0); p.chestR = 6.6; p.head = V3(13.4,25.2,0); p.headPitch = 0.05
    p.feet = [V4(-15.6,4.0,3.6,1), V4(21.8,13.6,3.6,1), V4(-19.4,7.4,-3.6,1), V4(19.6,9.0,-3.6,1)]; p.tailUp = 2.9; p.tailBend = -0.6; p.earL = .init(0.2,0.35); p.earR = .init(0.2,0.35); return p }()
  static let pin: Pose = { var p = Pose(); p.hip = V3(-7,8.6,0); p.hipR = 7.5; p.mid = V3(-1,9.4,0); p.chest = V3(5,9.6,0); p.head = V3(9.4,21.0,0); p.headPitch = -0.12
    p.feet = [V4(-3.4,2.6,5.6,0), V4(9.5,2.6,3.4,0), V4(-3.4,2.6,-5.6,0), V4(18.6,2.6,-3.2,0)]; p.tailUp = 2.7; p.tailBend = -1.6; return p }()
  static let peek: Pose = { var p = Pose.sleep; p.head = V3(10.6,17.4,2.0); p.headYaw = 0.95; p.headPitch = 0.04; p.headRoll = 0.10; p.eye = 0.62; p.happy = 0; p.earL = .zero; p.earR = .zero; p.chest.y = 8.6; return p }()
  static let sphinx: Pose = { var p = Pose.crouched; p.hip = V3(-8,11.5,0); p.chest = V3(6.5,11.8,0); p.mid = V3(-1,11,0); p.head = V3(12.4,22.6,0); p.headPitch = 0; p.headYaw = 0.3; p.eye = 0.85; p.feet = Pose.stand.feet; p.tailUp = 2.7; p.tailBend = -1.4; return p }()
}

// MARK: - Coats

enum CatSkin: String, CaseIterable {
    case ginger, siamese, tabby, tuxedo, black, white, calico

    /// Colours and markings for the shader, u[42]...u[56].
    var coat: [V4] {
        func c(_ hex: UInt32, _ w: Float = 0) -> V4 { V4(Float(hex >> 16 & 255)/255, Float(hex >> 8 & 255)/255, Float(hex & 255)/255, w) }
        func make(cool: Bool = false, fur: UInt32, ear: UInt32, band: UInt32, light: UInt32, eye: UInt32 = 0x432C22, nose: UInt32, paw: UInt32, cuff: Float = 2.1, cuffEdge: Float = 0.06, tip: UInt32, tipFrom: Float = 0.78, tipEdge: Float = 0.006,
                  pupil: UInt32? = nil, mask: UInt32? = nil, lid: UInt32 = 0x432C22, patches: (UInt32, UInt32)? = nil, rim: UInt32, rimAlpha: Float, muzzle: UInt32) -> [V4] {
            [c(fur, cool ? 1 : 0), c(ear), c(band), c(light, tipEdge), c(eye), c(nose), c(paw, cuff), c(tip, tipFrom), c(pupil ?? 0, pupil == nil ? 0 : 1), c(mask ?? 0, mask == nil ? 0 : 1), c(lid),
             c(patches?.0 ?? 0, patches == nil ? 0 : 1), c(patches?.1 ?? 0, cuffEdge), c(rim, rimAlpha), c(muzzle)]
        }
        switch self {
        case .ginger: return make(fur: 0xF7A75C, ear: 0xF49051, band: 0xDE7134, light: 0xFFEDCF, nose: 0x804F38, paw: 0xFFEDCF, tip: 0xFFEDCF, rim: 0x5A2E14, rimAlpha: 0, muzzle: 0xFFEDCF)
        case .siamese: return make(fur: 0xF3E4CC, ear: 0x5B4034, band: 0xF3E4CC, light: 0xFBF2E2, eye: 0x63B5F2, nose: 0x2E1D18, paw: 0x644739, cuff: 3.6, cuffEdge: 1.1, tip: 0x5B4034, tipFrom: 0.26, tipEdge: 0.17,
                                   pupil: 0x1D1A24, mask: 0x6B4C3E, lid: 0x2A1A15, rim: 0x5B4034, rimAlpha: 0.22, muzzle: 0xF3E4CC)
        case .tabby: return make(cool: true, fur: 0xA9AFB9, ear: 0x8F96A2, band: 0x6C7482, light: 0xF1F2F4, nose: 0x5E4A4C, paw: 0xF1F2F4, tip: 0x6C7482, lid: 0x33303A, rim: 0x2C3038, rimAlpha: 0, muzzle: 0xF1F2F4)
        case .tuxedo: return make(cool: true, fur: 0x3B3C46, ear: 0x32333C, band: 0x3B3C46, light: 0xF7F5F1, eye: 0xF2C94C, nose: 0xB9787A, paw: 0xF7F5F1, tip: 0xF7F5F1, pupil: 0x17171C, lid: 0xD9D6D2, rim: 0xFFFFFF, rimAlpha: 0.40, muzzle: 0xF7F5F1)
        case .black: return make(cool: true, fur: 0x34353F, ear: 0x2B2C35, band: 0x34353F, light: 0x3C3D48, eye: 0xB9D65A, nose: 0xB9B6C4, paw: 0x3C3D48, tip: 0x34353F, pupil: 0x121217, lid: 0xD6D4DE, rim: 0xFFFFFF, rimAlpha: 0.45, muzzle: 0x42434F)
        case .white: return make(cool: true, fur: 0xFBF8F3, ear: 0xF4C9C4, band: 0xFBF8F3, light: 0xFFFFFF, eye: 0x4E7FB8, nose: 0xC07A7A, paw: 0xFFFFFF, tip: 0xFBF8F3, pupil: 0x22242E, lid: 0x6A5650, rim: 0x6A5650, rimAlpha: 0.35, muzzle: 0xFFFFFF)
        case .calico: return make(fur: 0xFCF6EC, ear: 0xF0A05A, band: 0xF0A05A, light: 0xFFFFFF, nose: 0xB3685F, paw: 0xFFFFFF, tip: 0x4A3F42, tipFrom: 0.70, patches: (0xF0A05A, 0x4F4448), rim: 0x6A5650, rimAlpha: 0.25, muzzle: 0xFFFFFF)
        }
    }
}
