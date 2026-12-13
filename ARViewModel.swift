import SwiftUI
import ARKit
import RealityKit
import Vision
import simd

final class ARViewModel: NSObject, ObservableObject, ARSessionDelegate {
    // Plano
    @Published var plan: [PlanEntity] = []
    @Published var boundsMin = SIMD2<Float>(0, 0)
    @Published var boundsMax = SIMD2<Float>(1, 1)
    // Estado de localización
    @Published var userPlan: SIMD2<Float>?
    @Published var heading = SIMD2<Float>(0, 1)
    @Published var seenQR: [String: SIMD2<Float>] = [:]
    @Published var status = "Importa el DXF y escanea 2 códigos QR"
    // Calibración sin QR
    @Published var calibMode = false
    @Published var calibPlanPoint: SIMD2<Float>?
    // Hallazgos
    @Published var findings: [Finding] = []
    @Published var pending: Finding?
    @Published var pendingPhoto: UIImage?

    weak var arView: ARView?
    var alignment: PlanAlignment?

    private var obs: [String: (world: SIMD2<Float>, plan: SIMD2<Float>, time: TimeInterval)] = [:]
    private var pendingWorld = SIMD3<Float>(0, 0, 0)
    private var floorY: Float?
    private var frameCount = 0
    private var manualPoints: [SIMD2<Float>] = []
    private var detecting = false
    private let queue = DispatchQueue(label: "qr.detect")

