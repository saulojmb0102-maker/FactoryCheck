import UIKit
import SwiftUI
import simd

/// Transformación plano -> pantalla/PDF (origen arriba-izquierda, Y hacia abajo)
struct MapTransform {
    let lo: SIMD2<Float>
    let s: CGFloat
    let padX: CGFloat
    let padY: CGFloat
    let height: CGFloat

    init(lo: SIMD2<Float>, hi: SIMD2<Float>, size: CGSize) {
        let w = max(hi.x - lo.x, 0.001), h = max(hi.y - lo.y, 0.001)
        s = CGFloat(min(Float(size.width) / w, Float(size.height) / h)) * 0.94
        padX = (size.width - CGFloat(w) * s) / 2
        padY = (size.height - CGFloat(h) * s) / 2
        self.lo = lo
        height = size.height
    }
    func map(_ p: SIMD2<Float>) -> CGPoint {
        CGPoint(x: CGFloat(p.x - lo.x) * s + padX,
                y: height - (CGFloat(p.y - lo.y) * s + padY))
    }
    func inverse(_ pt: CGPoint) -> SIMD2<Float> {
        let px: Float = Float((pt.x - padX) / s) + lo.x
        let py: Float = Float((height - pt.y - padY) / s) + lo.y
        return SIMD2<Float>(px, py)
    }
}

enum PlanStyle {
    static func color(_ layer: String) -> UIColor {
        let L = layer.uppercased()
        let evac = ["EVAC", "SALIDA", "EXIT", "RUTA"]
        let fire = ["EXTINT", "PCI", "FIRE"]
        for k in evac where L.contains(k) { return UIColor.systemGreen }
        for k in fire where L.contains(k) { return UIColor.systemRed }
        return UIColor.gray
    }
}

enum PDFReport {
    static func loadPhoto(_ f: Finding) -> UIImage? {
        guard let n = f.photo else { return nil }
        return UIImage(contentsOfFile: ARViewModel.photosDir.appendingPathComponent(n).path)
    }

    private static func drawPlan(_ cg: CGContext, _ ents: [PlanEntity], _ tf: MapTransform, line: CGFloat) {
        for e in ents {
            guard let first = e.points.first else { continue }
            cg.setStrokeColor(PlanStyle.color(e.layer).cgColor)
            cg.setLineWidth(line)
            cg.beginPath()
            cg.move(to: tf.map(first))
            for p in e.points.dropFirst() { cg.addLine(to: tf.map(p)) }
            cg.strokePath()
        }
    }

