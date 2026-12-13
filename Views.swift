import SwiftUI
import ARKit
import RealityKit
import UniformTypeIdentifiers

struct ARViewContainer: UIViewRepresentable {
    @ObservedObject var vm: ARViewModel

    func makeUIView(context: Context) -> ARView {
        let v = ARView(frame: .zero)
        let cfg = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            cfg.sceneReconstruction = .mesh          // LiDAR
        }
        cfg.planeDetection = [.horizontal, .vertical]
        v.session.delegate = vm
        v.session.run(cfg)
        vm.arView = v
        return v
    }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var vm = ARViewModel()
    @State private var showImporter = false
    @State private var mapExpanded = false
    @State private var shareItems: [URL] = []
    @State private var showShare = false
    @State private var viewing: Finding?
    @State private var showCoords = false

    var body: some View {
        ZStack {
            ARViewContainer(vm: vm).ignoresSafeArea()
            Image(systemName: "plus").font(.largeTitle).foregroundStyle(.white).shadow(radius: 2)

            VStack {
                HStack {
                    Button { showImporter = true } label: { Label("Importar DXF", systemImage: "square.and.arrow.down") }
                    Spacer()
                    Text(vm.status).font(.callout).padding(8).background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                    Button {
                        let scale = vm.alignment?.scale ?? 1
                        var items = [PDFReport.make(plan: vm.plan, lo: vm.boundsMin, hi: vm.boundsMax, findings: vm.findings)]
                        items += Exporter.export(vm.findings, planUnitsPerMeter: 1 / scale)
                        shareItems = items
                        showShare = true
                    } label: { Label("Informe PDF", systemImage: "doc.richtext") }
                }
                .buttonStyle(.borderedProminent)

                Spacer()

                HStack(alignment: .bottom) {
                    ZStack(alignment: .topTrailing) {
                        PlanMapView(vm: vm) { viewing = $0 }
                        Button { withAnimation { mapExpanded.toggle() } } label: {
                            Image(systemName: mapExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .padding(8)
                        }
                    }
                    .frame(width: mapExpanded ? 600 : 300, height: mapExpanded ? 520 : 240)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    Spacer()
                    VStack(spacing: 10) {
                        Button {
                            vm.toggleCalib()
                            if vm.calibMode { mapExpanded = true }
                        } label: {
                            Text(vm.calibMode ? "Salir calibración" : "Calibrar sin QR").frame(width: 150)
                        }
                        .buttonStyle(.borderedProminent).tint(.purple)
                        if vm.calibMode {
                            Button { vm.fixCalibPoint() } label: { Text("Fijar aquí").frame(width: 150) }
                                .buttonStyle(.borderedProminent).tint(.pink)
                                .disabled(vm.calibPlanPoint == nil)
                            Button { showCoords = true } label: { Text("Escribir X,Y").frame(width: 150) }
                                .buttonStyle(.bordered)
                        }
                        ForEach(FindingStatus.allCases, id: \.self) { s in
                            Button { vm.prepareMark(s) } label: { Text(s.label).frame(width: 130) }
                                .buttonStyle(.borderedProminent).tint(s.color)
                        }
                        Text("\(vm.findings.count) hallazgos").font(.caption)
                            .padding(6).background(.ultraThinMaterial, in: Capsule())
                    }
                }
            }
            .padding()
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [UTType(filenameExtension: "dxf") ?? .data, .data]) { r in
            if case .success(let url) = r { vm.importDXF(url) }
        }
        .sheet(item: $vm.pending) { f in
            FindingSheet(finding: f, photo: vm.pendingPhoto,
                         onSave: { vm.commit(note: $0) }, onCancel: { vm.cancelPending() })
        }
        .sheet(item: $viewing) { f in PhotoSheet(finding: f) }
        .sheet(isPresented: $showCoords) { CoordSheet { vm.calibPlanPoint = $0 } }
        .sheet(isPresented: $showShare) { ShareSheet(items: shareItems) }
    }
}

/// Minimapa: toca un punto de color para ver su fotografía
struct PlanMapView: View {
    @ObservedObject var vm: ARViewModel
    let onSelect: (Finding) -> Void

