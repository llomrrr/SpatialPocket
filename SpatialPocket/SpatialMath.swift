import Foundation
import CoreGraphics
import simd

// Pure logic only (no UIKit): CI compiles this file together with Tests/main.swift and runs the checks.

/// A window's four projected corners on screen.
struct ScreenQuad {
    var tl: CGPoint
    var tr: CGPoint
    var br: CGPoint
    var bl: CGPoint

    func maxDelta(to o: ScreenQuad) -> CGFloat {
        max(max(hypot(tl.x - o.tl.x, tl.y - o.tl.y), hypot(tr.x - o.tr.x, tr.y - o.tr.y)),
            max(hypot(br.x - o.br.x, br.y - o.br.y), hypot(bl.x - o.bl.x, bl.y - o.bl.y)))
    }

    func moved(by s: CGPoint) -> ScreenQuad {
        func m(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + s.x, y: p.y + s.y) }
        return ScreenQuad(tl: m(tl), tr: m(tr), br: m(br), bl: m(bl))
    }

    fileprivate var corners: [SIMD2<Double>] { [tl, tr, br, bl].map { SIMD2(Double($0.x), Double($0.y)) } }

    fileprivate init(_ c: [SIMD2<Double>]) {
        func p(_ i: Int) -> CGPoint { CGPoint(x: c[i].x, y: c[i].y) }
        self.init(tl: p(0), tr: p(1), br: p(2), bl: p(3))
    }

    init(tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint) {
        self.tl = tl
        self.tr = tr
        self.br = br
        self.bl = bl
    }
}

// MARK: - Hand tremor

/// One-Euro filter over a window's four corners, with one shared strength so the window never warps.
/// The constants were tuned on a simulated 9-11 Hz hand tremor: 8 pt of shake disappears, a fast turn lags about 5 pt.
struct SteadyQuad {
    private static let minCutoff = 0.8, beta = 0.03, speedCutoff = 1.0
    private static let slack = 0.6 // points the filtered window may wander before the shown one follows it, without a jump

    private var value: [SIMD2<Double>] = []
    private var speed: [SIMD2<Double>] = []
    private var shown: [SIMD2<Double>] = []
    private var last: TimeInterval = 0

    mutating func reset() { value = [] }

    mutating func filter(_ quad: ScreenQuad, at now: TimeInterval) -> ScreenQuad {
        let raw = quad.corners
        let dt = now - last
        if value.isEmpty || dt > 0.25 {
            value = raw
            shown = raw
            speed = [SIMD2<Double>](repeating: .zero, count: 4)
            last = now
            return quad
        }
        guard dt > 0.0001 else { return ScreenQuad(shown) }
        last = now

        func alpha(_ cutoff: Double) -> Double { 1 / (1 + 1 / (2 * Double.pi * cutoff * dt)) }
        let a = alpha(Self.speedCutoff)
        var fastest = 0.0
        for i in 0..<4 {
            let d: SIMD2<Double> = (raw[i] - value[i]) / dt
            speed[i] += (d - speed[i]) * a
            fastest = max(fastest, simd_length(speed[i]))
        }
        let k = alpha(Self.minCutoff + Self.beta * fastest)
        var gap = 0.0
        for i in 0..<4 {
            value[i] += (raw[i] - value[i]) * k
            gap = max(gap, simd_length(value[i] - shown[i]))
        }
        if gap > Self.slack {
            let follow = 1 - Self.slack / gap
            for i in 0..<4 { shown[i] += (value[i] - shown[i]) * follow }
        }
        return ScreenQuad(shown)
    }
}

// MARK: - OLED Black room

/// Black mode has no camera or room tracking, so the room is a cylinder around you: windows hang on it and the floor
/// lies under it, both through the same head-angle mapping, so the light stays under its window as you look around.
/// Positions are in metres relative to your head: +x right, +y up, -z is where you faced at the last recenter.
struct BlackRoom {
    static let viewDistance: Float = 1.65
    static let floorY: Float = -0.8 // keeps the far half of a pool in view while you look straight ahead
    private static let gain: CGFloat = 1.15
    private static let horizon: CGFloat = 0.44

