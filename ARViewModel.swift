import SwiftUI
import ARKit
import RealityKit
import Vision
import simd
import CoreImage

final class ARViewModel: NSObject, ObservableObject, ARSessionDelegate {
    // Plano
    @Published var plan: [PlanEntity] = []
    @Published var planImages: [PlanImage] = []
    @Published var planImageCache: [String: UIImage] = [:]
    @Published var boundsMin = SIMD2<Float>(0, 0)
    @Published var boundsMax = SIMD2<Float>(1, 1)
    // Localización
    @Published var userPlan: SIMD2<Float>?
    @Published var heading = SIMD2<Float>(0, 1)
    @Published var seenQR: [String: SIMD2<Float>] = [:]
    @Published var status = "Importa el DXF y calibra (2 QR, o botón Calibrar)"
    // Calibración sin QR
    @Published var calibMode = false
    @Published var calibPlanPoint: SIMD2<Float>?
    // Hallazgos
    @Published var findings: [Finding] = []
    @Published var thumbs: [UUID: UIImage] = [:]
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
    private let ciContext = CIContext()

    // MARK: Archivos
    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var planURL: URL { docs.appendingPathComponent("plan.dxf") }
    static var findingsURL: URL { docs.appendingPathComponent("findings.json") }
    static var photosDir: URL {
        let u = docs.appendingPathComponent("photos")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var imagesDir: URL {
        let u = docs.appendingPathComponent("planimages")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    override init() {
        super.init()
        if let d = try? Data(contentsOf: Self.planURL) { loadPlan(d) }
        if let d = try? Data(contentsOf: Self.findingsURL),
           let f = try? JSONDecoder().decode([Finding].self, from: d) { findings = f }
        loadThumbs()
    }

    // MARK: Plano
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
        let parsed = DXFParser.parseAll(text)
        var pts: [SIMD2<Float>] = []
        for e in parsed.entities { pts.append(contentsOf: e.points) }
        for im in parsed.images {
            let o = im.origin
            let a = SIMD2<Float>(im.u.x * im.w, im.u.y * im.w)
            let b = SIMD2<Float>(im.v.x * im.h, im.v.y * im.h)
            pts.append(o)
            pts.append(o + a)
            pts.append(o + b)
            pts.append(o + a + b)
        }
        guard let first = pts.first else {
            DispatchQueue.main.async { self.status = "DXF sin líneas ni imágenes legibles (¿es un DWG renombrado?)" }
            return
        }
        var lo = first
        var hi = first
        for p in pts {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        DispatchQueue.main.async {
            self.plan = parsed.entities
            self.planImages = parsed.images
            self.boundsMin = lo
            self.boundsMax = hi
            self.loadPlanImages()
        }
    }

    private func findPlanImageFile(_ name: String) -> URL? {
        let dir = Self.imagesDir
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for f in files where f.lowercased() == name.lowercased() {
            return dir.appendingPathComponent(f)
        }
        return nil
    }

    func loadPlanImages() {
        var cache: [String: UIImage] = [:]
        var missing: [String] = []
        for im in planImages {
            if cache[im.fileName] != nil { continue }
            if let url = findPlanImageFile(im.fileName), let img = UIImage(contentsOfFile: url.path) {
                let small: UIImage = img.preparingThumbnail(of: CGSize(width: 2400, height: 2400)) ?? img
                cache[im.fileName] = small
            } else if !missing.contains(im.fileName) {
                missing.append(im.fileName)
            }
        }
        planImageCache = cache
        if missing.isEmpty {
            status = "Plano cargado: \(plan.count) líneas, \(planImages.count) imágenes. Calibra para empezar."
        } else {
            status = "El plano usa imágenes que faltan: " + missing.joined(separator: ", ") + ". Pulsa Imágenes y elígelas."
        }
    }

    /// Copia las imágenes elegidas a la app (las que el DXF referencia)
    func importPlanImages(_ urls: [URL]) {
        var missing: [String] = []
        for im in planImages where findPlanImageFile(im.fileName) == nil {
            if !missing.contains(im.fileName) { missing.append(im.fileName) }
        }
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            var name: String = url.lastPathComponent
            // Si falta una sola imagen y se eligió una sola, se usa con el nombre que pide el DXF
            if missing.count == 1 && urls.count == 1 { name = missing[0] }
            try? data.write(to: Self.imagesDir.appendingPathComponent(name))
        }
        loadPlanImages()
    }

    // MARK: Miniaturas
    private func loadThumbs() {
        let list = findings
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var d: [UUID: UIImage] = [:]
            for f in list {
                if let n = f.photo,
                   let img = UIImage(contentsOfFile: ARViewModel.photosDir.appendingPathComponent(n).path) {
                    d[f.id] = img.preparingThumbnail(of: CGSize(width: 240, height: 240)) ?? img
                }
            }
            DispatchQueue.main.async { self?.thumbs = d }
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
        let pos = SIMD2<Float>(t.columns.3.x, t.columns.3.z)
        let fwd = SIMD2<Float>(-t.columns.2.x, -t.columns.2.z)
        let p0 = a.toPlan(pos)
        let p1 = a.toPlan(pos + simd_normalize(fwd))
        userPlan = p0
        let d = p1 - p0
        if simd_length(d) > 0 { heading = simd_normalize(d) }
    }

    // MARK: QR
    private func handle(_ results: [VNBarcodeObservation], frame: ARFrame) {
        defer { detecting = false }
        guard let session = arView?.session else { return }
        let cam = SIMD3<Float>(frame.camera.transform.columns.3.x,
                               frame.camera.transform.columns.3.y,
                               frame.camera.transform.columns.3.z)
        for r in results {
            guard let payload = r.payloadStringValue, let (id, p) = Self.parseQR(payload) else { continue }
            // Vision: origen abajo-izquierda. ARKit raycast: origen arriba-izquierda.
            let pt = CGPoint(x: r.boundingBox.midX, y: 1 - r.boundingBox.midY)
            let q = frame.raycastQuery(from: pt, allowing: .estimatedPlane, alignment: .any)
            guard let hit = session.raycast(q).first else { continue }
            let h = hit.worldTransform.columns.3
            guard simd_distance(SIMD3<Float>(h.x, h.y, h.z), cam) < 5 else { continue }
            register(id: id, plan: p, world: SIMD2<Float>(h.x, h.z))
        }
    }

    /// Formato del QR:  "QR-01|12.50|8.30"  (id | X | Y en unidades del plano DXF)
    static func parseQR(_ s: String) -> (String, SIMD2<Float>)? {
        let parts = s.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3, let x = Float(parts[1]), let y = Float(parts[2]) else { return nil }
        return (parts[0], SIMD2<Float>(x, y))
    }

    private func register(id: String, plan p: SIMD2<Float>, world w: SIMD2<Float>, window: Double = 30) {
        let now = Date().timeIntervalSince1970
        obs[id] = (w, p, now)
        seenQR[id] = p
        let recent = obs.filter { $0.key != id && now - $0.value.time < window }
        if let other = recent.max(by: { simd_distance($0.value.world, w) < simd_distance($1.value.world, w) }),
           let a = PlanAlignment(plan: p, other.value.plan, world: w, other.value.world) {
            alignment = a
            let sc: String = String(format: "%.4f", a.scale)
            status = "Alineado con \(id) y \(other.key) (1 unidad = \(sc) m)"
        } else if var a = alignment {
            a.offset += w - a.toWorld(p)
            alignment = a
            status = "Posición corregida con \(id)"
        } else {
            status = "\(id) fijado. Falta un segundo punto (a más de 1.5 m)."
        }
    }

    // MARK: Calibración sin QR
    func toggleCalib() {
        calibMode.toggle()
        calibPlanPoint = nil
        if calibMode {
            status = "Arrastra el círculo rojo al punto del plano, apunta la cruz de la cámara a ese punto real y pulsa Fijar"
        } else {
            status = "Calibración cerrada"
        }
    }

    private var cameraCenter: CGPoint? {
        guard let v = arView else { return nil }
        return CGPoint(x: v.bounds.midX, y: v.bounds.midY)
    }

    func fixCalibPoint() {
        guard let p = calibPlanPoint, let v = arView, let c = cameraCenter else { return }
        guard let hit = v.raycast(from: c, allowing: .estimatedPlane, alignment: .any).first else {
            status = "Apunta la cruz de la cámara a una superficie y reintenta"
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
    /// Foto a resolución completa de la cámara (independiente del tamaño de la ventana)
    private func captureImage() -> UIImage? {
        guard let v = arView, let frame = v.session.currentFrame else { return nil }
        let ci = CIImage(cvPixelBuffer: frame.capturedImage)
        var orient: CGImagePropertyOrientation = .right
        let io: UIInterfaceOrientation = v.window?.windowScene?.interfaceOrientation ?? .portrait
        switch io {
        case .landscapeRight: orient = .up
        case .landscapeLeft: orient = .down
        case .portraitUpsideDown: orient = .left
        default: orient = .right
        }
        let oriented = ci.oriented(orient)
        guard let cg = ciContext.createCGImage(oriented, from: oriented.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    func prepareMark(_ s: FindingStatus) {
        guard let a = alignment, let v = arView, let c = cameraCenter else {
            status = "Primero calibra: escanea 2 QR o usa Calibrar"
            return
        }
        guard let hit = v.raycast(from: c, allowing: .estimatedPlane, alignment: .any).first else {
            status = "Apunta la cruz de la cámara a una superficie"
            return
        }
        let t = hit.worldTransform.columns.3
        let p = a.toPlan(SIMD2<Float>(t.x, t.z))
        pendingWorld = SIMD3<Float>(t.x, t.y, t.z)
        pendingPhoto = captureImage()
        let h: Float = max(0, t.y - (floorY ?? t.y))
        pending = Finding(code: String(format: "H-%03d", findings.count + 1), status: s,
                          planX: p.x, planY: p.y, heightM: h)
    }

    func commit(note: String) {
        guard var f = pending else { return }
        f.note = note
        if let img = pendingPhoto {
            var out: UIImage = img
            let longSide: CGFloat = max(img.size.width, img.size.height)
            if longSide > 2000, let small = img.preparingThumbnail(of: CGSize(width: 2000, height: 2000)) {
                out = small
            }
            if let jpg = out.jpegData(compressionQuality: 0.85) {
                let name = "\(f.code).jpg"
                try? jpg.write(to: Self.photosDir.appendingPathComponent(name))
                f.photo = name
            }
            thumbs[f.id] = img.preparingThumbnail(of: CGSize(width: 240, height: 240)) ?? img
        }
        findings.append(f)
        addMarker(at: pendingWorld, color: UIColor(f.status.color))
        persist()
        pending = nil
        pendingPhoto = nil
    }

    func cancelPending() {
        pending = nil
        pendingPhoto = nil
    }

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
