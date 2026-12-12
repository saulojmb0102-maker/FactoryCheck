import Foundation

enum Exporter {
    /// Genera CSV + DXF (capa OBSERVACIONES) en carpeta temporal y devuelve las URLs.
    static func export(_ findings: [Finding], planUnitsPerMeter: Float) -> [URL] {
        let dir = FileManager.default.temporaryDirectory
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let csvURL = dir.appendingPathComponent("observaciones_\(stamp).csv")
        let dxfURL = dir.appendingPathComponent("observaciones_\(stamp).dxf")

        var csv = "codigo,estado,x_plano,y_plano,altura_m,nota,foto,fecha\n"
        for f in findings {
            let note = f.note.replacingOccurrences(of: "\"", with: "\"\"")
            csv += "\(f.code),\(f.status.label),\(f.planX),\(f.planY),\(String(format: "%.2f", f.heightM)),\"\(note)\",\(f.photo ?? ""),\(f.date)\n"
        }
        try? csv.write(to: csvURL, atomically: true, encoding: .utf8)

        let r = 0.25 * planUnitsPerMeter   // radio del círculo ≈ 25 cm
        var dxf = "0\nSECTION\n2\nENTITIES\n"
        for f in findings {
            dxf += "0\nCIRCLE\n8\nOBSERVACIONES\n62\n\(f.status.aci)\n10\n\(f.planX)\n20\n\(f.planY)\n30\n0\n40\n\(r)\n"
            dxf += "0\nTEXT\n8\nOBSERVACIONES\n62\n\(f.status.aci)\n10\n\(f.planX + r * 1.3)\n20\n\(f.planY)\n30\n0\n40\n\(r)\n1\n\(f.code) \(f.status.label)\n"
        }
        dxf += "0\nENDSEC\n0\nEOF\n"
        try? dxf.write(to: dxfURL, atomically: true, encoding: .utf8)
        return [csvURL, dxfURL]
    }
}