    let eye: CGSize
    let headYaw: Float   // right is positive
    let headPitch: Float // up is positive

    /// Screen centre of a window dragged by `offset` points.
    func center(offset: CGPoint) -> CGPoint {
        CGPoint(x: eye.width * 0.5 - CGFloat(headYaw) * eye.width * Self.gain + offset.x,
                y: eye.height * Self.horizon + CGFloat(headPitch) * eye.height * Self.gain + offset.y)
    }

    func position(offset: CGPoint) -> SIMD3<Float> {
        let azimuth = Float(offset.x / (eye.width * Self.gain))
        let elevation = max(-1.2, min(1.2, Float(-offset.y / (eye.height * Self.gain))))
        return SIMD3<Float>(sin(azimuth) * Self.viewDistance, tan(elevation) * Self.viewDistance, -cos(azimuth) * Self.viewDistance)
    }

    func project(_ p: SIMD3<Float>) -> CGPoint {
        let turn = atan2(p.x, -p.z) - headYaw
        let azimuth = CGFloat(atan2(sin(turn), cos(turn)))
        let elevation = CGFloat(atan2(p.y, hypot(p.x, p.z)) - headPitch)
        return CGPoint(x: eye.width * (0.5 + azimuth * Self.gain), y: eye.height * (Self.horizon - elevation * Self.gain))
    }

    /// The same point as your ears meet it: turned by the head's yaw and pitch, then by its roll (right ear down is positive).
    func earPosition(_ p: SIMD3<Float>, roll: Float) -> SIMD3<Float> {
        let x: Float = p.x * cos(headYaw) + p.z * sin(headYaw)
        let z: Float = p.z * cos(headYaw) - p.x * sin(headYaw)
        let y: Float = p.y * cos(headPitch) + z * sin(headPitch)
        let depth: Float = z * cos(headPitch) - p.y * sin(headPitch)
        return SIMD3<Float>(x * cos(roll) - y * sin(roll), y * cos(roll) + x * sin(roll), depth)
    }

    struct Pool {
        let radius: Float
        let strength: Float
        let quad: ScreenQuad
        /// Metres travelled around the room; slides the floor's grain so it stays put while the light moves.
        let travel: Float
    }

    /// Light a window `width` x `height` metres at `center` throws on the floor right under it. nil when it is out of view.
    func pool(under center: SIMD3<Float>, width: Float, height: Float) -> Pool? {
        let gap = max(0, center.y - height * 0.5 - Self.floorY)
        let radius = max(0.3, min(Self.viewDistance - 0.35, 0.35 * width + 0.25 * height + 0.45 * gap))
        let size = max(0.35, min(1.4, 0.4 + 0.5 * width * height))
        let strength = size / (1 + gap * gap)

        let foot = SIMD3<Float>(center.x, Self.floorY, center.z)
        let away = simd_normalize(SIMD3<Float>(center.x, 0, center.z)) * radius
        let right = SIMD3<Float>(-away.z, 0, away.x)
        let azimuth = atan2(center.x, -center.z)
        // Past the side of your head the angles wrap around, and nothing of the pool is on screen anyway.
        let turn = azimuth - headYaw
        guard cos(turn) > 0.2 else { return nil }
        let quad = ScreenQuad(tl: project(foot + away - right), tr: project(foot + away + right),
                              br: project(foot - away + right), bl: project(foot - away - right))
        return Pool(radius: radius, strength: strength, quad: quad, travel: azimuth * Self.viewDistance)
    }
}

// MARK: - Ambilight

