import SwiftUI
import AppKit
import SkyReaderCore

/// Zeichnet die Infotafel (Sternpopulation bzw. Mondmaßstab) in einen CGContext mit Ursprung oben links.
/// Wird für die Anzeige im Analysebild und für den Export verwendet.
enum InfoPanelRenderer {
    /// Grundgröße in Punkten (bei Einheit u = 1)
    static func baseSize(_ kind: InfoPanelData.Kind) -> CGSize {
        kind == .starPopulation ? CGSize(width: 300, height: 192) : CGSize(width: 262, height: 176)
    }

    /// Tafelgröße für eine verfügbare Breite (höchstens Grundgröße)
    static func size(for kind: InfoPanelData.Kind, maxWidth: CGFloat) -> CGSize {
        let b = baseSize(kind)
        let u = max(0.55, min(1, maxWidth / b.width))
        return CGSize(width: b.width * u, height: b.height * u)
    }

    /// - pointsPerImagePixel: Zielpunkte je Pixel des Originalbilds (für den Mondmaßstab)
    static func draw(_ data: InfoPanelData, in ctx: CGContext, rect: CGRect, pointsPerImagePixel: CGFloat, showGrip: Bool = true) {
        let u = rect.width / baseSize(data.kind).width
        // Hintergrund im Stil der App
        let bg = CGPath(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: 12 * u, cornerHeight: 12 * u, transform: nil)
        ctx.saveGState()
        ctx.addPath(bg); ctx.setFillColor(NSColor(Theme.panel).withAlphaComponent(0.96).cgColor); ctx.fillPath()
        ctx.addPath(bg); ctx.setStrokeColor(NSColor(Theme.divider).cgColor); ctx.setLineWidth(max(1, 1.5 * u)); ctx.strokePath()
        ctx.restoreGState()
        let title = data.kind == .starPopulation ? "Sternpopulation" : "Größenvergleich"
        text(title, at: CGPoint(x: rect.minX + 13 * u, y: rect.minY + 9 * u), size: 13 * u, weight: .semibold, color: Theme.textPrimary, ctx: ctx)
        // Griff zum Verschieben (nur in der App, nicht im Export)
        if showGrip {
            let gx = rect.maxX - 22 * u, gy = rect.minY + 12 * u
            ctx.setFillColor(NSColor(Theme.textSecondary).cgColor)
            for i in 0..<3 { for j in 0..<2 { ctx.fillEllipse(in: CGRect(x: gx + CGFloat(j) * 5.5 * u, y: gy + CGFloat(i) * 4.6 * u, width: 2.4 * u, height: 2.4 * u)) } }
        }
        switch data.kind {
        case .starPopulation: drawStars(data, ctx: ctx, rect: rect, u: u)
        case .moonScale: drawMoonScale(data, ctx: ctx, rect: rect, u: u, pointsPerImagePixel: pointsPerImagePixel)
        }
    }

    // MARK: Sternpopulation – 3D-Balken (Farbe × Helligkeit)

    static let classColors: [NSColor] = [
        NSColor(red: 0.47, green: 0.63, blue: 1.00, alpha: 1), NSColor(red: 0.69, green: 0.78, blue: 1.00, alpha: 1),
        NSColor(red: 0.93, green: 0.94, blue: 0.98, alpha: 1), NSColor(red: 1.00, green: 0.89, blue: 0.59, alpha: 1),
        NSColor(red: 1.00, green: 0.71, blue: 0.43, alpha: 1), NSColor(red: 0.98, green: 0.49, blue: 0.37, alpha: 1),
    ]

