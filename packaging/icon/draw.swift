// Draws the app icon's layers at 1024 px: a frame of 35mm film holding a lens lit by a darkroom safelight.
import AppKit
let S = 1024.0, C = CGPoint(x: 512, y: 512), space = CGColorSpace(name: CGColorSpace.displayP3)!
func col(_ h: Int, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [Double(h >> 16 & 255) / 255, Double(h >> 8 & 255) / 255, Double(h & 255) / 255, a])! }
func grad(_ s: [(Double, CGColor)]) -> CGGradient { CGGradient(colorsSpace: space, colors: s.map { $0.1 } as CFArray, locations: s.map { CGFloat($0.0) })! }
func circle(_ r: Double, _ c: CGPoint = C) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r) }
func layer(_ name: String, _ body: (CGContext) -> Void) {
    let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true); c.interpolationQuality = .high; body(c)
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: name) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
}
func ring(_ c: CGContext, _ outer: Double, _ inner: Double, _ paint: () -> Void) {
    c.saveGState(); c.addEllipse(in: circle(outer)); c.addEllipse(in: circle(inner)); c.clip(using: .evenOdd); paint(); c.restoreGState()
}
func metal(_ c: CGContext, _ dark: Int, _ mid: Int, _ light: Int) { // brushed highlight at upper left, its echo at lower right
    let stops: [(Double, Int)] = [(0, mid), (0.09, dark), (0.26, dark), (0.375, light), (0.49, dark), (0.74, dark), (0.875, mid), (1, mid)]
    c.setShouldAntialias(false)
    for k in 0..<1440 {
        let t = Double(k) / 1440, n = stops.firstIndex { $0.0 > t }!, (t0, a) = stops[n - 1], (t1, b) = stops[n]
        var f = (t - t0) / (t1 - t0); f = f * f * (3 - 2 * f)
        func mix(_ sh: Int) -> Int { Int(Double(a >> sh & 255) * (1 - f) + Double(b >> sh & 255) * f) << sh }
        c.move(to: C); c.addArc(center: C, radius: 700, startAngle: t * 2 * .pi, endAngle: (t + 1.6 / 1440) * 2 * .pi, clockwise: false); c.closePath()
        c.setFillColor(col(mix(16) | mix(8) | mix(0))); c.fillPath()
    }
    c.setShouldAntialias(true)
}

layer("film.png") { c in // sprocket holes, seen as darker openings with a lit lower lip
    for row in [0, 1] { for i in 0..<5 {
        let w = 88.0, h = 62.0, x = 512 + (Double(i) - 2) * 158 - w / 2, y = row == 0 ? 42.0 : S - 42 - h
        let p = CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: 19, cornerHeight: 19, transform: nil)
        c.addPath(p.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 1)); c.setFillColor(col(0xffffff, 0.10)); c.fillPath()
        c.addPath(p); c.setFillColor(col(0x070707)); c.fillPath()
    } }
}

