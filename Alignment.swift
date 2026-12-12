import Foundation
import simd

/// Transformación plano (DXF, Y hacia arriba) -> mundo ARKit (plano XZ, Y vertical).
/// Se invierte Y del plano para que sea una rotación propia (sin espejo):
/// el "norte" del plano queda en -Z del mundo.
struct PlanAlignment {
    var scale: Float      // metros de mundo por unidad de plano
    var angle: Float
    var offset: SIMD2<Float>

    private static func flip(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(p.x, -p.y) }
    private static func rot(_ v: SIMD2<Float>, _ a: Float) -> SIMD2<Float> {
        SIMD2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a))
    }

    /// Calcula la alineación con dos puntos conocidos en ambos sistemas.
    init?(plan p1: SIMD2<Float>, _ p2: SIMD2<Float>,
          world w1: SIMD2<Float>, _ w2: SIMD2<Float>) {
        let q1 = Self.flip(p1), q2 = Self.flip(p2)
        let vp = q2 - q1, vw = w2 - w1
        let lp = simd_length(vp), lw = simd_length(vw)
        guard lp > 0.0001, lw > 1.5 else { return nil }   // QR separados al menos 1.5 m
        scale = lw / lp
        angle = atan2(vw.y, vw.x) - atan2(vp.y, vp.x)
        offset = w1 - Self.rot(q1 * scale, angle)
    }

    func toWorld(_ p: SIMD2<Float>) -> SIMD2<Float> {
        Self.rot(Self.flip(p) * scale, angle) + offset
    }
    func toPlan(_ w: SIMD2<Float>) -> SIMD2<Float> {
        Self.flip(Self.rot(w - offset, -angle) / scale)
    }
}
