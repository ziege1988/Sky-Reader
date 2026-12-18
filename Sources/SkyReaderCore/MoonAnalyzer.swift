import Foundation

public struct MoonDetection: Sendable {
    public var threshold: Float
    public var brightFraction: Double
    public var moonLevel: Float
    public var mask: [Bool]
}

public struct LimbCircle: Sendable {
    public var cx: Double, cy: Double, r: Double
    public var inliers: Int
    public init(cx: Double, cy: Double, r: Double, inliers: Int) { self.cx = cx; self.cy = cy; self.r = r; self.inliers = inliers }
}

public struct DetectedCrater: Sendable {
    public var x: Double, y: Double, r: Double
    public var strength: Double
    public var shadowFraction: Double
    /// Kleine Halbachse und Lage der großen Achse (randnahe Krater erscheinen als Ellipsen)
    public var minorRadius: Double = 0
    public var angleDeg: Double = 0
    public init(x: Double, y: Double, r: Double, strength: Double, shadowFraction: Double, minorRadius: Double = 0, angleDeg: Double = 0) {
        self.x = x; self.y = y; self.r = r; self.strength = strength; self.shadowFraction = shadowFraction
        self.minorRadius = minorRadius; self.angleDeg = angleDeg
    }
}

public enum MoonAnalyzer {
    public static let moonRadiusKm = 1737.4

    // MARK: Erkennung

    /// Erkennt, ob das Bild (überwiegend) die Mondoberfläche zeigt
    public static func detectMoon(_ img: GrayImage) -> MoonDetection? {
        let n = img.pixels.count
        // Normierung auf 99,8-%-Quantil
        var sample: [Float] = []
        sample.reserveCapacity(n / 9)
        var i = 0
        while i < n { sample.append(img.pixels[i]); i += 9 }
        sample.sort()
        let white = max(sample[Int(Double(sample.count - 1) * 0.998)], 1e-3)
        // Otsu
        var hist = [Double](repeating: 0, count: 256)
        for v in sample { hist[min(255, Int(v / white * 255))] += 1 }
        let total = Double(sample.count)
        var sumAll = 0.0
        for k in 0..<256 { sumAll += Double(k) * hist[k] }
        var wB = 0.0, sumB = 0.0, best = 0.0, thrBin = 0
        for k in 0..<256 {
            wB += hist[k]; if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sumB += Double(k) * hist[k]
            let mB = sumB / wB, mF = (sumAll - sumB) / wF
            let between = wB * wF * (mB - mF) * (mB - mF)
            if between > best { best = between; thrBin = k }
        }
        let thr = Float(thrBin) / 255 * white
        var bright = 0.0, mb = 0.0, md = 0.0, darkN = 0.0
        for v in sample { if v > thr { bright += 1; mb += Double(v) } else { darkN += 1; md += Double(v) } }
        let frac = bright / total
        mb /= max(bright, 1); md /= max(darkN, 1)
        // Kriterien: großflächig hell, klar vom (schwarzen) Himmel getrennt
        let contrast = (mb + 1e-4) / (md + 1e-4)
        guard frac > 0.12, mb > Double(white) * 0.25 else { return nil }
        guard contrast > 4 || md < Double(white) * 0.04 else { return nil }
        // Zusammenhang prüfen: Anteil der hellen Pixel in der größten Komponente (auf verkleinertem Raster)
        let s = img.downsampled(by: 8)
        var m = [Bool](repeating: false, count: s.pixels.count)
        for k in 0..<m.count { m[k] = s.pixels[k] > thr }
        let largest = largestComponent(m, s.width, s.height)
        let brightCount = m.filter { $0 }.count
        guard brightCount > 0, Double(largest) / Double(brightCount) > 0.75 else { return nil }
        // Sterne als Gegenprobe: Deep-Sky-Bilder haben viele kleine helle Komponenten
        // Mondfläche inkl. Schatten in Kratern: geglättetes Bild über halber Schwelle
        let blurred = img.boxBlurred(radius: max(4, min(img.width, img.height) / 60))
        var mask = [Bool](repeating: false, count: n)
        for k in 0..<n { mask[k] = blurred.pixels[k] > thr * 0.5 }
        return MoonDetection(threshold: thr, brightFraction: frac, moonLevel: Float(mb), mask: mask)
    }

    /// Kennzahlen „Mond-Ähnlichkeit“ für Bilder ohne (oder mit wenig) schwarzem Himmel
    public struct MoonLikeness: Sendable {
        public var pointsPerMPx: Double, structure: Double, brightFraction: Double
        public var isMoon: Bool { pointsPerMPx < 600 && brightFraction > 0.35 && structure > 0.15 }
        public var plausibleMoon: Bool { pointsPerMPx < 900 && brightFraction > 0.3 && structure > 0.12 }
    }

    public static func moonLikeness(_ input: GrayImage) -> MoonLikeness {
        let img = input.downsampled(by: max(1, max(input.width, input.height) / 1300))
        let w = img.width, h = img.height
        var sample = stride(from: 0, to: img.pixels.count, by: 5).map { img.pixels[$0] }
        sample.sort()
        let white = max(sample[Int(Double(sample.count - 1) * 0.998)], 1e-3)
        var x = img
        for k in 0..<x.pixels.count { x.pixels[k] /= white }
        let s = x.boxBlurred(radius: 1).boxBlurred(radius: 1)
        let bg = s.boxBlurred(radius: 5)
        var points = 0
        for yy in 4..<(h - 4) { for xx in 4..<(w - 4) {
            let v = s[xx, yy] - bg[xx, yy]
            guard v > 0.12 else { continue }
            var isMax = true
            outer: for dy in -3...3 { for dx in -3...3 where dx != 0 || dy != 0 {
                if s[xx + dx, yy + dy] - bg[xx + dx, yy + dy] > v { isMax = false; break outer }
            } }
            if isMax { points += 1 }
        } }
        let g = gauss(x, sigma: 4)
        var strong = 0, tot = 0, bright = 0
        for yy in stride(from: 1, to: h - 1, by: 2) { for xx in stride(from: 1, to: w - 1, by: 2) {
            let gx = Double(g[xx + 1, yy] - g[xx - 1, yy]) / 2, gy = Double(g[xx, yy + 1] - g[xx, yy - 1]) / 2
            if hypot(gx, gy) > 0.006 { strong += 1 }
            if x[xx, yy] > 0.25 { bright += 1 }
            tot += 1
        } }
        return MoonLikeness(pointsPerMPx: Double(points) / Double(w * h) * 1e6, structure: Double(strong) / Double(max(tot, 1)),
                            brightFraction: Double(bright) / Double(max(tot, 1)))
    }

    /// Mond-Erkennung für Bilder, die (fast) vollständig von der Mondoberfläche ausgefüllt sind
    public static func moonFillingFrame(_ img: GrayImage) -> MoonDetection {
        var sample = stride(from: 0, to: img.pixels.count, by: 7).map { img.pixels[$0] }
        sample.sort()
        let white = max(sample[Int(Double(sample.count - 1) * 0.998)], 1e-3)
        let thr = otsu(img.pixels.map { $0 / white }) * white * 0.5
        var sum = 0.0, n = 0.0
        for v in sample where v > thr { sum += Double(v); n += 1 }
        let blurred = img.boxBlurred(radius: max(4, min(img.width, img.height) / 60))
        let mask = blurred.pixels.map { $0 > thr * 0.5 }
        return MoonDetection(threshold: thr, brightFraction: n / Double(sample.count), moonLevel: Float(sum / max(n, 1)), mask: mask)
    }