layer("lens.png") { c in
    // Barrel
    ring(c, 372, 318) { metal(c, 0x17171a, 0x4a4a4e, 0xb9b9bd) }
    ring(c, 372, 367) { metal(c, 0x55555a, 0x8a8a90, 0xf2f2f4) }
    ring(c, 332, 300) { // fine grip
        c.setFillColor(col(0x0c0c0d)); c.fill(circle(340))
        for i in 0..<180 { let a = Double(i) * .pi / 90, light = 0.10 + 0.30 * pow(max(0, cos(a - 2.36)), 3)
            c.setStrokeColor(col(0xffffff, light)); c.setLineWidth(3.4)
            c.move(to: CGPoint(x: 512 + 303 * cos(a), y: 512 + 303 * sin(a))); c.addLine(to: CGPoint(x: 512 + 329 * cos(a), y: 512 + 329 * sin(a))); c.strokePath() }
    }
    ring(c, 300, 292) { metal(c, 0x2a2a2d, 0x6a6a70, 0xe6e6ea) }
    // Black funnel down to the glass, with its machined steps
    c.saveGState(); c.addEllipse(in: circle(292)); c.clip()
    c.drawLinearGradient(grad([(0, col(0x050506)), (1, col(0x2c2c30))]), start: CGPoint(x: 300, y: 760), end: CGPoint(x: 720, y: 230), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    for r in stride(from: 282.0, to: 236, by: -11) { c.setStrokeColor(col(0x000000, 0.55)); c.setLineWidth(4); c.strokeEllipse(in: circle(r)); c.setStrokeColor(col(0xffffff, 0.07)); c.setLineWidth(1.5); c.strokeEllipse(in: circle(r - 3.5)) }
    c.restoreGState()
    // Glass
    c.saveGState(); c.addEllipse(in: circle(232)); c.clip()
    c.setFillColor(col(0x0a0506)); c.fill(circle(232))
    // Nine aperture blades. Each edge runs on past the opening, as the real ones do.
    let n = 9, R = 138.0
    func corner(_ i: Int) -> CGPoint { let a = Double(i) * 2 * .pi / Double(n) + 0.2; return CGPoint(x: 512 + R * cos(a), y: 512 + R * sin(a)) }
    func past(_ i: Int) -> CGPoint { let a = corner(i), b = corner(i + 1), d = hypot(b.x - a.x, b.y - a.y); return CGPoint(x: b.x + (b.x - a.x) / d * 420, y: b.y + (b.y - a.y) / d * 420) }
    for i in 0..<n {
        let b = corner(i + 1), e = corner(i + 2), t = atan2(Double(b.y + e.y) / 2 - 512, Double(b.x + e.x) / 2 - 512)
        let p = CGMutablePath(); p.move(to: b); p.addLine(to: past(i)); p.addLine(to: past(i + 1)); p.addLine(to: e); p.closeSubpath()
        let l = 0.5 + 0.5 * cos(t - 2.2)
        func grey(_ x: Double) -> CGColor { let v = Int(x * 255); return col(v << 16 | v << 8 | min(v + 3, 255)) }
        c.saveGState(); c.addPath(p); c.clip()
        c.drawLinearGradient(grad([(0, grey(0.30 + 0.22 * l)), (0.45, grey(0.16 + 0.12 * l)), (1, grey(0.07))]), start: CGPoint(x: (b.x + e.x) / 2, y: (b.y + e.y) / 2), end: CGPoint(x: 512 + 236 * cos(t + 0.4), y: 512 + 236 * sin(t + 0.4)), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    for i in 0..<n {
        let b = corner(i + 1)
        c.move(to: b); c.addLine(to: past(i)); c.setStrokeColor(col(0x000000, 0.8)); c.setLineWidth(6); c.strokePath()
        c.move(to: CGPoint(x: b.x + 2, y: b.y + 2)); c.addLine(to: CGPoint(x: past(i).x + 2, y: past(i).y + 2)); c.setStrokeColor(col(0xffffff, 0.16)); c.setLineWidth(2); c.strokePath()
    }
    // Through the opening: last light over hills
    let hole = CGMutablePath(); hole.move(to: corner(0)); for i in 1..<n { hole.addLine(to: corner(i)) }; hole.closeSubpath()
    c.saveGState(); c.addPath(hole); c.clip()
    c.drawLinearGradient(grad([(0, col(0xffe9b8)), (0.30, col(0xffb04a)), (0.62, col(0xf0602c)), (1, col(0xa6283a))]), start: CGPoint(x: 512, y: 462), end: CGPoint(x: 512, y: 650), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let sun = CGPoint(x: 552, y: 506)
    c.drawRadialGradient(grad([(0, col(0xfff6d8, 0.95)), (0.3, col(0xffe2a0, 0.55)), (1, col(0xffc060, 0))]), startCenter: sun, startRadius: 0, endCenter: sun, endRadius: 88, options: [])
    c.setFillColor(col(0xfffaf0)); c.fillEllipse(in: circle(25, sun))
    func hills(_ pts: [(Double, Double)], _ top: Int, _ bottom: Int) {
        let p = CGMutablePath(); p.move(to: CGPoint(x: 360, y: 360)); p.addLine(to: CGPoint(x: 360, y: pts[0].1))
        for k in 1..<pts.count { let a = pts[k - 1], b = pts[k], m = (a.0 + b.0) / 2; p.addCurve(to: CGPoint(x: b.0, y: b.1), control1: CGPoint(x: m, y: a.1), control2: CGPoint(x: m, y: b.1)) }
        p.addLine(to: CGPoint(x: 664, y: 360)); p.closeSubpath()
        c.saveGState(); c.addPath(p); c.clip(); c.drawLinearGradient(grad([(0, col(top)), (1, col(bottom))]), start: CGPoint(x: 512, y: 510), end: CGPoint(x: 512, y: 380), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]); c.restoreGState()
    }
    hills([(360, 470), (430, 512), (505, 468), (580, 488), (664, 470)], 0xb4452f, 0x7a2430)
    hills([(360, 430), (420, 446), (500, 424), (590, 462), (664, 440)], 0x5c1f2c, 0x24101a)
    c.setStrokeColor(col(0x000000, 0.5)); c.setLineWidth(10); c.addPath(hole); c.strokePath()
    c.restoreGState()
    c.addPath(hole); c.setStrokeColor(col(0x050505)); c.setLineWidth(3); c.strokePath()
    // Coated-glass reflections: a soft window at upper left, a cool ghost at lower right
    c.saveGState(); c.addEllipse(in: circle(216)); c.addEllipse(in: circle(212, CGPoint(x: 548, y: 470))); c.clip(using: .evenOdd)
    c.addEllipse(in: circle(216)); c.clip()
    c.drawLinearGradient(grad([(0, col(0xffffff, 0.55)), (1, col(0xb9c8ff, 0.0))]), start: CGPoint(x: 350, y: 690), end: CGPoint(x: 520, y: 480), options: []); c.restoreGState()
    c.drawRadialGradient(grad([(0, col(0x6a7dff, 0.30)), (1, col(0x5a3cff, 0))]), startCenter: CGPoint(x: 612, y: 400), startRadius: 0, endCenter: CGPoint(x: 612, y: 400), endRadius: 92, options: [])
    c.drawRadialGradient(grad([(0, col(0xffffff, 0.95)), (0.35, col(0xffffff, 0.5)), (1, col(0xffffff, 0))]), startCenter: CGPoint(x: 418, y: 624), startRadius: 0, endCenter: CGPoint(x: 418, y: 624), endRadius: 36, options: [])
    c.restoreGState()
    c.setStrokeColor(col(0x000000, 0.85)); c.setLineWidth(6); c.strokeEllipse(in: circle(233))
}