    static func drawStars(_ d: InfoPanelData, ctx: CGContext, rect: CGRect, u: CGFloat) {
        let nf = NumberFormatter(); nf.locale = Locale(identifier: "de_DE"); nf.numberStyle = .decimal
        let sub = "\(d.subtitle) · \(nf.string(from: NSNumber(value: d.starCount)) ?? "\(d.starCount)") Sterne"
        text(sub, at: CGPoint(x: rect.minX + 13 * u, y: rect.minY + 27 * u), size: 9.2 * u, weight: .regular,
             color: Theme.textSecondary, ctx: ctx, maxWidth: rect.width - 40 * u)
        let ox = rect.minX + 18 * u, oy = rect.maxY - 40 * u      // vordere linke Bodenecke
        let cx = 27.7 * u, dzx = 23 * u, dzy = -21.5 * u          // Spaltenabstand, Versatz je Reihe nach hinten
        let bw = 13 * u, bdx = 5.4 * u, bdy = -4.6 * u            // Balkenbreite und -tiefe
        let hmax = 60 * u
        let rows = d.grid.count, cols = InfoPanelBuilder.spectralClasses.count
        // Höhe = Anteil der Farbe innerhalb ihrer Helligkeitsreihe (die schwachen Sterne sind sonst um ein Vielfaches häufiger)
        let shares: [[CGFloat]] = d.grid.map { row in
            let sum = CGFloat(max(1, row.reduce(0, +)))
            return row.map { CGFloat($0) / sum }
        }
        let vmax = max(0.01, shares.flatMap { $0 }.max() ?? 1)
        // Bodenraster
        ctx.setStrokeColor(NSColor(Theme.divider).cgColor); ctx.setLineWidth(max(0.6, 0.8 * u))
        for r in 0...rows {
            ctx.move(to: CGPoint(x: ox + CGFloat(r) * dzx - 5 * u, y: oy + CGFloat(r) * dzy))
            ctx.addLine(to: CGPoint(x: ox + CGFloat(cols) * cx + CGFloat(r) * dzx - 5 * u, y: oy + CGFloat(r) * dzy))
        }
        for c in 0...cols {
            ctx.move(to: CGPoint(x: ox + CGFloat(c) * cx - 5 * u, y: oy))
            ctx.addLine(to: CGPoint(x: ox + CGFloat(c) * cx - 5 * u + CGFloat(rows) * dzx, y: oy + CGFloat(rows) * dzy))
        }
        ctx.strokePath()
        // Balken: hintere Reihen zuerst (Zeile 0 = hell = vorne)
        for r in stride(from: rows - 1, through: 0, by: -1) {
            for c in 0..<cols {
                let h = hmax * shares[r][c] / vmax
                let bx = ox + CGFloat(c) * cx + CGFloat(r) * dzx, by = oy + CGFloat(r) * dzy - 3 * u
                let dim: CGFloat = [1.0, 0.86, 0.74][min(r, 2)]
                let col = classColors[c]
                func shade(_ f: CGFloat) -> CGColor {
                    NSColor(red: min(1, col.redComponent * f * dim), green: min(1, col.greenComponent * f * dim),
                            blue: min(1, col.blueComponent * f * dim), alpha: 1).cgColor
                }
                poly(ctx, [CGPoint(x: bx + bw, y: by), CGPoint(x: bx + bw + bdx, y: by + bdy), CGPoint(x: bx + bw + bdx, y: by + bdy - h), CGPoint(x: bx + bw, y: by - h)], shade(0.55))
                poly(ctx, [CGPoint(x: bx, y: by), CGPoint(x: bx + bw, y: by), CGPoint(x: bx + bw, y: by - h), CGPoint(x: bx, y: by - h)], shade(0.85))
                poly(ctx, [CGPoint(x: bx, y: by - h), CGPoint(x: bx + bw, y: by - h), CGPoint(x: bx + bw + bdx, y: by + bdy - h), CGPoint(x: bx + bdx, y: by + bdy - h)], shade(1.08))
            }
        }
        // Beschriftungen
        for (c, name) in InfoPanelBuilder.spectralClasses.enumerated() {
            textCentered(name, x: ox + CGFloat(c) * cx + bw / 2, y: oy + 3 * u, size: 8.5 * u, weight: .medium, color: Theme.textSecondary, ctx: ctx)
        }
        textCentered("blau", x: ox + bw / 2, y: oy + 13 * u, size: 7.6 * u, weight: .regular, color: Theme.textSecondary, ctx: ctx)
        textCentered("rot", x: ox + CGFloat(cols - 1) * cx + bw / 2, y: oy + 13 * u, size: 7.6 * u, weight: .regular, color: Theme.textSecondary, ctx: ctx)
        for (r, label) in d.rowLabels.enumerated() {
            let n = r < d.grid.count ? d.grid[r].reduce(0, +) : 0
            text("\(label) (\(n))", at: CGPoint(x: ox + CGFloat(cols) * cx + CGFloat(r) * dzx - 3 * u, y: oy + CGFloat(r) * dzy - 9 * u),
                 size: 8.5 * u, weight: .regular, color: Theme.textSecondary, ctx: ctx)
        }
        text("Farben: Tycho-2 (B−V) · ca. 90 % Wasserstofffusion", at: CGPoint(x: rect.minX + 13 * u, y: rect.maxY - 15 * u),
             size: 8 * u, weight: .regular, color: Theme.textSecondary, ctx: ctx, maxWidth: rect.width - 26 * u)
    }

    // MARK: Mondmaßstab – Stadt/Region im Maßstab des Fotos