    var body: some View {
        GeometryReader { geo in
            let tf = MapTransform(lo: vm.boundsMin, hi: vm.boundsMax, size: geo.size)
            Canvas { ctx, _ in
                for e in vm.plan {
                    guard let first = e.points.first else { continue }
                    var path = Path()
                    path.move(to: tf.map(first))
                    for p in e.points.dropFirst() { path.addLine(to: tf.map(p)) }
                    ctx.stroke(path, with: .color(Color(uiColor: PlanStyle.color(e.layer))), lineWidth: 1)
                }
                for (id, p) in vm.seenQR {
                    let c = tf.map(p)
                    ctx.fill(Path(CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(.orange))
                    ctx.draw(Text(id).font(.caption2), at: CGPoint(x: c.x, y: c.y - 12))
                }
                if let cp = vm.calibPlanPoint {
                    let cc = tf.map(cp)
                    ctx.stroke(Path(ellipseIn: CGRect(x: cc.x - 10, y: cc.y - 10, width: 20, height: 20)),
                               with: .color(.pink), lineWidth: 3)
                }
                for f in vm.findings {
                    let c = tf.map(SIMD2(f.planX, f.planY))
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)),
                             with: .color(f.status.color))
                    ctx.draw(Text(f.code).font(.system(size: 9, weight: .bold)), at: CGPoint(x: c.x, y: c.y - 14))
                }
                if let u = vm.userPlan {
                    let c = tf.map(u)
                    let tip = CGPoint(x: c.x + CGFloat(vm.heading.x) * 18, y: c.y - CGFloat(vm.heading.y) * 18)
                    var d = Path(); d.move(to: c); d.addLine(to: tip)
                    ctx.stroke(d, with: .color(.blue), lineWidth: 3)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(.blue))
                }
            }
            .gesture(SpatialTapGesture().onEnded { t in
                if vm.calibMode {
                    pickCalib(at: t.location, tf: tf)
                } else {
                    selectNearest(to: t.location, tf: tf)
                }
            })
        }
    }
    private func pickCalib(at loc: CGPoint, tf: MapTransform) {
        var best: SIMD2<Float>? = nil
        var bestD: CGFloat = 22
        for e in vm.plan {
            for p in e.points {
                let c = tf.map(p)
                let dx: CGFloat = c.x - loc.x
                let dy: CGFloat = c.y - loc.y
                let d: CGFloat = (dx * dx + dy * dy).squareRoot()
                if d < bestD { bestD = d; best = p }
            }
        }
        vm.calibPlanPoint = best ?? tf.inverse(loc)
    }

    private func selectNearest(to loc: CGPoint, tf: MapTransform) {
        var best: Finding?
        var bestD: CGFloat = 24
        for f in vm.findings {
            let c = tf.map(SIMD2<Float>(f.planX, f.planY))
            let dx: CGFloat = c.x - loc.x
            let dy: CGFloat = c.y - loc.y
            let d: CGFloat = (dx * dx + dy * dy).squareRoot()
            if d < bestD { bestD = d; best = f }
        }
        if let f = best { onSelect(f) }
    }
}

struct PhotoSheet: View {
    let finding: Finding
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let img = PDFReport.loadPhoto(finding) {
                        Image(uiImage: img).resizable().scaledToFit()
                    } else { Text("Sin foto").foregroundStyle(.secondary) }
                    Text(finding.status.label).font(.headline).foregroundStyle(finding.status.color)
                    Text(String(format: "Plano: X %.2f  Y %.2f  ·  Altura %.2f m",
                                finding.planX, finding.planY, finding.heightM)).font(.footnote)
                    Text(finding.note)
                }.padding()
            }
            .navigationTitle(finding.code)
        }
    }
}

struct FindingSheet: View {
    let finding: Finding
    let photo: UIImage?
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Hallazgo") {
                    Text("\(finding.code) · \(finding.status.label)")
                    Text(String(format: "Plano: X %.2f  Y %.2f  ·  Altura %.2f m",
                                finding.planX, finding.planY, finding.heightM))
                }
                Section("Nota") { TextField("Describe la observación", text: $note, axis: .vertical) }
                if let photo { Section { Image(uiImage: photo).resizable().scaledToFit() } }
            }
            .navigationTitle("Nuevo hallazgo")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Guardar") { onSave(note) } }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct CoordSheet: View {
    let onSet: (SIMD2<Float>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var xs = ""
    @State private var ys = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Coordenadas del punto en el plano (como en AutoCAD)") {
                    TextField("X", text: $xs).keyboardType(.numbersAndPunctuation)
                    TextField("Y", text: $ys).keyboardType(.numbersAndPunctuation)
                }
            }
            .navigationTitle("Punto de calibración")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Usar") {
                        let a: String = xs.replacingOccurrences(of: ",", with: ".")
                        let b: String = ys.replacingOccurrences(of: ",", with: ".")
                        if let x = Float(a), let y = Float(b) {
                            onSet(SIMD2<Float>(x, y))
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}
