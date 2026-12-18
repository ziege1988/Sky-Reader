import Foundation

/// Inhalt der zuschaltbaren Infotafel im Analysebild.
/// Himmelsaufnahmen: Sternpopulation (Katalogsterne im Bildfeld nach Farbe und Helligkeit).
/// Mondaufnahmen: Maßstab – größter Krater und eine Stadt/Region im Maßstab des Fotos.
public struct InfoPanelData: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case starPopulation, moonScale }
    public var kind: Kind
    public var subtitle: String
    // Sternpopulation: Zeilen hell → schwach, Spalten O/B … M
    public var starCount: Int = 0
    public var grid: [[Int]] = []
    public var rowLabels: [String] = []
    // Mondmaßstab
    public var kmPerPixel: Double = 0
    public var craterName: String = ""
    public var craterDiameterKm: Double = 0
}

public enum InfoPanelBuilder {
    public static let spectralClasses = ["O/B", "A", "F", "G", "K", "M"]
    /// Grenzen der Spektralklassen nach Farbindex B−V
    static let bvEdges: [Float] = [-9, -0.02, 0.30, 0.58, 0.81, 1.40, 9]
    public static let magnitudeRows: [(label: String, lo: Float, hi: Float)] = [("bis 6 mag", -30, 6), ("6–8 mag", 6, 8), ("ab 8 mag", 8, 99)]

    /// Katalogsterne mit bekannter Farbe im exakten Bildfeld zählen
    public static func starPopulation(wcs: WCS, objects: [FoundObject]) -> InfoPanelData? {
        guard let cat = try? StarCatalog.shared(), let bv = cat.bv else { return nil }
        let c = wcs.center, fs = wcs.fieldSize
        let radius = min(90, (fs.w * fs.w + fs.h * fs.h).squareRoot() / 2 * 1.05)
        var grid = Array(repeating: Array(repeating: 0, count: spectralClasses.count), count: magnitudeRows.count)
        var n = 0
        let W = Double(wcs.imageWidth), H = Double(wcs.imageHeight)
        for i in cat.cone(ra: c.ra, dec: c.dec, radius: radius) {
            let b = bv[i]
            guard !b.isNaN, let p = wcs.skyToPixel(Double(cat.ra[i]), Double(cat.dec[i])),
                  p.x >= 0, p.y >= 0, p.x < W, p.y < H else { continue }
            guard let col = (0..<spectralClasses.count).first(where: { b >= bvEdges[$0] && b < bvEdges[$0 + 1] }),
                  let row = magnitudeRows.firstIndex(where: { cat.mag[i] >= $0.lo && cat.mag[i] < $0.hi }) else { continue }
            grid[row][col] += 1
            n += 1
        }
        guard n >= 10 else { return nil }
        // Untertitel: auffälligstes (größtes) Objekt im Bild
        // bevorzugt Messier-Objekte (die bekanntesten), sonst das größte Objekt
        let cand = objects.filter { $0.type != .comet && $0.type != .moonCrater && $0.type != .moon }
        let messier = cand.filter { $0.label.hasPrefix("M ") || $0.info.title.contains("(M ") || $0.info.facts.contains { $0.value.hasPrefix("M ") } }
        let main = (messier.isEmpty ? cand : messier).max { $0.radius < $1.radius }
        let sub = main.map { o in o.info.title.contains(o.label) ? o.info.title : "\(o.info.title) (\(o.label))" } ?? "Bildfeld"
        return InfoPanelData(kind: .starPopulation, subtitle: sub, starCount: n, grid: grid, rowLabels: magnitudeRows.map { $0.label })
    }

    /// Größter benannter Krater und Bildmaßstab
    public static func moonScale(kmPerPixel: Double, objects: [FoundObject]) -> InfoPanelData? {
        guard kmPerPixel > 0 else { return nil }
        let craters = objects.filter { $0.type == .moonCrater && $0.number == nil }
        guard let big = craters.max(by: { $0.radius < $1.radius }) else { return nil }
        return InfoPanelData(kind: .moonScale, subtitle: "Maßstab dieses Fotos", kmPerPixel: kmPerPixel,
                             craterName: big.info.title, craterDiameterKm: 2 * big.radius * kmPerPixel)
    }
}

/// Umriss einer Stadt, Insel oder eines Landes für den Größenvergleich (Natural Earth, gemeinfrei)
public struct ComparisonRegion: Codable, Sendable, Equatable {
    public var name: String
    public var kind: String
    public var widthKm: Double
    public var heightKm: Double
    public var areaKm2: Double
    /// Umriss in km um die Mitte (x Ost, y Nord)
    public var points: [[Double]]
}

public enum ComparisonRegions {
    private struct File: Codable { var regions: [ComparisonRegion] }
    nonisolated(unsafe) private static var cached: [ComparisonRegion]?

    public static func all() -> [ComparisonRegion] {
        if let c = cached { return c }
        var list: [ComparisonRegion] = []
        if let u = ResourceLocator.catalogURL("comparison_regions.json"), let d = try? Data(contentsOf: u),
           let f = try? JSONDecoder().decode(File.self, from: d) { list = f.regions }
        cached = list
        return list
    }

    /// Region, deren größere Ausdehnung bei `pointsPerKm` am besten zu `target` Punkten passt (höchstens `maxPoints`)
    public static func best(pointsPerKm: Double, target: Double, maxPoints: Double) -> ComparisonRegion? {
        let list = all()
        guard pointsPerKm > 0, !list.isEmpty else { return nil }
        func size(_ r: ComparisonRegion) -> Double { max(r.widthKm, r.heightKm) * pointsPerKm }
        let fitting = list.filter { size($0) <= maxPoints }
        let pool = fitting.isEmpty ? [list.min { size($0) < size($1) }!] : fitting
        return pool.min { abs(log(size($0) / target)) < abs(log(size($1) / target)) }
    }
}