    static func largestComponent(_ m: [Bool], _ w: Int, _ h: Int) -> Int {
        var seen = [Bool](repeating: false, count: m.count)
        var best = 0
        for s in 0..<m.count where m[s] && !seen[s] {
            var stack = [s]; seen[s] = true; var c = 0
            while let p = stack.popLast() {
                c += 1
                let x = p % w, y = p / w
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let q = ny * w + nx
                    if m[q] && !seen[q] { seen[q] = true; stack.append(q) }
                }
            }
            best = max(best, c)
        }
        return best
    }

    // MARK: Mondrand

    /// RANSAC-Kreisanpassung an die scharfe Hell-Dunkel-Kante zum schwarzen Himmel
    public static func fitLimb(_ img: GrayImage, det: MoonDetection) -> LimbCircle? { limbCandidates(img, det: det).first }

    /// Randkreis-Kandidaten aus mehreren RANSAC-Durchläufen mit festen Startwerten:
    /// zuerst der Median-Kreis, danach die übrigen (vom Median aus nach außen) – für eine erneute Registrierung,
    /// falls die Zuordnung mit dem Median-Kreis nicht eindeutig gelingt.
    public static func limbCandidates(_ img: GrayImage, det: MoonDetection) -> [LimbCircle] {
        let w = img.width, h = img.height
        let sm = img.boxBlurred(radius: 2)
        // Himmel- und Mondhelligkeit
        var sample = stride(from: 0, to: sm.pixels.count, by: 5).map { sm.pixels[$0] }
        sample.sort()
        let sky = sample[Int(Double(sample.count - 1) * 0.02)]
        var litSum: Float = 0, litN: Float = 0
        for v in sample where v > det.threshold { litSum += v; litN += 1 }
        let lit = litN > 0 ? litSum / litN : det.threshold * 2
        let mThr = sky + 0.25 * (lit - sky), skyThr = sky + 0.22 * (lit - sky)   // Streulicht am Rand zulassen
        var pts: [(Double, Double)] = []
        for y in stride(from: 6, to: h - 6, by: 2) {
            for x in stride(from: 6, to: w - 6, by: 2) {
                let v = sm[x, y]
                guard v > mThr else { continue }
                // Randpixel der Mondfläche?
                guard sm[x + 2, y] <= mThr || sm[x - 2, y] <= mThr || sm[x, y + 2] <= mThr || sm[x, y - 2] <= mThr else { continue }
                // Gradientenrichtung (nach außen = dunkler)
                let gx = Double(sm[x + 1, y] - sm[x - 1, y]), gy = Double(sm[x, y + 1] - sm[x, y - 1])
                let gl = hypot(gx, gy)
                guard gl > 1e-6 else { continue }
                let ux = gx / gl, uy = gy / gl   // zeigt zur helleren Seite (Mond)
                // Übergang zu echtem Himmel (Terminator: weich und ohne schwarzen Himmel dahinter);
                // Abstand mit der Bildgröße skaliert, damit auch weiche Ränder (Seeing, Defokus) erkannt werden
                let off = max(4.0, Double(min(w, h)) / 130)
                let inside = sm.sample(Double(x) + ux * off, Double(y) + uy * off)
                let outside = sm.sample(Double(x) - ux * off, Double(y) - uy * off)
                if inside - outside > 0.35 * (lit - sky) && outside < skyThr { pts.append((Double(x), Double(y))) }
            }
        }
        guard pts.count >= 30 else { return [] }
        let minR = Double(min(w, h)) * 0.15, maxR = Double(max(w, h)) * 25
        let tol = 2.0
        // Ein RANSAC-Durchlauf (2000 Stichproben, Bewertung nach Trefferzahl, algebraischer Fit auf den Inliern)
        func ransac(seed: UInt64) -> (LimbCircle, [(Double, Double)])? {
            var rng = SplitMix64(seed: seed)
            var best: LimbCircle?
            for _ in 0..<2000 {
                let a = pts[Int.random(in: 0..<pts.count, using: &rng)]
                let b = pts[Int.random(in: 0..<pts.count, using: &rng)]
                let c = pts[Int.random(in: 0..<pts.count, using: &rng)]
                guard let circ = circleFrom(a, b, c), circ.r > minR, circ.r < maxR else { continue }
                var n = 0
                for p in pts where abs(hypot(p.0 - circ.cx, p.1 - circ.cy) - circ.r) < tol { n += 1 }
                if best == nil || n > best!.inliers { best = LimbCircle(cx: circ.cx, cy: circ.cy, r: circ.r, inliers: n) }
            }
            guard var b = best, b.inliers >= max(30, pts.count / 10) else { return nil }
            // Die Randpunkte müssen einen langen Bogen bilden (Terminator-Punkte liegen nicht auf einem Kreis)
            let inl = pts.filter { abs(hypot($0.0 - b.cx, $0.1 - b.cy) - b.r) < tol }
            var span = 0.0
            if let f = inl.first {
                let far = inl.max { hypot($0.0 - f.0, $0.1 - f.1) < hypot($1.0 - f.0, $1.1 - f.1) }!
                span = inl.map { hypot($0.0 - far.0, $0.1 - far.1) }.max() ?? 0
            }
            if span < 0.3 * Double(max(w, h)) { return nil }
            if let r = kasaFit(inl) { b = LimbCircle(cx: r.cx, cy: r.cy, r: r.r, inliers: inl.count) }
            return (b, inl)
        }
        // Mehrere Durchläufe mit festen Startwerten, Median-Kreis: reproduzierbar und robust gegen Ausreißer-Durchläufe
        let base = UInt64(pts.count) &* 0x9E3779B97F4A7C15 &+ UInt64(w * 31 + h) &+ (UInt64(ProcessInfo.processInfo.environment["SR_SEED"] ?? "") ?? 0)
        let nRuns = Int(ProcessInfo.processInfo.environment["SR_RUNS"] ?? "") ?? 7
        let runs = (0..<nRuns).compactMap { ransac(seed: base &+ UInt64($0) &* 0xD1B54A32D192ED03) }
        guard runs.count >= (nRuns + 1) / 2 else { return [] }
        let sorted = runs.sorted { $0.0.r < $1.0.r }
        let mid = sorted.count / 2
        // Reihenfolge: Median, dann abwechselnd nach außen; fast gleiche Kreise nur einmal
        var order = [mid]
        for k in 1..<max(1, sorted.count) { if mid - k >= 0 { order.append(mid - k) }; if mid + k < sorted.count { order.append(mid + k) } }
        var out: [LimbCircle] = []
        for i in order {
            let (b, inl) = sorted[i]
            if out.contains(where: { abs($0.r - b.r) < 0.5 && hypot($0.cx - b.cx, $0.cy - b.cy) < 0.5 }) { continue }
            // Mittelpunkt muss auf der hellen Seite liegen
            let mx = inl.map { $0.0 }.reduce(0, +) / Double(inl.count), my = inl.map { $0.1 }.reduce(0, +) / Double(inl.count)
            let dx = b.cx - mx, dy = b.cy - my, l = hypot(dx, dy)
            let probe = (mx + dx / l * 20, my + dy / l * 20)
            if probe.0 >= 0, probe.1 >= 0, probe.0 < Double(w), probe.1 < Double(h), img.sample(probe.0, probe.1) < det.threshold * 0.5 {
                if i == mid { return [] }
                continue
            }
            out.append(b)
        }
        if ProcessInfo.processInfo.environment["SR_DEBUG"] != nil { print("limb pts \(pts.count) candidates \(out.map { Int($0.r) })") }
        return out
    }

    /// Mondlage am Bild selbst nachschärfen: Für alle Katalogkrater ab 15 km wird an der vorhergesagten Stelle gemessen,
    /// ob dort ein Kraterwall liegt (Helligkeitssprung quer zum Rand, randnah als Ellipse). Radius (bei festem Randpunkt)
    /// und Drehung werden so justiert, dass die Summe dieser Wall-Signale maximal wird. Unabhängig von der Kratererkennung.
    public static func refinePoseByRims(_ pose: MoonPose, image input: GrayImage, limb: LimbCircle?) -> (MoonPose, Double, Double) {
        let (img0, f) = input.limited(maxDimension: 1700)
        let k = 1.0 / Double(f)   // Analysebild → verkleinertes Bild
        let im = img0.boxBlurred(radius: 1)
        let w = Double(img0.width), h = Double(img0.height)
        let cat = MoonRegistration.catalog().filter { $0.d >= 15 && abs($0.lon) < 100 }
        let vecs = cat.map { Vec3(ra: $0.lon, dec: $0.lat) }
        // Mit Mondrand: fester Randpunkt (nächster Randpunkt zur Bildmitte) wie in der Registrierung.
        // Ohne Mondrand: Maßstab um die Bildmitte, zusätzlich freie Verschiebung.
        let mx = Double(input.width) / 2, my = Double(input.height) / 2
        let lc = limb ?? LimbCircle(cx: pose.cx, cy: pose.cy, r: pose.radius, inliers: 0)
        let nx0 = mx - lc.cx, ny0 = my - lc.cy, nl = max(hypot(nx0, ny0), 1e-9)
        let ex = lc.cx + nx0 / nl * lc.r, ey = lc.cy + ny0 / nl * lc.r
        func evidence(_ p: MoonPose) -> Double {
            var total = 0.0
            for (i, c) in cat.enumerated() {
                let v = p.cameraVector(vecs[i])   // bereits gespiegelt, wie in project()
                guard v.z > 0.25 else { continue }
                let cx = (p.cx + p.radius * v.x) * k, cy = (p.cy - p.radius * v.y) * k
                let r = c.d / 2 / p.kmPerPixel * k
                guard r >= 4, cx > r + 3, cy > r + 3, cx < w - r - 3, cy < h - r - 3 else { continue }
                // radiale Richtung auf der Scheibe → Verkürzung (Ellipse)
                let rx = v.x, ry = -v.y, rl = hypot(rx, ry)
                let nxr = rl > 1e-6 ? rx / rl : 1, nyr = rl > 1e-6 ? ry / rl : 0
                let tx = -nyr, ty = nxr
                let d = max(1.5, r * 0.08)
                var sum = 0.0, n = 0
                for j in 0..<32 {
                    let a = Double(j) / 32 * 2 * .pi
                    let ca = cos(a), sa = sin(a) * v.z
                    let ux = ca * tx + sa * nxr, uy = ca * ty + sa * nyr
                    let ol = 1 + d / r, il = 1 - d / r
                    let o = im.sample(cx + ux * r * ol, cy + uy * r * ol), ii = im.sample(cx + ux * r * il, cy + uy * r * il)
                    sum += Double(abs(o - ii)); n += 1
                }
                total += sum / Double(n)
            }
            return total
        }
        func rotated(_ p: MoonPose, axis: Int, angleDeg: Double) -> MoonPose {
            let a = deg2rad(angleDeg), c = cos(a), s = sin(a)
            // Drehung im Kamerasystem: R' = Q · R
            let Q: [Double]
            switch axis {
            case 0: Q = [1, 0, 0, 0, c, -s, 0, s, c]
            case 1: Q = [c, 0, s, 0, 1, 0, -s, 0, c]
            default: Q = [c, -s, 0, s, c, 0, 0, 0, 1]
            }
            var out = p
            let R = p.rotation
            var M = [Double](repeating: 0, count: 9)
            for i in 0..<3 { for j in 0..<3 { var t = 0.0; for m in 0..<3 { t += Q[i * 3 + m] * R[m * 3 + j] }; M[i * 3 + j] = t } }
            out.rotation = M
            return out
        }
        func withRadius(_ p: MoonPose, _ R: Double) -> MoonPose {
            var o = p
            if limb != nil { o.cx = ex - nx0 / nl * R; o.cy = ey - ny0 / nl * R }
            else { let s = R / p.radius; o.cx = mx + (p.cx - mx) * s; o.cy = my + (p.cy - my) * s }
            o.radius = R
            return o
        }
        func shifted(_ p: MoonPose, _ dx: Double, _ dy: Double) -> MoonPose { var o = p; o.cx += dx; o.cy += dy; return o }
        let start = evidence(pose)
        var best = pose, bestE = start
        for (rStep, aStep) in [(0.02, 1.0), (0.01, 0.5), (0.005, 0.25), (0.0025, 0.12)] {
            var improved = true, guardN = 0
            while improved && guardN < 12 {
                improved = false; guardN += 1
                var cands: [MoonPose] = [withRadius(best, best.radius * (1 + rStep)), withRadius(best, best.radius * (1 - rStep))]
                if limb == nil {
                    // Verschiebung in Originalpixeln, gekoppelt an den Drehschritt (gleiche Größenordnung auf der Scheibe)
                    let t = max(1, best.radius * deg2rad(aStep))
                    cands += [shifted(best, t, 0), shifted(best, -t, 0), shifted(best, 0, t), shifted(best, 0, -t)]
                }
                for ax in 0..<3 { cands.append(rotated(best, axis: ax, angleDeg: aStep)); cands.append(rotated(best, axis: ax, angleDeg: -aStep)) }
                for c in cands {
                    let e = evidence(c)
                    if e > bestE * 1.0005 { bestE = e; best = c; improved = true }
                }
            }
        }
        return (best, start, bestE)
    }

    static func circleFrom(_ a: (Double, Double), _ b: (Double, Double), _ c: (Double, Double)) -> (cx: Double, cy: Double, r: Double)? {
        let d = 2 * (a.0 * (b.1 - c.1) + b.0 * (c.1 - a.1) + c.0 * (a.1 - b.1))
        if abs(d) < 1e-9 { return nil }
        let a2 = a.0 * a.0 + a.1 * a.1, b2 = b.0 * b.0 + b.1 * b.1, c2 = c.0 * c.0 + c.1 * c.1
        let ux = (a2 * (b.1 - c.1) + b2 * (c.1 - a.1) + c2 * (a.1 - b.1)) / d
        let uy = (a2 * (c.0 - b.0) + b2 * (a.0 - c.0) + c2 * (b.0 - a.0)) / d
        return (ux, uy, hypot(a.0 - ux, a.1 - uy))
    }

    static func kasaFit(_ p: [(Double, Double)]) -> (cx: Double, cy: Double, r: Double)? {
        guard p.count >= 3 else { return nil }
        let rows = p.map { [$0.0, $0.1, 1.0] }
        let y = p.map { $0.0 * $0.0 + $0.1 * $0.1 }
        guard let s = leastSquares(rows: rows, y: y) else { return nil }
        let cx = s[0] / 2, cy = s[1] / 2
        let r2 = s[2] + cx * cx + cy * cy
        return r2 > 0 ? (cx, cy, r2.squareRoot()) : nil
    }

    // MARK: Krater

    // MARK: Krater (Schatten-/Licht-Regionen)

    /// Momentensummen einer zusammenhängenden Region
    struct Region {
        var n = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0, sL = 0.0
        var sxz = 0.0, syz = 0.0, sz = 0.0
        mutating func add(_ x: Double, _ y: Double, _ l: Double) {
            n += 1; sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y; sL += l
            let z = x * x + y * y; sxz += x * z; syz += y * z; sz += z
        }
        static func + (a: Region, b: Region) -> Region {
            var r = a
            r.n += b.n; r.sx += b.sx; r.sy += b.sy; r.sxx += b.sxx; r.syy += b.syy; r.sxy += b.sxy; r.sL += b.sL
            r.sxz += b.sxz; r.syz += b.syz; r.sz += b.sz
            return r
        }
        var cx: Double { sx / n }
        var cy: Double { sy / n }
        var meanL: Double { sL / n }
        /// Ellipse gleicher Momente: Halbachsen A ≥ B, Winkel der großen Achse
        var ellipse: (A: Double, B: Double, angle: Double) {
            let vxx = sxx / n - cx * cx, vyy = syy / n - cy * cy, vxy = sxy / n - cx * cy
            let tr = vxx + vyy, det = vxx * vyy - vxy * vxy
            let disc = max(0, tr * tr / 4 - det).squareRoot()
            let l1 = max(tr / 2 + disc, 0.25), l2 = max(tr / 2 - disc, 0.25)
            return (2 * l1.squareRoot(), 2 * l2.squareRoot(), 0.5 * atan2(2 * vxy, vxx - vyy))
        }
        var fill: Double { let e = ellipse; return n / (.pi * e.A * e.B) }
        /// Algebraischer Kreisfit (Kasa) an alle Pixel der Region
        var kasa: (cx: Double, cy: Double, r: Double)? {
            let A = [sxx, sxy, sx, sxy, syy, sy, sx, sy, n]
            guard let s = solveLinear(A, [sxz, syz, sz], n: 3) else { return nil }
            let cx = s[0] / 2, cy = s[1] / 2, r2 = s[2] + cx * cx + cy * cy
            return r2 > 0 ? (cx, cy, r2.squareRoot()) : nil
        }
    }

    /// Zusammenhangskomponenten einer Maske mit Momenten
    static func regions(_ mask: [Bool], _ w: Int, _ h: Int, L: [Float], minArea: Int) -> [Region] {
        var seen = [Bool](repeating: false, count: mask.count)
        var out: [Region] = []
        var stack: [Int] = []
        for s in 0..<mask.count where mask[s] && !seen[s] {
            var r = Region()
            stack.removeAll(keepingCapacity: true)
            stack.append(s); seen[s] = true
            while let p = stack.popLast() {
                let x = p % w, y = p / w
                r.add(Double(x), Double(y), Double(L[p]))
                if x > 0 { let q = p - 1; if mask[q] && !seen[q] { seen[q] = true; stack.append(q) } }
                if x < w - 1 { let q = p + 1; if mask[q] && !seen[q] { seen[q] = true; stack.append(q) } }
                if y > 0 { let q = p - w; if mask[q] && !seen[q] { seen[q] = true; stack.append(q) } }
                if y < h - 1 { let q = p + w; if mask[q] && !seen[q] { seen[q] = true; stack.append(q) } }
            }
            if Int(r.n) >= minArea { out.append(r) }
        }
        return out
    }

    static func gauss(_ img: GrayImage, sigma: Double) -> GrayImage {
        let r = max(1, Int((sigma * sigma + 1).squareRoot().rounded()))
        return img.boxBlurred(radius: r).boxBlurred(radius: r).boxBlurred(radius: r)
    }

    /// Ergebnis der Beleuchtungsanalyse (für Log und Tests)
    public struct CraterScan: Sendable {
        public var craters: [DetectedCrater]
        public var sunAngleDeg: Double
        public var sunFromLimb: Bool
    }

    /// Kratererkennung über Licht und Schatten:
    /// 1. Helligkeit relativ zur lokalen Umgebung (L), Schatten- und Lichtregionen auf mehreren Schwellen
    /// 2. Sonnenrichtung: Achse aus benachbarten Schatten/Licht-Paaren, Vorzeichen über den beleuchteten Mondrand
    /// 3. Krater = kompakter Schatten + beleuchtete Innenwand auf der sonnenabgewandten Seite (Ellipse, da randnah verkürzt)
    /// 4. Große, flache Krater: Schattensichel + gegenüberliegende Lichtsichel auf gemeinsamem Kreis
    public static func scanCraters(_ input: GrayImage, maxCount: Int, limb: LimbCircle? = nil) -> CraterScan {
        let (img, f) = input.limited(maxDimension: 1700)
        let w = img.width, h = img.height, n = w * h
        let ff = Double(f)
        // Normierung
        var sample = stride(from: 0, to: n, by: 7).map { img.pixels[$0] }
        sample.sort()
        let white = max(sample[Int(Double(sample.count - 1) * 0.998)], 1e-3)
        var I = img
        for k in 0..<n { I.pixels[k] = min(1.2, I.pixels[k] / white) }
        let sky = Double(sample[Int(Double(sample.count - 1) * 0.02)] / white)
        let otsuThr = otsu(I.pixels)
        var litSum = 0.0, litN = 0.0
        for v in I.pixels where v > otsuThr { litSum += Double(v); litN += 1 }
        let lit = litN > 0 ? litSum / litN : 0.5
        // Mondmaske (inkl. dunkler Maria), Löcher füllen
        let bl = I.boxBlurred(radius: max(4, min(w, h) / 60))
        let mThr = Float(sky + 0.12 * (lit - sky))
        var moon = bl.pixels.map { $0 > mThr }
        moon = fillHoles(moon, w, h)
        // Innenbereich (8 px Abstand zum Rand)
        var mf = GrayImage(width: w, height: h, pixels: moon.map { $0 ? 1 : 0 })
        mf = mf.boxBlurred(radius: 8)
        let interior = mf.pixels.map { $0 > 0.999 }
        // L = geglättetes Bild / großräumiger Hintergrund
        let Is = I.boxBlurred(radius: 1)
        var meanMoon = 0.0, cnt = 0.0
        for k in 0..<n where moon[k] { meanMoon += Double(I.pixels[k]); cnt += 1 }
        meanMoon /= max(cnt, 1)
        var filled = I
        for k in 0..<n where !moon[k] { filled.pixels[k] = Float(meanMoon) }
        let Bg = gauss(filled, sigma: Double(min(w, h)) / 14)
        var L = [Float](repeating: 1, count: n)
        for k in 0..<n { L[k] = Is.pixels[k] / (Bg.pixels[k] + 1e-3) }
        let minDim = Double(min(w, h))

        func masked(_ pred: (Float) -> Bool) -> [Bool] { (0..<n).map { interior[$0] && pred(L[$0]) } }
        // Schatten- und Lichtregionen
        var darks: [Region] = [], arcsSrc: [Region] = []
        for t in [0.45, 0.55, 0.65, 0.75, 0.85] as [Float] {
            for r in regions(masked { $0 < t }, w, h, L: L, minArea: 12) {
                let e = r.ellipse
                if r.fill > 0.55 && e.A < minDim / 4 && e.A / e.B < 4.5 { darks.append(r) }
                else if [0.55, 0.7, 0.85].contains(t) && r.n >= 25 { arcsSrc.append(r) }
            }
        }
        var brights: [Region] = []
        for t in [1.08, 1.18, 1.3, 1.45] as [Float] {
            for r in regions(masked { $0 > t }, w, h, L: L, minArea: 6) {
                let e = r.ellipse
                if e.A < minDim / 4 && e.A / e.B < 6 { brights.append(r) }
            }
        }
        // Sonnenachse aus nahen Paaren (Winkelverdopplung)
        var c2 = 0.0, s2 = 0.0
        for d in darks {
            let ed = d.ellipse
            guard ed.A < minDim / 12 else { continue }
            var best: (Double, Region)?
            for b in brights where b.ellipse.A < 2.5 * ed.A {
                let dist = hypot(b.cx - d.cx, b.cy - d.cy)
                if dist < 2.2 * ed.A, dist > 1, best == nil || dist < best!.0 { best = (dist, b) }
            }
            guard let b = best?.1 else { continue }
            let a = atan2(d.cy - b.cy, d.cx - b.cx)
            c2 += cos(2 * a); s2 += sin(2 * a)
        }
        let axis = 0.5 * atan2(s2, c2)
        // Vorzeichen: zum sichtbaren, beleuchteten Mondrand hin – sonst entlang des Helligkeitsanstiegs
        let skyThr = Float(sky + 0.06 * (lit - sky))
        var ex = 0.0, ey = 0.0, en = 0.0, mx = 0.0, my = 0.0, mn = 0.0
        let bl5 = I.boxBlurred(radius: 2)
        for y in stride(from: 3, to: h - 3, by: 2) {
            for x in stride(from: 3, to: w - 3, by: 2) {
                let k = y * w + x
                guard moon[k] else { continue }
                mx += Double(x); my += Double(y); mn += 1
                var nearSky = false
                for (dx, dy) in [(3, 0), (-3, 0), (0, 3), (0, -3)] {
                    let q = (y + dy) * w + x + dx
                    if !moon[q] && bl5.pixels[q] < skyThr { nearSky = true }
                }
                if nearSky { ex += Double(x); ey += Double(y); en += 1 }
            }
        }
        var refDir: Double
        var fromLimb = false
        if let l = limb {
            // vermessener Mondrand: Richtung von der Scheibenmitte zum sichtbaren (beleuchteten) Rand
            refDir = atan2(Double(input.height) / 2 - l.cy, Double(input.width) / 2 - l.cx); fromLimb = true
            _ = (ex, ey, en)
        } else {
            let g = gauss(I, sigma: minDim / 8)
            var gx = 0.0, gy = 0.0
            for y in stride(from: 1, to: h - 1, by: 3) { for x in stride(from: 1, to: w - 1, by: 3) where moon[y * w + x] {
                gx += Double(g[x + 1, y] - g[x - 1, y]); gy += Double(g[x, y + 1] - g[x, y - 1])
            } }
            refDir = atan2(gy, gx)
        }
        func angDiff(_ a: Double, _ b: Double) -> Double { abs(atan2(sin(a - b), cos(a - b))) }
        let sunA = angDiff(axis, refDir) <= angDiff(axis + .pi, refDir) ? axis : axis + .pi
        let sx = cos(sunA), sy = sin(sunA)

        // Kraterhypothesen
        struct Cand { var x, y, A, B, angle, score: Double }
        var cands: [Cand] = []
        for d in darks {
            let ed = d.ellipse
            var best: (Double, Region)?
            for b in brights {
                let vx = b.cx - d.cx, vy = b.cy - d.cy, dist = hypot(vx, vy)
                if dist < 0.3 * ed.A || dist > 2.5 * ed.A { continue }
                let cosang = -(vx * sx + vy * sy) / dist
                if cosang < 0.5 { continue }
                let sc = cosang * min(1, b.n / (0.15 * d.n + 1))
                if best == nil || sc > best!.0 { best = (sc, b) }
            }
            let shadow = max(0, 1 - d.meanL)
            var region = d
            var score: Double
            if let (sc, b) = best {
                score = shadow * sc * d.fill * min(1.5, (b.meanL - 1) * 4 + 0.5)
                region = d + b
            } else {
                score = shadow * 0.35 * d.fill
            }
            let e = region.ellipse
            if e.A / e.B > 3.2 { continue }
            cands.append(Cand(x: region.cx, y: region.cy, A: e.A, B: e.B, angle: e.angle, score: score))
        }
        // Große Krater aus Schattensicheln
        for d in arcsSrc {
            let ed = d.ellipse
            guard ed.A >= 6, ed.A <= minDim / 5, let fit = d.kasa else { continue }
            let R = fit.r
            if R < 1.2 * ed.B || R > 2.5 * ed.A || R > minDim / 4 { continue }
            let vx = fit.cx - d.cx, vy = fit.cy - d.cy, vn = hypot(vx, vy)
            if vn < 0.3 * R || (-(vx * sx + vy * sy)) / vn < 0.55 { continue }
            var hits = 0, tot = 0
            for k in 0..<24 {
                let a = Double(k) / 24 * 2 * .pi
                let ux = cos(a), uy = sin(a)
                if -(ux * sx + uy * sy) < 0.2 { continue }
                tot += 1
                for dr in stride(from: -0.2, through: 0.15, by: 0.07) {
                    let px = Int(fit.cx + ux * R * (1 + dr)), py = Int(fit.cy + uy * R * (1 + dr))
                    if px >= 0, py >= 0, px < w, py < h, L[py * w + px] > 1.08 { hits += 1; break }
                }
            }
            let cov = Double(hits) / Double(max(1, tot))
            let ix = Int(fit.cx), iy = Int(fit.cy)
            guard cov >= 0.45, ix >= 0, iy >= 0, ix < w, iy < h, moon[iy * w + ix] else { continue }
            cands.append(Cand(x: fit.cx, y: fit.cy, A: R, B: R, angle: 0, score: cov * (1 - d.meanL) * 1.2))
        }
        // Nicht-Maximum-Unterdrückung
        cands.sort { $0.score * pow($0.A, 0.5) > $1.score * pow($1.A, 0.5) }
        var keep: [Cand] = []
        for c in cands where c.score >= 0.05 {
            if keep.contains(where: { hypot($0.x - c.x, $0.y - c.y) < 0.7 * max($0.A, c.A) }) { continue }
            keep.append(c)
        }
        if maxCount <= 15 {
            keep = keep.filter { $0.score > 0.12 }
            keep.sort { a, b in
                a.score * (a.A * a.B).squareRoot() * min(1, 2 / (a.A / a.B)) > b.score * (b.A * b.B).squareRoot() * min(1, 2 / (b.A / b.B))
            }
        }
        keep = Array(keep.prefix(maxCount))
        let craters = keep.map { c in
            DetectedCrater(x: (c.x + 0.5) * ff - 0.5, y: (c.y + 0.5) * ff - 0.5, r: c.A * ff, strength: c.score,
                           shadowFraction: 0, minorRadius: c.B * ff, angleDeg: rad2deg(c.angle))
        }.sorted { $0.r > $1.r }
        var deg = rad2deg(sunA).truncatingRemainder(dividingBy: 360); if deg < 0 { deg += 360 }
        return CraterScan(craters: craters, sunAngleDeg: deg, sunFromLimb: fromLimb)
    }

    static func otsu(_ px: [Float]) -> Float {
        var hist = [Double](repeating: 0, count: 256)
        for v in stride(from: 0, to: px.count, by: 3) { hist[min(255, max(0, Int(px[v] / 1.2 * 255)))] += 1 }
        let total = hist.reduce(0, +)
        var sumAll = 0.0
        for k in 0..<256 { sumAll += Double(k) * hist[k] }
        var wB = 0.0, sumB = 0.0, best = 0.0, thr = 0
        for k in 0..<256 {
            wB += hist[k]; if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sumB += Double(k) * hist[k]
            let mB = sumB / wB, mF = (sumAll - sumB) / wF
            let b = wB * wF * (mB - mF) * (mB - mF)
            if b > best { best = b; thr = k }
        }
        return Float(thr) / 255 * 1.2
    }

    /// Löcher füllen: alles, was nicht vom Bildrand über Nicht-Mond erreichbar ist, gehört zum Mond
    static func fillHoles(_ m: [Bool], _ w: Int, _ h: Int) -> [Bool] {
        var outside = [Bool](repeating: false, count: m.count)
        var stack: [Int] = []
        for x in 0..<w { for y in [0, h - 1] { let k = y * w + x; if !m[k] && !outside[k] { outside[k] = true; stack.append(k) } } }
        for y in 0..<h { for x in [0, w - 1] { let k = y * w + x; if !m[k] && !outside[k] { outside[k] = true; stack.append(k) } } }
        while let p = stack.popLast() {
            let x = p % w, y = p / w
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let q = ny * w + nx
                if !m[q] && !outside[q] { outside[q] = true; stack.append(q) }
            }
        }
        return outside.map { !$0 }
    }

    // MARK: Gesamtanalyse

    static func analyze(img: GrayImage, full: GrayImage, factor: Int, detection: MoonDetection, settings: AnalysisSettings,
                        metadata: ImageMetadata = ImageMetadata(), askMoonDate: ((MoonDateQuestion) -> MoonDateAnswer)? = nil,
                        step: (String, Double) -> Void, info: (String) -> Void, warn: (String) -> Void, ok: (String) -> Void,
                        check: () throws -> Void) throws -> AnalysisResult {
        let f = Double(factor)
        step("Mondrand wird vermessen", 0.2)
        let limbs = limbCandidates(img, det: detection)
        let limb = limbs.first
        var kmPerPx: Double?
        if let l = limb {
            kmPerPx = moonRadiusKm / (l.r * f)
            ok(String(format: "Mondrand gefunden: Radius %.0f Pixel → %.2f km pro Pixel", l.r * f, kmPerPx!).replacingOccurrences(of: ".", with: ","))
        } else {
            warn("Kein Mondrand im Bild – Kratergrößen können nicht in Kilometern angegeben werden.")
        }
        try check()
        step("Krater werden erkannt", 0.45)
        let maxCount = settings.craterMode == .largest ? 12 : 120
        let scan = scanCraters(img, maxCount: maxCount, limb: limb)
        info(String(format: "Sonnenrichtung im Bild: %.0f° (%@)", scan.sunAngleDeg, scan.sunFromLimb ? "aus beleuchtetem Mondrand" : "aus Helligkeitsverlauf"))
        var craters = scan.craters
        // außerhalb des vermessenen Mondrands liegende Kandidaten verwerfen
        if let l = limb { craters = craters.filter { hypot($0.x - l.cx, $0.y - l.cy) < l.r - $0.minorRadius * 0.5 } }
        info("\(craters.count) Krater erkannt (\(settings.craterMode.germanName)).")
        try check()
        // Kraternamen: Lage des Mondes über den Abgleich mit dem IAU-Kraterkatalog bestimmen
        // Aufnahmedatum: aus Einstellungen/CLI oder per Rückfrage (Popup in der App)
        var ephem: MoonEphemeris?
        var dateIsEstimate = false
        let fileDate = FileNameDate.parse(metadata.fileName)
        // Krater für den Katalogabgleich (Schatten- und Ringwall-Detektor)
        let regScan = scanCraters(img, maxCount: 40, limb: limb)
        let rings = RingDetector.detect(img, maxCount: 60)
        let merged = RingDetector.merge(rings: rings, shadows: regScan.craters)
        info("Ringwall-Detektor: \(rings.count) Krater, zusammen mit Schatten-Erkennung \(merged.count)")
        try check()
        // Mit Mondrand: Lage zuerst ohne Datum bestimmen – daraus lässt sich das Aufnahmedatum schätzen
        var pose0: MoonPose?
        var estimate: MoonDateEstimate?
        var reliefTarget: MoonRelief.Target?
        var reliefFit: MoonRelief.TimeFit?
        var estimateNote: String?
        if settings.moonDate == nil {
            if let l = limb {
                step("Mondlage wird bestimmt", 0.5)
                pose0 = MoonRegistration.register(craters: merged, limb: l, width: img.width, height: img.height, ephemeris: nil,
                                                  log: info, isCancelled: { false })
                // nicht eindeutig: mit den anderen gemessenen Randkreisen erneut versuchen (kostet nur in diesem Fall Zeit)
                for (k, alt) in limbs.dropFirst().prefix(4).enumerated() where pose0 == nil {
                    try check()
                    step("Mondlage wird erneut bestimmt (Versuch \(k + 2))", 0.5)
                    pose0 = MoonRegistration.register(craters: merged, limb: alt, width: img.width, height: img.height, ephemeris: nil,
                                                      log: info, isCancelled: { false })
                }
                try check()
                if let p = pose0 {
                    step("Aufnahmedatum wird aus dem Bild berechnet", 0.55)
                    let obs: (lat: Double, lon: Double)? = settings.observerLatitude.flatMap { la in settings.observerLongitude.map { (la, $0) } }
                    estimate = MoonDateEstimator.estimate(pose: p, image: img, threshold: detection.threshold, fileNameDate: fileDate, observer: obs)
                    if var est = estimate, let relief = MoonRelief.shared() {
                        step("Uhrzeit wird über den Schattenwurf im Mondrelief bestimmt", 0.57)
                        reliefTarget = reliefTarget ?? MoonRelief.target(from: img)
                        // nur übernehmen, wenn der Schattenwurf die Uhrzeit wirklich eingrenzt (Terminator im Bild)
                        if let fit = relief.fitTime(pose: p, near: est.best.date, windowHours: 12, target: reliefTarget!, isCancelled: { false }),
                           fit.uncertaintyHours <= 3 {
                            est.best.date = fit.date
                            est.timeUncertaintyHours = min(est.timeUncertaintyHours, fit.uncertaintyHours)
                            est.reliefRefined = true
                            estimate = est
                            reliefFit = fit
                        }
                    }
                    if let est = estimate {
                        let df = DateFormatter(); df.locale = Locale(identifier: "de_DE"); df.dateStyle = .long; df.timeStyle = .short
                        info(String(format: "Datum aus dem Bild: %@ (± %.0f h, %@)%@", df.string(from: est.best.date), est.timeUncertaintyHours,
                                    est.quality == .good ? "eindeutig" : "unsicher",
                                    est.alternatives.isEmpty ? "" : " – Alternativen: " + est.alternatives.map { df.string(from: $0.date) }.joined(separator: "; ")))
                    } else {
                        estimateNote = "Die Licht-Schatten-Grenze ist nicht im Bild – das Datum lässt sich daraus nicht berechnen."
                    }
                } else {
                    estimateNote = "Die Mondlage ließ sich ohne Datum nicht bestimmen – keine Berechnung möglich."
                }
            } else {
                estimateNote = "Ohne sichtbaren Mondrand kann das Datum nicht aus dem Bild berechnet werden."
            }
        }
        if let d = settings.moonDate {
            ephem = MoonEphemeris(date: d)
        } else if let ask = askMoonDate {
            step("Aufnahmedatum wird erfragt", 0.6)
            let q = MoonDateQuestion(fileName: metadata.fileName, fromFileName: fileDate, exifDate: metadata.captureDate,
                                     estimate: estimate, estimateNote: estimateNote)
            if case .known(let d) = ask(q) {
                ephem = MoonEphemeris(date: d)
                if let est = estimate, abs(est.best.date.timeIntervalSince(d)) < 3600 { dateIsEstimate = true }
            } else { info("Aufnahmedatum unbekannt.") }
        } else if let est = estimate, est.quality == .good {
            // ohne Rückfrage: eindeutige Schätzung direkt verwenden
            ephem = MoonEphemeris(date: est.best.date)
            dateIsEstimate = true
        }
        if let e = ephem {
            let df = DateFormatter(); df.locale = Locale(identifier: "de_DE"); df.dateStyle = .long; df.timeStyle = .short
            ok(String(format: "Mond am %@: %@, %.0f %% beleuchtet, Libration %+.1f°/%+.1f°", df.string(from: e.date), e.phaseName,
                      e.illuminatedFraction * 100, e.librationLat, e.librationLon).replacingOccurrences(of: ".", with: ","))
        }
        var pose: MoonPose?
        if limb != nil || ephem != nil {
            step("Krater werden mit dem IAU-Katalog abgeglichen", 0.65)
            if let l = limb {
                // Lage ohne Datum weiterverwenden, wenn sie zur Ephemeride passt; sonst mit Datum neu bestimmen
                if let p = pose0, let e = ephem,
                   abs(p.subEarth.lat - e.librationLat) > 2.5 || abs(p.subEarth.lon - e.librationLon) > 2.5 {
                    pose = MoonRegistration.register(craters: merged, limb: l, width: img.width, height: img.height, ephemeris: e,
                                                     log: info, isCancelled: { false }) ?? p
                } else if let p = pose0 {
                    pose = p
                } else {
                    pose = MoonRegistration.register(craters: merged, limb: l, width: img.width, height: img.height, ephemeris: ephem,
                                                     log: info, isCancelled: { false })
                }
            } else if let e = ephem {
                info("Kein Mondrand im Bild – Lage wird über Datum, Sonnenstand und Krater bestimmt.")
                pose = MoonRegistration.registerWithoutLimb(craters: merged, ephemeris: e, sunAngleDeg: regScan.sunAngleDeg,
                                                            width: img.width, height: img.height, log: info, isCancelled: { false })
            }
            try check()
            if let p = pose {
                step("Mondlage wird an den Kraterwällen nachjustiert", 0.75)
                let (np, e0, e1) = refinePoseByRims(p, image: img, limb: limb)
                var q = np; q.matches = p.matches; q.candidates = p.candidates
                pose = q
                info(String(format: "Feinjustierung an den Kraterwällen: Wall-Signal %+.0f %%, Radius %+.1f %%, Drehung %.2f°",
                            (e1 / max(e0, 1e-9) - 1) * 100, (np.radius / p.radius - 1) * 100,
                            MoonRegistration.angleBetween(np, p)).replacingOccurrences(of: ".", with: ","))
            }
            if let p = pose, let path = ProcessInfo.processInfo.environment["SR_POSE_OUT"] {
                // Entwicklung: Mondlage (in Originalpixeln) für externe Versuche ablegen
                let d: [String: Any] = ["rotation": p.rotation, "mirrored": p.mirrored, "cx": p.cx * f, "cy": p.cy * f, "radius": p.radius * f,
                                        "width": full.width, "height": full.height]
                if let data = try? JSONSerialization.data(withJSONObject: d) { try? data.write(to: URL(fileURLWithPath: path)) }
            }
            if let p = pose {
                kmPerPx = p.kmPerPixel / f
                let se = p.subEarth
                ok(String(format: "Mondlage bestimmt: Libration %.1f° Breite, %.1f° Länge, Nord bei %.0f° im Bild%@",
                          se.lat, se.lon, p.northAngle, p.mirrored ? ", gespiegelt" : "").replacingOccurrences(of: ".", with: ","))
            } else {
                warn("Die Krater konnten dem Katalog nicht eindeutig zugeordnet werden – sie werden nummeriert.")
            }
        } else {
            warn("Ohne sichtbaren Mondrand und ohne Aufnahmedatum ist keine Zuordnung zu offiziellen Kraternamen möglich – Krater werden nummeriert.")
        }
        // Vergleich mit dem Mondrelief (LOLA-Höhenmodell): Aufnahmezeit über den Schattenwurf, Qualitätsmaß, Vergleichsbild
        var reliefImage: ReliefImage?
        var reliefFacts: [InfoFact] = []
        if let p = pose, let e = ephem, let relief = MoonRelief.shared() {
            step("Mondrelief wird berechnet und mit dem Foto verglichen", 0.78)
            let t = reliefTarget ?? MoonRelief.target(from: img)
            var fit = reliefFit
            if fit == nil || abs(fit!.date.timeIntervalSince(e.date)) > 3600 || !(pose0.map { MoonRegistration.angleBetween($0, p) < 0.01 } ?? false) {
                fit = relief.fitTime(pose: p, near: e.date, windowHours: 12, target: t, isCancelled: { false })
            }
            try check()
            let tf = DateFormatter(); tf.locale = Locale(identifier: "de_DE"); tf.dateFormat = "d. MMMM yyyy, HH:mm"
            if let fit = fit {
                let used = relief.similarity(pose: p, sun: e.subSolarVector, target: t)
                let showFit = fit.score > used.score + 0.002
                let score = max(fit.score, used.score)
                reliefFacts.append(InfoFact("Übereinstimmung mit dem Mondrelief", String(format: "%.0f %%", max(0, score) * 100)))
                let unc = Int(fit.uncertaintyHours.rounded())
                // nur aussagekräftig, wenn die Licht-Schatten-Grenze die Uhrzeit wirklich eingrenzt
                if fit.uncertaintyHours <= 3 {
                    reliefFacts.append(InfoFact("Aufnahmezeit laut Schattenwurf", "ca. \(tf.string(from: fit.date)) Uhr (± \(max(1, unc)) h)"))
                    let diffH = fit.date.timeIntervalSince(e.date) / 3600
                    if dateIsEstimate {
                        ephem = MoonEphemeris(date: fit.date)
                    } else if abs(diffH) > max(2.5, 2 * fit.uncertaintyHours) {
                        warn(String(format: "Der Schattenwurf im Foto passt eher zu %@ Uhr (%+.0f h gegenüber dem angegebenen Zeitpunkt).",
                                    tf.string(from: fit.date), diffH))
                    }
                }
                if fit.uncertaintyHours <= 3 {
                    ok(String(format: "Mondrelief: Übereinstimmung %.0f %%, Schattenwurf passt am besten zu %@ Uhr (± %d h)",
                              score * 100, tf.string(from: fit.date), max(1, unc)))
                } else {
                    ok(String(format: "Mondrelief: Übereinstimmung %.0f %% – zu wenig Licht-Schatten-Grenze im Bild, um die Uhrzeit einzugrenzen", score * 100))
                }
                let pixels = showFit ? fit.render : used.render
                reliefImage = ReliefImage(width: t.width, height: t.height, pixels: MoonRelief.to8Bit(pixels), score: score,
                                          date: showFit ? fit.date : e.date)
            }
        } else if pose != nil, ephem != nil, MoonRelief.shared() == nil {
            info("Höhenmodell nicht installiert – kein Reliefvergleich.")
        }
        step("Kraterdetails werden berechnet", 0.8)
        var objs: [FoundObject] = []
        let minDim = Double(min(img.width, img.height))
        if let p = pose {
            // Alle benannten Krater im Bildausschnitt
            var named: [(NamedCrater, Double, Double, Double, Double)] = []   // crater, x, y, r(px), z
            let sunVec = ephem?.subSolarVector
            for c in MoonRegistration.catalog() {
                guard let q = p.project(lat: c.lat, lon: c.lon), q.z > 0.08 else { continue }
                // Mit bekanntem Datum: nur Krater, über denen die Sonne steht (Wälle knapp hinter dem Terminator zählen)
                if let sv = sunVec, Vec3(ra: c.lon, dec: c.lat).dot(sv) < -0.02 { continue }
                let r = c.d / 2 / p.kmPerPixel
                guard q.x > 4, q.y > 4, q.x < Double(img.width) - 4, q.y < Double(img.height) - 4 else { continue }
                guard r >= max(5, minDim / 160) else { continue }
                // Nur beleuchtete Krater (nicht auf der Nachtseite jenseits des Terminators)
                var lit = 0, tot = 0
                let rr = max(3.0, r * 0.9)
                for k in 0..<16 {
                    let a = Double(k) / 16 * 2 * .pi
                    for f2 in [0.3, 0.7, 1.0] {
                        let sx = Int(q.x + cos(a) * rr * f2), sy = Int(q.y + sin(a) * rr * f2)
                        guard sx >= 0, sy >= 0, sx < img.width, sy < img.height else { continue }
                        tot += 1
                        if img[sx, sy] > detection.threshold * 0.4 { lit += 1 }
                    }
                }
                guard tot > 0, Double(lit) / Double(tot) >= 0.3 else { continue }
                named.append((c, q.x, q.y, r, q.z))
            }
            named.sort { $0.0.d > $1.0.d }
            // „Nur die größten“: Hauptkrater; „Alle“: zusätzlich offizielle Nebenkrater
            if settings.craterMode == .largest { named = named.filter { !$0.0.isSatellite } }
            let limit = settings.craterMode == .largest ? 25 : 180
            for (c, x, y, r, z) in named.prefix(limit) {
                let cls = craterClass(c.d)
                var facts: [InfoFact] = [
                    InfoFact("Offizieller Name", c.name),
                    InfoFact("Kratertyp", cls.name),
                    InfoFact("Durchmesser", String(format: "%.0f km", c.d)),
                    InfoFact("Selenografische Lage", String(format: "%.1f° %@, %.1f° %@", abs(c.lat), c.lat >= 0 ? "N" : "S", abs(c.lon), c.lon >= 0 ? "O" : "W").replacingOccurrences(of: ".", with: ",")),
                ]
                // Robbins-Datenbank: genaue Vermessung desselben Kraters aus LRO-/Kaguya-Daten
                if let rb = RobbinsCatalog.match(lat: c.lat, lon: c.lon, diameterKm: c.d, sizeTolerance: 0.3) {
                    facts.append(InfoFact("Vermessener Durchmesser", String(format: "%.1f km (Robbins 2018)", rb.d).replacingOccurrences(of: ".", with: ",")))
                }
                var layman = cls.layman
                let period = MoonRegistration.craterAges()[c.name].flatMap { MoonRegistration.germanPeriod($0) }
                if let per = period {
                    facts.append(InfoFact("Geologisches Alter", "\(per.name) (\(per.age))"))
                    layman += " " + per.text
                }
                if let o = MoonRegistration.germanOrigin(c.origin) { facts.append(InfoFact("Namensgeber", o)) }
                if c.isSatellite, let main = c.name.split(separator: " ").dropLast().joined(separator: " ") as String?, !main.isEmpty {
                    facts.append(InfoFact("Art", "Nebenkrater von \(main) (IAU-Bezeichnung)"))
                }
                let view = rad2deg(acos(min(1, z)))
                if view > 45 { facts.append(InfoFact("Perspektive", String(format: "schräg gesehen (ca. %.0f° Blickwinkel)", view))) }
                var sources = ["IAU / USGS Gazetteer"]
                if RobbinsCatalog.isAvailable { sources.append("Robbins Lunar Crater Database (2018)") }
                if period != nil { sources.append("USGS Unified Geologic Map of the Moon (2020)") }
                facts.append(InfoFact("Quelle", sources.joined(separator: "; ")))
                let inf = ObjectInfo(title: c.name, subtitle: period.map { "\(cls.name), \($0.name.lowercased())" } ?? cls.name, facts: facts,
                                     scientific: cls.scientific, latest: cls.latest, layman: layman)
                objs.append(FoundObject(id: "crater-\(c.name)", label: c.name, type: .moonCrater, x: x * f, y: y * f,
                                        radius: r * f, number: nil, drawCircle: false, info: inf, confidence: 0.9, ra: nil, dec: nil))
            }
            // Regionen (Maria, Seen, Buchten, Gebirge …) als Bezeichnung ohne Fadenkreuz
            for reg in MoonRegistration.regions() {
                let big = ["Mare", "Oceanus", "Lacus", "Sinus", "Palus", "Montes", "Mons", "Vallis"].contains(reg.type)
                if let sv = ephem?.subSolarVector, Vec3(ra: reg.lon, dec: reg.lat).dot(sv) < -0.02, reg.d < 300 { continue }
                guard big || settings.craterMode == .all else { continue }
                guard let q = p.project(lat: reg.lat, lon: reg.lon), q.z > 0.08 else { continue }
                guard q.x > 10, q.y > 10, q.x < Double(img.width) - 10, q.y < Double(img.height) - 10 else { continue }
                let r = reg.d / 2 / p.kmPerPixel
                guard r >= minDim / 30 || reg.type == "Mons" || reg.type == "Montes" else { continue }
                var facts = [InfoFact("Typ", reg.germanType), InfoFact("Ausdehnung", String(format: "ca. %.0f km", reg.d)),
                             InfoFact("Selenografische Lage", String(format: "%.1f° %@, %.1f° %@", abs(reg.lat), reg.lat >= 0 ? "N" : "S", abs(reg.lon), reg.lon >= 0 ? "O" : "W").replacingOccurrences(of: ".", with: ","))]
                if let o = MoonRegistration.germanOrigin(reg.origin), !o.isEmpty { facts.append(InfoFact("Bedeutung", o)) }
                facts.append(InfoFact("Quelle", "IAU / USGS Gazetteer of Planetary Nomenclature"))
                let lay = reg.type == "Mare" || reg.type == "Oceanus" || reg.type == "Lacus" || reg.type == "Sinus" || reg.type == "Palus"
                    ? "Eine dunkle, glatte Ebene aus erstarrter Basaltlava. Frühe Astronomen hielten diese Flächen für Meere – daher der Name."
                    : "Eine benannte Oberflächenformation des Mondes."
                let sci = lay.hasPrefix("Eine dunkle")
                    ? "Maria sind Einschlagbecken, die vor etwa 3–3,8 Mrd. Jahren von Basaltlava aus dem Mondinneren geflutet wurden. Ihr dunkler Farbton stammt vom eisen- und titanreichen Basalt."
                    : "Bezeichnung gemäß IAU-Nomenklatur."
                objs.append(FoundObject(id: "region-\(reg.name)", label: reg.name, type: .moon, x: q.x * f, y: q.y * f, radius: r * f,
                                        number: nil, drawCircle: false,
                                        info: ObjectInfo(title: reg.name, subtitle: reg.germanType, facts: facts, scientific: sci, latest: "", layman: lay),
                                        confidence: 0.9, ra: nil, dec: nil))
            }
            // Erkannte Krater ohne Eigennamen (nur bei „Alle“): nummeriert
            // Erkannte Krater ohne IAU-Namen (nur bei „Alle“): nummeriert; mit Robbins-Datenbank bestätigt und vermessen
            if settings.craterMode == .all {
                var n = 0, confirmed = 0
                for c in craters where !named.contains(where: { hypot($0.1 - c.x, $0.2 - c.y) < max($0.3, c.r) * 0.7 }) {
                    n += 1
                    var o = numberedCrater(c, n: n, f: f, kmPerPx: kmPerPx, limb: limb)
                    if let s = p.unproject(x: c.x, y: c.y),
                       let m = RobbinsCatalog.match(lat: s.lat, lon: s.lon, diameterKm: 2 * c.r * p.kmPerPixel) {
                        confirmed += 1
                        o.info.facts.removeAll { $0.label == "Geschätzter Durchmesser" || $0.label == "Name" }
                        o.info.facts.insert(InfoFact("Durchmesser", String(format: "%.1f km (Robbins 2018)", m.d).replacingOccurrences(of: ".", with: ",")), at: 1)
                        o.info.facts.append(InfoFact("Selenografische Lage", String(format: "%.2f° %@, %.2f° %@", abs(Double(m.lat)), m.lat >= 0 ? "N" : "S", abs(Double(m.lon)), m.lon >= 0 ? "O" : "W").replacingOccurrences(of: ".", with: ",")))
                        o.info.facts.append(InfoFact("Name", "kein IAU-Eigenname – im Robbins-Katalog vermessen"))
                        let cls = craterClass(Double(m.d))
                        o.info.subtitle = cls.name
                        o.info.scientific = cls.scientific; o.info.latest = cls.latest; o.info.layman = cls.layman
                    } else if RobbinsCatalog.isAvailable {
                        o.info.facts.append(InfoFact("Robbins-Katalog", "kein passender Eintrag gefunden – evtl. Fehlerkennung oder ungenaue Lage"))
                        o.confidence = min(o.confidence, 0.4)
                    }
                    objs.append(o)
                }
                if RobbinsCatalog.isAvailable && n > 0 { info("Robbins-Datenbank: \(confirmed) von \(n) unbenannten Kratern bestätigt und vermessen.") }
            }
        } else {
            for (i, c) in craters.enumerated() { objs.append(numberedCrater(c, n: i + 1, f: f, kmPerPx: kmPerPx, limb: limb)) }
        }
        var facts = [
            InfoFact("Mittlere Entfernung", "384.400 km (1,28 Lichtsekunden)"),
            InfoFact("Durchmesser", "3.474 km"),
            InfoFact("Alter", "ca. 4,5 Mrd. Jahre"),
            InfoFact(pose != nil ? "Markierte Krater" : "Erkannte Krater", "\(objs.count)"),
        ]
        if let e = ephem {
            let df = DateFormatter(); df.locale = Locale(identifier: "de_DE"); df.dateStyle = .medium; df.timeStyle = .short
            facts.append(InfoFact(dateIsEstimate ? "Aufnahmezeitpunkt (aus dem Bild berechnet)" : "Aufnahmezeitpunkt", df.string(from: e.date)))
            facts.append(InfoFact("Mondphase", e.phaseName))
            facts.append(InfoFact("Beleuchtet", String(format: "%.0f %%", e.illuminatedFraction * 100)))
            facts.append(InfoFact("Mondalter", String(format: "%.1f Tage", e.ageDays).replacingOccurrences(of: ".", with: ",")))
            facts.append(InfoFact("Entfernung zur Erde", String(format: "%.0f km", e.distanceKm)))
            facts.append(InfoFact("Sonnen-Colongitude", String(format: "%.1f°", e.colongitude).replacingOccurrences(of: ".", with: ",")))
            if let la = settings.observerLatitude, let lo = settings.observerLongitude {
                let a = e.altitudes(latitude: la, longitude: lo)
                facts.append(InfoFact("Mondhöhe am Beobachtungsort", String(format: "%.0f° über dem Horizont", a.moon).replacingOccurrences(of: "-", with: "−")))
                if a.moon < 0 { warn(String(format: "Der Mond stand zum angegebenen Zeitpunkt am Beobachtungsort unter dem Horizont (%.0f°) – bitte Datum und Uhrzeit prüfen.", a.moon)) }
            }
        }
        facts += reliefFacts
        if let p = pose {
            let se = p.subEarth
            facts.append(InfoFact("Kraternamen", "\(p.matches) erkannte Krater dem IAU-Katalog zugeordnet"))
            facts.append(InfoFact("Libration", String(format: "%.1f° Breite, %.1f° Länge", se.lat, se.lon).replacingOccurrences(of: ".", with: ",")))
            facts.append(InfoFact("Mond-Nord im Bild", String(format: "%.0f° (von oben im Uhrzeigersinn)%@", p.northAngle, p.mirrored ? ", gespiegelt" : "")))
        }
        if let k = kmPerPx {
            facts.append(InfoFact("Bildmaßstab", String(format: "%.2f km pro Pixel", k).replacingOccurrences(of: ".", with: ",")))
            facts.append(InfoFact("Bildbreite", String(format: "ca. %.0f km", k * Double(full.width))))
        }
        let summary = ObjectInfo(
            title: "Mond", subtitle: "Erdtrabant",
            facts: facts,
            scientific: "Der Mond entstand nach heutigem Verständnis vor rund 4,5 Mrd. Jahren aus den Trümmern einer Kollision der jungen Erde mit einem etwa marsgroßen Körper (Theia). Seine Krater sind Einschlagsspuren aus über vier Milliarden Jahren; die dunklen Maria sind erstarrte Basaltlava, die vor 3–3,8 Mrd. Jahren große Einschlagsbecken flutete. Ist der Mondrand im Bild, bestimmt Sky Reader die Lage des Mondes durch Abgleich der erkannten Krater mit dem IAU-Katalog und beschriftet die Krater mit ihren offiziellen Namen; sonst werden sie nach Größe nummeriert.",
            latest: "Chandrayaan-3 (2023) landete als erste Sonde nahe dem Südpol, Chang'e 6 brachte 2024 erstmals Gestein von der Rückseite zur Erde. Das Artemis-Programm der NASA plant die Rückkehr von Menschen in die Südpolregion, wo in dauerhaft beschatteten Kratern Wassereis vermutet wird.",
            layman: "Jeder Krater ist die Narbe eines Einschlags: Gesteinsbrocken aus dem All prallten mit vielfacher Gewehrkugelgeschwindigkeit auf den Mond. Weil der Mond keine Luft und kein Wetter hat, bleiben diese Spuren Milliarden Jahre erhalten. Besonders plastisch wirken Krater nahe der Licht-Schatten-Grenze, wo die Sonne flach einfällt.")
        ok("Analyse abgeschlossen – \(objs.count) Krater.")
        return AnalysisResult(kind: .moon, imageWidth: full.width, imageHeight: full.height, objects: objs, summary: summary,
                              wcs: nil, warnings: limb == nil ? ["Mondrand nicht im Bild"] : [], relief: reliefImage,
                              infoPanel: InfoPanelBuilder.moonScale(kmPerPixel: kmPerPx ?? 0, objects: objs))
    }

    static func numberedCrater(_ c: DetectedCrater, n: Int, f: Double, kmPerPx: Double?, limb: LimbCircle?) -> FoundObject {
        var facts: [InfoFact] = [InfoFact("Nummer", "\(n)")]
        var diaKm: Double?
        if let k = kmPerPx {
            let d = 2 * c.r * f * k
            diaKm = d
            facts.append(InfoFact("Geschätzter Durchmesser", String(format: "ca. %.0f km", d)))
        }
        facts.append(InfoFact("Durchmesser im Bild", String(format: "%.0f Pixel", 2 * c.r * f)))
        if let l = limb {
            let rho = min(0.999, hypot(c.x - l.cx, c.y - l.cy) / l.r)
            facts.append(InfoFact("Winkelabstand zur Scheibenmitte", String(format: "ca. %.0f°", rad2deg(asin(rho)))))
        }
        if c.minorRadius > 0 && c.r > 0 {
            let ratio = min(1, c.minorRadius / c.r)
            facts.append(InfoFact("Form im Bild", String(format: "Ellipse, Achsenverhältnis %.2f", ratio).replacingOccurrences(of: ".", with: ",")))
        }
        let cls = craterClass(diaKm)
        facts.insert(InfoFact("Kratertyp", cls.name), at: 1)
        facts.append(InfoFact("Name", "kein Eigenname zugeordnet"))
        return FoundObject(id: "crater-\(n)", label: "\(n)", type: .moonCrater, x: c.x * f, y: c.y * f, radius: c.r * f,
                           number: n, drawCircle: false,
                           info: ObjectInfo(title: "Krater \(n)", subtitle: cls.name, facts: facts, scientific: cls.scientific, latest: cls.latest, layman: cls.layman),
                           confidence: min(1, c.strength * 5), ra: nil, dec: nil)
    }

    static func craterClass(_ d: Double?) -> (name: String, scientific: String, latest: String, layman: String) {
        guard let d = d else {
            return ("Einschlagkrater",
                    "Ein Einschlagkrater. Ohne sichtbaren Mondrand lässt sich die tatsächliche Größe nicht bestimmen.",
                    "", "Ein Krater – die Spur eines Einschlags aus dem All.")
        }
        if d < 18 {
            return ("Einfacher Krater (schüsselförmig)",
                    "Einfache Krater unter etwa 15–20 km Durchmesser haben eine glatte Schüsselform mit einem Tiefe-Durchmesser-Verhältnis von etwa 1:5 und einem erhöhten Wall aus ausgeworfenem Material.",
                    "Hochauflösende Aufnahmen des Lunar Reconnaissance Orbiter zeigen, dass ständig neue kleine Krater entstehen – über 200 neue Einschläge wurden durch Vorher-Nachher-Vergleiche nachgewiesen.",
                    "Ein kleiner, schüsselförmiger Krater – entstanden durch den Einschlag eines Brockens, der vielleicht nur einige hundert Meter groß war.")
        } else if d < 160 {
            return ("Komplexer Krater",
                    "Komplexe Krater (ca. 20–150 km) besitzen terrassierte Innenwände, einen flachen Boden und häufig einen Zentralberg, der beim Einschlag durch elastisches Zurückfedern des Untergrunds entstand.",
                    "Zentralberge legen Material aus größerer Tiefe frei; Spektrometer von Raumsonden nutzen sie als natürliche „Bohrkerne“ in die Mondkruste.",
                    "Ein großer Krater mit Terrassenwänden. In der Mitte steht oft ein Berg – so wie ein Wassertropfen nach oben zurückspritzt, wenn etwas in eine Pfütze fällt.")
        } else {
            return ("Großkrater / Becken",
                    "Ab etwa 200 km Durchmesser spricht man von Becken mit mehreren konzentrischen Ringen. Viele wurden später von Basaltlava geflutet und bilden heute die dunklen Maria.",
                    "Schwerefeldmessungen der GRAIL-Mission (2012) zeigten unter vielen Becken Massenkonzentrationen (Mascons) und eine stark zerrüttete Kruste.",
                    "Ein riesiges Einschlagbecken – so groß, dass ganze Länder hineinpassen würden.")
        }
    }
}

/// Kleiner, reproduzierbarer Zufallsgenerator (für RANSAC)
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