    private static func text(_ s: String, _ rect: CGRect, size: CGFloat, bold: Bool = false, color: UIColor = .black) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
            .foregroundColor: color
        ]
        (s as NSString).draw(in: rect, withAttributes: attrs)
    }

    static func make(plan: [PlanEntity], lo: SIMD2<Float>, hi: SIMD2<Float>,
                     findings: [Finding]) -> URL {
        let page = CGRect(x: 0, y: 0, width: 1191, height: 842)       // A3 apaisado
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("informe_\(stamp).pdf")
        let df = DateFormatter(); df.dateStyle = .short; df.timeStyle = .short

        try? UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { ctx in
            let cg = ctx.cgContext

            // ---- Página 1: plano con marcadores ----
            ctx.beginPage()
            text("Verificación de señalización y evacuación – plano final", CGRect(x: 40, y: 25, width: 900, height: 30), size: 20, bold: true)
            text("\(df.string(from: Date()))  ·  \(findings.count) hallazgos", CGRect(x: 40, y: 52, width: 600, height: 18), size: 11, color: .darkGray)

            let planRect = CGRect(x: 40, y: 80, width: 1111, height: 690)
            cg.saveGState()
            cg.translateBy(x: planRect.minX, y: planRect.minY)
            let tf = MapTransform(lo: lo, hi: hi, size: planRect.size)
            drawPlan(cg, plan, tf, line: 0.6)
            for f in findings {
                let c = tf.map(SIMD2(f.planX, f.planY))
                let col = UIColor(f.status.color)
                cg.setFillColor(col.cgColor)
                cg.fillEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
                cg.setStrokeColor(UIColor.white.cgColor); cg.setLineWidth(1.5)
                cg.strokeEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
                text(f.code, CGRect(x: c.x + 9, y: c.y - 7, width: 60, height: 14), size: 9, bold: true, color: col)
            }
            cg.restoreGState()

            // Leyenda
            var lx: CGFloat = 40
            for s in FindingStatus.allCases {
                cg.setFillColor(UIColor(s.color).cgColor)
                cg.fillEllipse(in: CGRect(x: lx, y: 790, width: 12, height: 12))
                text(s.label, CGRect(x: lx + 18, y: 789, width: 100, height: 16), size: 11)
                lx += 130
            }

            // ---- Páginas siguientes: fichas con foto (6 por página) ----
            let cols = 3, rows = 2
            let gap: CGFloat = 20
            let cw = (page.width - 80 - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let ch = (page.height - 100 - gap * CGFloat(rows - 1)) / CGFloat(rows)

            for (i, f) in findings.enumerated() {
                let slot = i % (cols * rows)
                if slot == 0 {
                    ctx.beginPage()
                    text("Hallazgos con fotografía", CGRect(x: 40, y: 25, width: 600, height: 26), size: 18, bold: true)
                }
                let x = 40 + CGFloat(slot % cols) * (cw + gap)
                let y = 70 + CGFloat(slot / cols) * (ch + gap)
                let card = CGRect(x: x, y: y, width: cw, height: ch)
                cg.setStrokeColor(UIColor.lightGray.cgColor); cg.setLineWidth(0.8)
                cg.stroke(card)

                // Foto
                let photoRect = CGRect(x: x + 6, y: y + 6, width: cw - 12, height: ch * 0.55)
                if let img = loadPhoto(f) {
                    let ar = img.size.width / img.size.height
                    var w = photoRect.width, h = w / ar
                    if h > photoRect.height { h = photoRect.height; w = h * ar }
                    img.draw(in: CGRect(x: photoRect.midX - w / 2, y: photoRect.minY, width: w, height: h))
                } else {
                    text("(sin foto)", photoRect, size: 11, color: .gray)
                }

                // Texto
                let ty = photoRect.maxY + 8
                text("\(f.code) · \(f.status.label)", CGRect(x: x + 8, y: ty, width: cw - 150, height: 18),
                     size: 13, bold: true, color: UIColor(f.status.color))
                text(String(format: "X %.2f  Y %.2f  ·  altura %.2f m", f.planX, f.planY, f.heightM),
                     CGRect(x: x + 8, y: ty + 20, width: cw - 150, height: 14), size: 9, color: .darkGray)
                text(df.string(from: f.date), CGRect(x: x + 8, y: ty + 34, width: cw - 150, height: 14), size: 9, color: .darkGray)
                text(f.note, CGRect(x: x + 8, y: ty + 52, width: cw - 150, height: ch - (ty - y) - 58), size: 10)

                // Mini-plano de localización
                let mini = CGRect(x: x + cw - 138, y: ty, width: 130, height: ch - (ty - y) - 8)
                cg.saveGState()
                cg.translateBy(x: mini.minX, y: mini.minY)
                cg.clip(to: CGRect(origin: .zero, size: mini.size))
                let mtf = MapTransform(lo: lo, hi: hi, size: mini.size)
                drawPlan(cg, plan, mtf, line: 0.3)
                let c = mtf.map(SIMD2(f.planX, f.planY))
                cg.setFillColor(UIColor(f.status.color).cgColor)
                cg.fillEllipse(in: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                cg.restoreGState()
                cg.setStrokeColor(UIColor.lightGray.cgColor)
                cg.stroke(mini)
            }
        }
        return url
    }
}