    // MARK: Archivos
    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var planURL: URL { docs.appendingPathComponent("plan.dxf") }
    static var findingsURL: URL { docs.appendingPathComponent("findings.json") }
    static var photosDir: URL {
        let u = docs.appendingPathComponent("photos")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    override init() {
        super.init()
        if let d = try? Data(contentsOf: Self.planURL) { loadPlan(d) }
        if let d = try? Data(contentsOf: Self.findingsURL),
           let f = try? JSONDecoder().decode([Finding].self, from: d) { findings = f }
    }

    func importDXF(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { status = "No se pudo leer el DXF"; return }
        try? data.write(to: Self.planURL)
        loadPlan(data)
    }

    private func loadPlan(_ data: Data) {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        if text.hasPrefix("AutoCAD Binary DXF") {
            DispatchQueue.main.async { self.status = "DXF binario: guárdalo como DXF ASCII" }
            return
        }
        let ents = DXFParser.parse(text)
        let pts = ents.flatMap { $0.points }
        guard let first = pts.first else {
            DispatchQueue.main.async { self.status = "DXF sin líneas ni polilíneas legibles (¿es un DWG renombrado?)" }
            return
        }
        var lo = first, hi = first
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        DispatchQueue.main.async {
            self.plan = ents; self.boundsMin = lo; self.boundsMax = hi
            self.status = "Plano cargado (\(ents.count) entidades). Escanea 2 QR."
        }
    }

    // MARK: ARSessionDelegate
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        frameCount += 1
        if frameCount % 3 == 0 { updatePose(frame) }
        guard frameCount % 6 == 0, !detecting else { return }
        detecting = true
        let buffer = frame.capturedImage
        queue.async { [weak self] in
            let req = VNDetectBarcodesRequest()
            req.symbologies = [.qr]
            // Orientación .up: coordenadas normalizadas = espacio de imagen capturada
            try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([req])
            let results = req.results ?? []
            DispatchQueue.main.async { self?.handle(results, frame: frame) }
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { trackFloor(anchors) }
    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { trackFloor(anchors) }

    private func trackFloor(_ anchors: [ARAnchor]) {
        for case let p as ARPlaneAnchor in anchors where p.classification == .floor {
            floorY = p.transform.columns.3.y
        }
    }

    private func updatePose(_ frame: ARFrame) {
        guard let a = alignment else { return }
        let t = frame.camera.transform
        let pos = SIMD2(t.columns.3.x, t.columns.3.z)
        let fwd = SIMD2(-t.columns.2.x, -t.columns.2.z)
        let p0 = a.toPlan(pos), p1 = a.toPlan(pos + simd_normalize(fwd))
        userPlan = p0
        let d = p1 - p0
        if simd_length(d) > 0 { heading = simd_normalize(d) }
    }

    // MARK: QR
    private func handle(_ results: [VNBarcodeObservation], frame: ARFrame) {
        defer { detecting = false }
        guard let session = arView?.session else { return }
        let cam = SIMD3(frame.camera.transform.columns.3.x,
                        frame.camera.transform.columns.3.y,
                        frame.camera.transform.columns.3.z)
        for r in results {
            guard let payload = r.payloadStringValue, let (id, p) = Self.parseQR(payload) else { continue }
            // Vision: origen abajo-izquierda. ARKit raycast: origen arriba-izquierda.
            let pt = CGPoint(x: r.boundingBox.midX, y: 1 - r.boundingBox.midY)
            let q = frame.raycastQuery(from: pt, allowing: .estimatedPlane, alignment: .any)
            guard let hit = session.raycast(q).first else { continue }
            let h = hit.worldTransform.columns.3
            guard simd_distance(SIMD3(h.x, h.y, h.z), cam) < 5 else { continue }  // alcance fiable LiDAR
            register(id: id, plan: p, world: SIMD2(h.x, h.z))
        }
    }

    /// Formato del QR:  "QR-01|12.50|8.30"  (id | X | Y en unidades del plano DXF)
    static func parseQR(_ s: String) -> (String, SIMD2<Float>)? {
        let parts = s.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3, let x = Float(parts[1]), let y = Float(parts[2]) else { return nil }
        return (parts[0], SIMD2(x, y))
    }

    private func register(id: String, plan p: SIMD2<Float>, world w: SIMD2<Float>, window: Double = 30) {
        let now = Date().timeIntervalSince1970
        obs[id] = (w, p, now)
        seenQR[id] = p
        // Re-ajuste completo si hay otro QR visto hace < 30 s (misma deriva)
        let recent = obs.filter { $0.key != id && now - $0.value.time < window }
        if let other = recent.max(by: { simd_distance($0.value.world, w) < simd_distance($1.value.world, w) }),
           let a = PlanAlignment(plan: p, other.value.plan, world: w, other.value.world) {
            alignment = a
            let sc: String = String(format: "%.4f", a.scale)
            status = "Alineado con \(id) y \(other.key) (1 unidad = \(sc) m)"
        } else if var a = alignment {
            // Un solo QR: corrige la deriva trasladando
            a.offset += w - a.toWorld(p)
            alignment = a
            status = "Posición corregida con \(id)"
        } else {
            status = "\(id) leído. Escanea un segundo QR (a >1.5 m)."
        }
    }

    // MARK: Calibración sin QR
    func toggleCalib() {
        calibMode.toggle()
        calibPlanPoint = nil
        if calibMode {
            status = "Toca un punto del plano, apunta la cruz a ese mismo punto real y pulsa Fijar aquí"
        } else {
            status = "Calibración cerrada"
        }
    }

    func fixCalibPoint() {
        guard let p = calibPlanPoint, let v = arView else { return }
        guard let hit = v.raycast(from: v.center, allowing: .estimatedPlane, alignment: .any).first else {
            status = "Apunta la cruz a una superficie y reintenta"
            return
        }
        let t = hit.worldTransform.columns.3
        var idx = -1
        for (k, q) in manualPoints.enumerated() where simd_distance(q, p) < 0.001 { idx = k }
        if idx < 0 {
            manualPoints.append(p)
            idx = manualPoints.count - 1
        }
        register(id: "P\(idx + 1)", plan: p, world: SIMD2<Float>(t.x, t.z), window: 900)
        calibPlanPoint = nil
        if alignment != nil { calibMode = false }
    }

    // MARK: Marcado
    func prepareMark(_ s: FindingStatus) {
        guard let a = alignment, let v = arView else { status = "Primero alinea con 2 QR"; return }
        guard let hit = v.raycast(from: v.center, allowing: .estimatedPlane, alignment: .any).first else {
            status = "Apunta la cruz a una superficie"; return
        }
        let t = hit.worldTransform.columns.3
        let p = a.toPlan(SIMD2(t.x, t.z))
        pendingWorld = SIMD3(t.x, t.y, t.z)
        pendingPhoto = nil
        pending = Finding(code: String(format: "H-%03d", findings.count + 1), status: s,
                          planX: p.x, planY: p.y, heightM: max(0, t.y - (floorY ?? t.y)))
        v.snapshot(saveToHDR: false) { [weak self] img in
            DispatchQueue.main.async { self?.pendingPhoto = img }
        }
    }

    func commit(note: String) {
        guard var f = pending else { return }
        f.note = note
        if let img = pendingPhoto, let jpg = img.jpegData(compressionQuality: 0.8) {
            let name = "\(f.code).jpg"
            try? jpg.write(to: Self.photosDir.appendingPathComponent(name))
            f.photo = name
        }
        findings.append(f)
        addMarker(at: pendingWorld, color: UIColor(f.status.color))
        persist()
        pending = nil; pendingPhoto = nil
    }

    func cancelPending() { pending = nil; pendingPhoto = nil }

    private func addMarker(at p: SIMD3<Float>, color: UIColor) {
        guard let v = arView else { return }
        let a = AnchorEntity(world: p)
        a.addChild(ModelEntity(mesh: .generateSphere(radius: 0.06),
                               materials: [SimpleMaterial(color: color, isMetallic: false)]))
        v.scene.addAnchor(a)
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(findings) { try? d.write(to: Self.findingsURL) }
    }
}