enum WindowLight {
    /// Light given off by a picture whose edges average `c`. It takes the picture's hue and only a little of its
    /// brightness: dark pages and letterboxed films would otherwise switch the glow and the floor light off.
    static func from(edges c: SIMD3<Float>) -> SIMD3<Float> {
        let white = SIMD3<Float>(repeating: 1)
        let peak = max(c.x, max(c.y, c.z))
        let hue: SIMD3<Float> = peak > 0.08 ? c / peak : white // nearly black has no hue worth showing
        return (white + (hue - white) * 0.65) * (0.55 + 0.45 * peak)
    }
}

// MARK: - Home grid

enum Honeycomb {
    /// Row lengths 4, 5, 4, 5... for `count` icons; the last row may be short.
    static func rows(_ count: Int) -> [Int] {
        var left = count, rows: [Int] = []
        while left > 0 {
            let n = min(left, rows.count % 2 == 0 ? 4 : 5)
            rows.append(n)
            left -= n
        }
        return rows
    }
}

// MARK: - Shortcuts: what the user typed, and what the site says about itself

enum WebPageInfo {
    /// http(s) only; "https://" is added when missing. nil when it isn't a web address.
    static func url(from text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let c = URLComponents(string: t.contains("://") ? t : "https://" + t),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = c.host, host == "localhost" || (host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix("."))
        else { return nil }
        return c.url
    }

    /// og:title, then <title>.
    static func title(in html: String) -> String? {
        for tag in tags("meta", in: html) {
            let a = attributes(of: tag)
            if (a["property"] ?? a["name"])?.lowercased() == "og:title", let t = clean(a["content"]) { return t }
        }
        return clean(matches("<title[^>]*>([\\s\\S]*?)</title>", in: html).first?[1])
    }

    /// Best first: apple-touch-icons, then plain icons, each largest first. SVG is left out: UIImage can't decode it.
    static func icons(in html: String, base: URL) -> [URL] {
        var touch: [(size: Int, url: URL)] = [], plain: [(size: Int, url: URL)] = []
        for tag in tags("link", in: html) {
            let a = attributes(of: tag)
            let rel = (a["rel"] ?? "").lowercased().split(separator: " ")
            guard let href = a["href"], let url = URL(string: unescape(href), relativeTo: base)?.absoluteURL,
                  url.scheme == "https" || url.scheme == "http",
                  url.pathExtension.lowercased() != "svg", a["type"] != "image/svg+xml" else { continue }
            let size = (a["sizes"] ?? "").lowercased().split(separator: " ")
                .compactMap { $0.split(separator: "x").first.flatMap { Int($0) } }.max() ?? 0
            if rel.contains(where: { $0.hasPrefix("apple-touch-icon") }) { touch.append((size, url)) }
            else if rel.contains("icon") { plain.append((size, url)) }
        }
        return (touch.sorted { $0.size > $1.size } + plain.sorted { $0.size > $1.size }).map { $0.url }
    }

    private static func matches(_ pattern: String, in s: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
    }

    private static func tags(_ name: String, in html: String) -> [String] {
        matches("<\(name)\\b(?:\"[^\"]*\"|'[^']*'|[^'\">])*>", in: html).map { $0[0] }
    }

    private static func attributes(of tag: String) -> [String: String] {
        var out: [String: String] = [:]
        for m in matches("([a-z:-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", in: tag) {
            out[m[1].lowercased()] = m[2] + m[3] + m[4] // only one of the three matched
        }
        return out
    }

    private static func clean(_ s: String?) -> String? {
        guard let s = s else { return nil }
        let t = unescape(s).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return t.isEmpty ? nil : String(t.prefix(40))
    }

    private static func unescape(_ s: String) -> String {
        var t = s
        for m in matches("&#(x?)([0-9a-f]+);", in: s) {
            if let code = UInt32(m[2], radix: m[1].isEmpty ? 10 : 16), let c = Unicode.Scalar(code) {
                t = t.replacingOccurrences(of: m[0], with: String(Character(c)))
            }
        }
        for (name, char) in [("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: name, with: char)
        }
        return t
    }
}
