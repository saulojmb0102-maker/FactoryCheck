import Foundation
import simd

struct PlanEntity {
    let layer: String
    let points: [SIMD2<Float>]
}

/// Transformación afín 2D: x' = a*x + c*y + tx ; y' = b*x + d*y + ty
private struct Xf {
    var a: Float = 1
    var b: Float = 0
    var c: Float = 0
    var d: Float = 1
    var tx: Float = 0
    var ty: Float = 0

    func apply(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let x: Float = a * p.x + c * p.y + tx
        let y: Float = b * p.x + d * p.y + ty
        return SIMD2<Float>(x, y)
    }

    /// Aplica self primero y luego o
    func then(_ o: Xf) -> Xf {
        var r = Xf()
        r.a = o.a * a + o.c * b
        r.b = o.b * a + o.d * b
        r.c = o.a * c + o.c * d
        r.d = o.b * c + o.d * d
        r.tx = o.a * tx + o.c * ty + o.tx
        r.ty = o.b * tx + o.d * ty + o.ty
        return r
    }
}

/// Lector DXF ASCII. Soporta: LINE, LWPOLYLINE, POLYLINE/VERTEX, CIRCLE, ARC, SPLINE (aprox.)
/// y expande bloques (INSERT) hasta 4 niveles. Ignora entidades del espacio papel.
enum DXFParser {
    typealias Pair = (code: Int, value: String)

    private struct Raw {
        var type: String
        var g: [Pair]
    }
    private struct Block {
        var base: SIMD2<Float>
        var raws: [Raw]
    }

    private static func val(_ g: [Pair], _ c: Int) -> String? {
        for p in g where p.code == c { return p.value }
        return nil
    }
    private static func num(_ g: [Pair], _ c: Int) -> Float? {
        if let s = val(g, c) { return Float(s) }
        return nil
    }

    static func parse(_ rawText: String) -> [PlanEntity] {
        let text = rawText.replacingOccurrences(of: "\u{FEFF}", with: "")
        // Character.isNewline trata "\r\n" como UN solo salto de línea
        let lines: [String] = text
            .split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
            .map { String($0).trimmingCharacters(in: .whitespaces) }

        var pairs: [Pair] = []
        var i = 0
        while i + 1 < lines.count {
            if let c = Int(lines[i]) { pairs.append((c, lines[i + 1])) }
            i += 2
        }

        var section = ""
        var expectSection = false
        var modelRaws: [Raw] = []
        var blocks: [String: Block] = [:]
        var curName: String?
        var curBlock = Block(base: SIMD2<Float>(0, 0), raws: [])
        var cur: Raw?

        func finish(_ r: Raw) {
            if section == "ENTITIES" {
                modelRaws.append(r)
            } else if section == "BLOCKS" {
                if r.type == "BLOCK" {
                    curName = val(r.g, 2)
                    let bx: Float = num(r.g, 10) ?? 0
                    let by: Float = num(r.g, 20) ?? 0
                    curBlock = Block(base: SIMD2<Float>(bx, by), raws: [])
                } else if r.type == "ENDBLK" {
                    if let n = curName { blocks[n] = curBlock }
                    curName = nil
                } else if curName != nil {
                    curBlock.raws.append(r)
                }
            }
        }

        for p in pairs {
            if p.code == 0 {
                if let r = cur { finish(r); cur = nil }
                if p.value == "SECTION" { expectSection = true }
                else if p.value == "ENDSEC" { section = "" }
                else if p.value == "EOF" { break }
                else { cur = Raw(type: p.value, g: []) }
            } else if p.code == 2 && expectSection {
                section = p.value
                expectSection = false
            } else if cur != nil {
                cur!.g.append(p)
            }
        }
        if let r = cur { finish(r) }

        var out: [PlanEntity] = []
        expand(modelRaws, blocks, Xf(), "0", 0, &out)
        return out
    }

    private static func add(_ layer: String, _ pts: [SIMD2<Float>], _ xf: Xf, _ out: inout [PlanEntity]) {
        if pts.count < 2 { return }
        var t: [SIMD2<Float>] = []
        for p in pts { t.append(xf.apply(p)) }
        out.append(PlanEntity(layer: layer, points: t))
    }

