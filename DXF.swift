import Foundation
import simd

struct PlanEntity {
    let layer: String
    let points: [SIMD2<Float>]
}

/// Lector DXF mínimo (ASCII): LINE, LWPOLYLINE, CIRCLE, ARC dentro de ENTITIES.
/// No expande bloques (INSERT): hacer EXPLODE/BURST en CAD antes de exportar.
enum DXFParser {
    typealias Pair = (code: Int, value: String)

    static func parse(_ text: String) -> [PlanEntity] {
        let lines = text.components(separatedBy: .newlines)
        var pairs: [Pair] = []
        var i = 0
        while i + 1 < lines.count {
            if let c = Int(lines[i].trimmingCharacters(in: .whitespaces)) {
                pairs.append((c, lines[i + 1].trimmingCharacters(in: .whitespaces)))
            }
            i += 2
        }

        var out: [PlanEntity] = []
        var inEntities = false
        var type = ""
        var current: [Pair] = []

        func flush() {
            if !type.isEmpty, let e = build(type, current) { out.append(contentsOf: e) }
            current = []; type = ""
        }

        for (c, v) in pairs {
            if c == 0 {
                flush()
                if v == "ENDSEC" { inEntities = false }
                else if v == "EOF" { break }
                else if v != "SECTION" && inEntities { type = v }
            } else if c == 2 && v == "ENTITIES" && type.isEmpty {
                inEntities = true
            } else if inEntities && !type.isEmpty {
                current.append((c, v))
            }
        }
        flush()
        return out
    }

    private static func build(_ type: String, _ g: [Pair]) -> [PlanEntity]? {
        func f(_ c: Int) -> Float? { g.first { $0.code == c }.flatMap { Float($0.value) } }
        let layer = g.first { $0.code == 8 }?.value ?? "0"

        switch type {
        case "LINE":
            guard let x1 = f(10), let y1 = f(20), let x2 = f(11), let y2 = f(21) else { return nil }
            return [PlanEntity(layer: layer, points: [SIMD2(x1, y1), SIMD2(x2, y2)])]

        case "LWPOLYLINE":
            var pts: [SIMD2<Float>] = []
            var cx: Float?
            for (c, v) in g {
                if c == 10 { cx = Float(v) }
                else if c == 20, let x = cx, let y = Float(v) { pts.append(SIMD2(x, y)); cx = nil }
            }
            let flag = Int(g.first { $0.code == 70 }?.value ?? "0") ?? 0
            if flag & 1 == 1, let first = pts.first { pts.append(first) }
            return pts.count >= 2 ? [PlanEntity(layer: layer, points: pts)] : nil

        case "CIRCLE":
            guard let cx = f(10), let cy = f(20), let r = f(40) else { return nil }
            return [PlanEntity(layer: layer, points: arc(cx, cy, r, 0, 360, 24))]

        case "ARC":
            guard let cx = f(10), let cy = f(20), let r = f(40),
                  let a0 = f(50), var a1 = f(51) else { return nil }
            if a1 <= a0 { a1 += 360 }
            return [PlanEntity(layer: layer, points: arc(cx, cy, r, a0, a1, 16))]

        default:
            return nil
        }
    }

    private static func arc(_ cx: Float, _ cy: Float, _ r: Float,
                            _ a0: Float, _ a1: Float, _ n: Int) -> [SIMD2<Float>] {
        var pts: [SIMD2<Float>] = []
        for k in 0...n {
            let t: Float = Float(k) / Float(n)
            let deg: Float = a0 + (a1 - a0) * t
            let a: Float = deg * Float.pi / 180
            let x: Float = cx + r * cos(a)
            let y: Float = cy + r * sin(a)
            pts.append(SIMD2<Float>(x, y))
        }
        return pts
    }
}
