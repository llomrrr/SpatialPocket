// Run by CI: swiftc SpatialPocket/SpatialMath.swift Tests/main.swift -o /tmp/checks && /tmp/checks
import Foundation
import simd

func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok {
        print("::error::Tests/main.swift:\(line) \(what)")
        exit(1)
    }
}

let square = ScreenQuad(tl: .zero, tr: CGPoint(x: 400, y: 0), br: CGPoint(x: 400, y: 200), bl: CGPoint(x: 0, y: 200))

// Hand tremor disappears completely; a head turn is followed closely.
var steady = SteadyQuad()
var previous = square
var moved: CGFloat = 0
for i in 0..<600 {
    let t = Double(i) / 60
    let shake = CGPoint(x: 1.5 * sin(2 * .pi * 9 * t) + 0.9 * sin(2 * .pi * 11.3 * t), y: 1.5 * cos(2 * .pi * 9 * t))
    let out = steady.filter(square.moved(by: shake), at: t + 1)
    if i > 120 { moved = max(moved, out.maxDelta(to: previous)) }
    previous = out
}
check(moved < 0.05, "tremor still moves the window by \(moved) pt a frame")

steady.reset()
var lag: CGFloat = 0
for i in 0..<120 {
    let target = square.moved(by: CGPoint(x: 1000 * Double(i) / 60, y: 0))
    lag = steady.filter(target, at: 100 + Double(i) / 60).maxDelta(to: target)
}
check(lag < 8, "a fast turn lags \(lag) pt")
let far = square.moved(by: CGPoint(x: 5000, y: 0))
steady.reset()
check(steady.filter(far, at: 102).maxDelta(to: far) == 0, "reset must jump straight to the new place")

// Black room: the light sits under its window and follows head turns with it.
let eye = CGSize(width: 932, height: 430)
let ahead = BlackRoom(eye: eye, headYaw: 0, headPitch: 0)
let front = ahead.position(offset: .zero)
check(simd_distance(front, SIMD3<Float>(0, 0, -1.65)) < 0.001, "an undragged window is straight ahead")
if let p = ahead.pool(under: front, width: 1.45, height: 0.82) {
    check(abs((p.quad.tl.x + p.quad.tr.x) / 2 - eye.width / 2) < 1, "pool is not under its window")
    check(p.quad.tl.y > eye.height * 0.5 && p.quad.tl.y < eye.height * 0.9, "far edge must be on screen at rest: \(p.quad.tl.y)")
    check(p.quad.bl.y > eye.height, "near edge should run off the bottom")
} else { check(false, "no pool for a window straight ahead") }

let drag = CGPoint(x: 300, y: -40)
for yaw in [Float(-0.4), 0, 0.5] {
    let room = BlackRoom(eye: eye, headYaw: yaw, headPitch: 0.1)
    let c = room.center(offset: drag), q = room.project(room.position(offset: drag))
    check(hypot(c.x - q.x, c.y - q.y) < 0.5, "3D position and on-screen window disagree at yaw \(yaw)")
}
let high = ahead.pool(under: ahead.position(offset: CGPoint(x: 0, y: -150)), width: 1.45, height: 0.82)!
let low = ahead.pool(under: ahead.position(offset: CGPoint(x: 0, y: 60)), width: 1.45, height: 0.82)!
check(high.radius > low.radius && high.strength < low.strength, "a higher window lights a wider, dimmer pool")
check(BlackRoom(eye: eye, headYaw: .pi, headPitch: 0).pool(under: front, width: 1.45, height: 0.82) == nil, "pool behind you")

// Ears: a window ahead is heard on the left after turning right, above after looking down, and roll tips it.
func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { simd_distance(a, b) < 0.001 }
let quarter = Float.pi / 2
check(near(BlackRoom(eye: eye, headYaw: quarter, headPitch: 0).earPosition(front, roll: 0), SIMD3<Float>(-1.65, 0, 0)), "turn right")
check(near(BlackRoom(eye: eye, headYaw: 0, headPitch: -quarter).earPosition(front, roll: 0), SIMD3<Float>(0, 1.65, 0)), "look down")
check(near(ahead.earPosition(SIMD3<Float>(1, 0, 0), roll: quarter), SIMD3<Float>(0, 1, 0)) ||
      near(ahead.earPosition(SIMD3<Float>(1, 0, 0), roll: quarter), SIMD3<Float>(0, -1, 0)), "roll keeps the distance")
check(ahead.earPosition(SIMD3<Float>(0, 1, 0), roll: 0.5).x < 0, "right ear down: what is overhead moves to the left ear")

let dark = WindowLight.from(edges: .zero), red = WindowLight.from(edges: SIMD3<Float>(0.5, 0.02, 0.02))
check(dark.min() >= 0.5 && dark.max() - dark.min() < 0.001, "a black page must still give neutral light: \(dark)")
check(red.x > 2 * red.y && red.x > 0.7, "a red picture must look red: \(red)")
check(WindowLight.from(edges: SIMD3<Float>(repeating: 1)).min() > 0.99, "a white page is white")

check(Honeycomb.rows(13) == [4, 5, 4] && Honeycomb.rows(10) == [4, 5, 1] && Honeycomb.rows(0) == [], "honeycomb rows")

// Addresses
check(WebPageInfo.url(from: " example.com/a ")?.absoluteString == "https://example.com/a", "https is added")
check(WebPageInfo.url(from: "http://192.168.1.5:8080")?.port == 8080, "explicit http and port are kept")
for bad in ["", "hello", "two words.com", "javascript:alert(1)", "file:///etc/passwd", "javascript://a.com/%0aalert(1)", ".com"] {
    check(WebPageInfo.url(from: bad) == nil, "accepted \(bad)")
}

// Page title and icons
let html = """
<html><head><title>
 Plain   title</title><meta content="Tom &amp; Jerry&#39;s &#x62D;" property='og:title'>
<link rel="icon" href="/small.png" sizes="16x16"><link href=big.png rel="shortcut icon" sizes="32x32 192x192">
<link rel="icon" type="image/svg+xml" href="/v.svg"><link rel="apple-touch-icon" href="https://cdn.x.com/a.png?x=1&amp;y=2">
<link rel="stylesheet" href="/s.css"></head></html>
"""
let base = URL(string: "https://x.com/dir/page")!
check(WebPageInfo.title(in: html) == "Tom & Jerry's ح", "og:title: \(WebPageInfo.title(in: html) ?? "nil")")
check(WebPageInfo.title(in: "<TITLE>Plain \n title</TITLE>") == "Plain title", "falls back to <title>")
check(WebPageInfo.title(in: "<p>nothing</p>") == nil, "no title")
check(WebPageInfo.icons(in: html, base: base).map { $0.absoluteString } ==
      ["https://cdn.x.com/a.png?x=1&y=2", "https://x.com/dir/big.png", "https://x.com/small.png"], "icon order")

print("All checks passed")