    private static func expand(_ raws: [Raw], _ blocks: [String: Block], _ xf: Xf,
                               _ parentLayer: String, _ depth: Int, _ out: inout [PlanEntity]) {
        var i = 0
        while i < raws.count {
            let r = raws[i]
            i += 1
            if val(r.g, 67) == "1" { continue }          // espacio papel
            let layerRaw: String = val(r.g, 8) ?? "0"
            let layer: String = (layerRaw == "0") ? parentLayer : layerRaw

            switch r.type {
            case "LINE":
                if let x1 = num(r.g, 10), let y1 = num(r.g, 20), let x2 = num(r.g, 11), let y2 = num(r.g, 21) {
                    add(layer, [SIMD2<Float>(x1, y1), SIMD2<Float>(x2, y2)], xf, &out)
                }

            case "LWPOLYLINE":
                var pts: [SIMD2<Float>] = []
                var cx: Float? = nil
                for p in r.g {
                    if p.code == 10 { cx = Float(p.value) }
                    else if p.code == 20, let x = cx, let y = Float(p.value) {
                        pts.append(SIMD2<Float>(x, y))
                        cx = nil
                    }
                }
                let flag: Int = Int(val(r.g, 70) ?? "0") ?? 0
                if flag & 1 == 1, let f = pts.first { pts.append(f) }
                add(layer, pts, xf, &out)

            case "POLYLINE":
                var pts: [SIMD2<Float>] = []
                while i < raws.count && raws[i].type != "SEQEND" {
                    let v = raws[i]
                    if v.type == "VERTEX", let x = num(v.g, 10), let y = num(v.g, 20) {
                        pts.append(SIMD2<Float>(x, y))
                    }
                    i += 1
                }
                i += 1
                let flag: Int = Int(val(r.g, 70) ?? "0") ?? 0
                if flag & 1 == 1, let f = pts.first { pts.append(f) }
                add(layer, pts, xf, &out)

            case "CIRCLE":
                if let cx = num(r.g, 10), let cy = num(r.g, 20), let rad = num(r.g, 40) {
                    add(layer, arc(cx, cy, rad, 0, 360, 24), xf, &out)
                }

            case "ARC":
                if let cx = num(r.g, 10), let cy = num(r.g, 20), let rad = num(r.g, 40),
                   let a0 = num(r.g, 50), let a1v = num(r.g, 51) {
                    var a1: Float = a1v
                    if a1 <= a0 { a1 += 360 }
                    add(layer, arc(cx, cy, rad, a0, a1, 16), xf, &out)
                }

            case "SPLINE":
                // Usa puntos de ajuste (11/21) si existen; si no, puntos de control (10/20)
                var fit: [SIMD2<Float>] = []
                var ctl: [SIMD2<Float>] = []
                var fx: Float? = nil
                var kx: Float? = nil
                for p in r.g {
                    if p.code == 11 { fx = Float(p.value) }
                    else if p.code == 21, let x = fx, let y = Float(p.value) { fit.append(SIMD2<Float>(x, y)); fx = nil }
                    else if p.code == 10 { kx = Float(p.value) }
                    else if p.code == 20, let x = kx, let y = Float(p.value) { ctl.append(SIMD2<Float>(x, y)); kx = nil }
                }
                add(layer, fit.count >= 2 ? fit : ctl, xf, &out)

            case "INSERT":
                guard depth < 4, let name = val(r.g, 2), let blk = blocks[name] else { break }
                let ix: Float = num(r.g, 10) ?? 0
                let iy: Float = num(r.g, 20) ?? 0
                let sx: Float = num(r.g, 41) ?? 1
                let sy: Float = num(r.g, 42) ?? 1
                let rotDeg: Float = num(r.g, 50) ?? 0
                let rot: Float = rotDeg * Float.pi / 180
                let cs: Float = cos(rot)
                let sn: Float = sin(rot)
                var ins = Xf()
                ins.a = cs * sx
                ins.b = sn * sx
                ins.c = -sn * sy
                ins.d = cs * sy
                ins.tx = ix - (ins.a * blk.base.x + ins.c * blk.base.y)
                ins.ty = iy - (ins.b * blk.base.x + ins.d * blk.base.y)
                expand(blk.raws, blocks, ins.then(xf), layer, depth + 1, &out)

            default:
                break
            }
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