    static func drawMoonScale(_ d: InfoPanelData, ctx: CGContext, rect: CGRect, u: CGFloat, pointsPerImagePixel: CGFloat) {
        let ppk = pointsPerImagePixel / CGFloat(d.kmPerPixel)          // Punkte je km im Foto
        let area = CGRect(x: rect.minX + 10 * u, y: rect.minY + 40 * u, width: 132 * u, height: rect.height - 72 * u)
        let lim = min(area.width, area.height)
        guard let reg = ComparisonRegions.best(pointsPerKm: Double(ppk), target: Double(lim * 0.75), maxPoints: Double(lim)) else { return }
        // passt die Region nicht in die Tafel, wird sie verkleinert (und so gekennzeichnet)
        let regSize = CGFloat(max(reg.widthKm, reg.heightKm)) * ppk
        let k = regSize > lim ? ppk * lim / regSize : ppk
        let reduced = regSize > lim
        text("\(reg.name) im Maßstab dieses Fotos" + (reduced ? " (verkleinert)" : ""), at: CGPoint(x: rect.minX + 13 * u, y: rect.minY + 27 * u),
             size: 9.2 * u, weight: .regular, color: Theme.textSecondary, ctx: ctx, maxWidth: rect.width - 40 * u)
        let c = CGPoint(x: area.midX, y: area.midY)
        let path = CGMutablePath()
        for (i, p) in reg.points.enumerated() where p.count == 2 {
            let q = CGPoint(x: c.x + CGFloat(p[0]) * k, y: c.y - CGFloat(p[1]) * k)
            if i == 0 { path.move(to: q) } else { path.addLine(to: q) }
        }
        path.closeSubpath()
        ctx.saveGState()
        ctx.addPath(path); ctx.setFillColor(NSColor(Theme.accent).withAlphaComponent(0.28).cgColor); ctx.fillPath()
        ctx.addPath(path); ctx.setStrokeColor(NSColor(Theme.glow).cgColor); ctx.setLineWidth(max(1, 1.5 * u)); ctx.setLineJoin(.round); ctx.strokePath()
        ctx.restoreGState()
        let drawnW = CGFloat(reg.widthKm) * k
        if drawnW > 42 * u {
            textCentered(reg.name, x: c.x, y: c.y - 6 * u, size: 10 * u, weight: .medium, color: Theme.textPrimary, ctx: ctx)
        }
        // Maßstabsleiste (runde Länge, 22–60 Punkte)
        let nice: [Double] = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000]
        let km = nice.first { CGFloat($0) * k >= 22 * u } ?? 1000
        let L = CGFloat(km) * k
        let sy = rect.maxY - 22 * u, sx = c.x - L / 2
        ctx.setStrokeColor(NSColor(Theme.accent).cgColor); ctx.setLineWidth(max(1, 1.5 * u))
        ctx.move(to: CGPoint(x: sx, y: sy)); ctx.addLine(to: CGPoint(x: sx + L, y: sy))
        ctx.move(to: CGPoint(x: sx, y: sy - 3 * u)); ctx.addLine(to: CGPoint(x: sx, y: sy + 3 * u))
        ctx.move(to: CGPoint(x: sx + L, y: sy - 3 * u)); ctx.addLine(to: CGPoint(x: sx + L, y: sy + 3 * u))
        ctx.strokePath()
        textCentered(String(format: "%.0f km", km), x: c.x, y: sy + 4 * u, size: 8 * u, weight: .regular, color: Theme.textSecondary, ctx: ctx)
        // Angaben
        let tx = rect.minX + 150 * u, tw = rect.maxX - tx - 10 * u
        var y = rect.minY + 46 * u
        func line(_ s: String, _ size: CGFloat, _ w: NSFont.Weight, _ col: Color, _ gap: CGFloat) {
            text(s, at: CGPoint(x: tx, y: y), size: size * u, weight: w, color: col, ctx: ctx, maxWidth: tw); y += gap * u
        }
        line("Größter Krater", 8.5, .regular, Theme.textSecondary, 11)
        line(d.craterName, 11, .medium, Theme.textPrimary, 14)
        line(String(format: "Ø %.0f km", d.craterDiameterKm), 11, .medium, Theme.textPrimary, 20)
        line("\(reg.name) (\(reg.kind))", 8.5, .regular, Theme.textSecondary, 11)
        line(String(format: "ca. %.0f km", reg.widthKm), 11, .medium, Theme.textPrimary, 20)
        let ratio = Double.pi * pow(d.craterDiameterKm / 2, 2) / max(reg.areaKm2, 1)
        let sentence: String
        if ratio >= 1.5 { sentence = "\(reg.name) passt gut \(Int(ratio))× in \(d.craterName)" }
        else if ratio >= 0.7 { sentence = "\(reg.name) ist etwa so groß wie \(d.craterName)" }
        else { sentence = "\(d.craterName) passt gut \(Int(1 / ratio))× in \(reg.name)" }
        text(sentence, at: CGPoint(x: tx, y: y), size: 9 * u, weight: .regular, color: Theme.textPrimary, ctx: ctx, maxWidth: tw, lines: 3)
    }

    // MARK: Hilfen

    static func poly(_ ctx: CGContext, _ p: [CGPoint], _ c: CGColor) {
        ctx.setFillColor(c); ctx.beginPath(); ctx.addLines(between: p); ctx.closePath(); ctx.fillPath()
    }

    static func attrs(_ size: CGFloat, _ weight: NSFont.Weight, _ color: Color) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: max(5, size), weight: weight), .foregroundColor: NSColor(color)]
    }

    static func text(_ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight, color: Color, ctx: CGContext,
                     maxWidth: CGFloat? = nil, lines: Int = 1) {
        let a = NSAttributedString(string: s, attributes: attrs(size, weight, color))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        if let w = maxWidth {
            let h = ceil(size * 1.25) * CGFloat(lines)
            a.draw(with: CGRect(x: p.x, y: p.y, width: w, height: h),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        } else {
            a.draw(at: p)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    static func textCentered(_ s: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: Color, ctx: CGContext) {
        let w = NSAttributedString(string: s, attributes: attrs(size, weight, color)).size().width
        text(s, at: CGPoint(x: x - w / 2, y: y), size: size, weight: weight, color: color, ctx: ctx)
    }

    /// Tafel-Rechteck in einer Ecke (0 oben links, 1 oben rechts, 2 unten links, 3 unten rechts)
    static func frame(corner: Int, size: CGSize, in area: CGRect, margin: CGFloat) -> CGRect {
        let x = corner % 2 == 0 ? area.minX + margin : area.maxX - margin - size.width
        let y = corner < 2 ? area.minY + margin : area.maxY - margin - size.height
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

/// Infotafel im Analysebild: per Griff verschiebbar, rastet in einer der vier Ecken des sichtbaren Bildes ein.
struct InfoPanelOverlay: View {
    let data: InfoPanelData
    /// sichtbarer Bildbereich (Bild ∩ Ansicht)
    let area: CGRect
    /// Punkte je Pixel des Originalbilds (Zoomstufe)
    let pointsPerImagePixel: CGFloat
    @Binding var dragging: Bool
    @AppStorage("infoPanelCorner") private var corner = 3
    @State private var offset: CGSize = .zero

    var body: some View {
        let size = InfoPanelRenderer.size(for: data.kind, maxWidth: area.width * 0.36)
        let margin: CGFloat = 10
        let home = InfoPanelRenderer.frame(corner: corner, size: size, in: area, margin: margin)
        ZStack {
            if dragging {
                ForEach(0..<4, id: \.self) { c in
                    let f = InfoPanelRenderer.frame(corner: c, size: size, in: area, margin: margin)
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Theme.accent.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.accent.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                        .frame(width: f.width, height: f.height)
                        .position(x: f.midX, y: f.midY)
                        .allowsHitTesting(false)
                }
            }
            Canvas { ctx, sz in
                ctx.withCGContext { cg in
                    InfoPanelRenderer.draw(data, in: cg, rect: CGRect(origin: .zero, size: sz), pointsPerImagePixel: pointsPerImagePixel)
                }
            }
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(dragging ? 0.6 : 0.35), radius: dragging ? 14 : 6)
            .contentShape(Rectangle())
            .position(x: home.midX + offset.width, y: home.midY + offset.height)
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { v in dragging = true; offset = v.translation }
                    .onEnded { v in
                        let p = CGPoint(x: home.midX + v.translation.width, y: home.midY + v.translation.height)
                        let target = (0..<4).min { a, b in
                            let fa = InfoPanelRenderer.frame(corner: a, size: size, in: area, margin: margin)
                            let fb = InfoPanelRenderer.frame(corner: b, size: size, in: area, margin: margin)
                            return hypot(fa.midX - p.x, fa.midY - p.y) < hypot(fb.midX - p.x, fb.midY - p.y)
                        } ?? corner
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            corner = target
                            offset = .zero
                        }
                        dragging = false
                    }
            )
            .help("Infotafel – zum Verschieben ziehen, sie rastet in einer Ecke ein")
        }
    }
}
