import UIKit

enum Exporter {
    /// Crea la carpeta del informe y devuelve [zip, pdf] para compartir.
    static func makeShareItems(vm: ARViewModel) -> [URL] {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = fm.temporaryDirectory.appendingPathComponent("Informe_\(stamp)")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let mpu: Float = vm.alignment?.scale ?? 1
        let unitsPerMeter: Float = 1 / mpu
        let iso = ISO8601DateFormatter()

        // Plano original (se conserva tal cual para el DXF final)
        if fm.fileExists(atPath: ARViewModel.planURL.path) {
            try? fm.copyItem(at: ARViewModel.planURL, to: dir.appendingPathComponent("plano.dxf"))
        }

        // Fotos + tabla
        var rows: [[String: Any]] = []
        var csv = "codigo,estado,x_plano,y_plano,altura_m,nota,foto,fecha\n"
        for f in vm.findings {
            var pw = 0
            var ph = 0
            if let n = f.photo {
                let src = ARViewModel.photosDir.appendingPathComponent(n)
                try? fm.copyItem(at: src, to: dir.appendingPathComponent(n))
                if let img = UIImage(contentsOfFile: src.path), let cg = img.cgImage {
                    pw = cg.width
                    ph = cg.height
                }
            }
            var row: [String: Any] = [:]
            row["code"] = f.code
            row["estado"] = f.status.rawValue
            row["x"] = Double(f.planX)
            row["y"] = Double(f.planY)
            row["altura_m"] = Double(f.heightM)
            row["nota"] = f.note
            row["foto"] = f.photo ?? ""
            row["ancho_px"] = pw
            row["alto_px"] = ph
            row["fecha"] = iso.string(from: f.date)
            rows.append(row)

            let note = f.note.replacingOccurrences(of: "\"", with: "\"\"")
            let h2 = String(format: "%.2f", f.heightM)
            csv += "\(f.code),\(f.status.label),\(f.planX),\(f.planY),\(h2),\"\(note)\",\(f.photo ?? ""),\(iso.string(from: f.date))\n"
        }
        try? csv.write(to: dir.appendingPathComponent("hallazgos.csv"), atomically: true, encoding: .utf8)

        let root: [String: Any] = ["metros_por_unidad": Double(mpu), "hallazgos": rows]
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) {
            try? data.write(to: dir.appendingPathComponent("hallazgos.json"))
        }

        // DXF simple (marcas + textos), útil sin PC
        try? simpleDXF(vm.findings, unitsPerMeter: unitsPerMeter)
            .write(to: dir.appendingPathComponent("observaciones_simple.dxf"), atomically: true, encoding: .utf8)

        // PDF con el plano y las fotos
        let pdfURL = dir.appendingPathComponent("informe.pdf")
        PDFReport.make(to: pdfURL, vm: vm)

        // Script para armar el DXF final con las fotos
        try? pythonScript.write(to: dir.appendingPathComponent("generar_dxf.py"), atomically: true, encoding: .utf8)
        try? batScript.write(to: dir.appendingPathComponent("generar_dxf.bat"), atomically: true, encoding: .utf8)
        try? readme.write(to: dir.appendingPathComponent("LEEME.txt"), atomically: true, encoding: .utf8)

        var items: [URL] = []
        if let z = zip(dir) { items.append(z) }
        items.append(pdfURL)
        return items
    }

    private static func zip(_ dir: URL) -> URL? {
        var result: URL?
        var err: NSError?
        NSFileCoordinator().coordinate(readingItemAt: dir, options: [.forUploading], error: &err) { zipURL in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(dir.lastPathComponent + ".zip")
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: zipURL, to: dest)
            result = dest
        }
        return result
    }

    private static func simpleDXF(_ findings: [Finding], unitsPerMeter: Float) -> String {
        let r: Float = 0.25 * unitsPerMeter
        var dxf = "0\nSECTION\n2\nENTITIES\n"
        for f in findings {
            dxf += "0\nCIRCLE\n8\nOBSERVACIONES\n62\n\(f.status.aci)\n10\n\(f.planX)\n20\n\(f.planY)\n30\n0\n40\n\(r)\n"
            dxf += "0\nTEXT\n8\nOBSERVACIONES\n62\n\(f.status.aci)\n10\n\(f.planX + r * 1.3)\n20\n\(f.planY)\n30\n0\n40\n\(r)\n1\n\(f.code) \(f.status.label)\n"
        }
        dxf += "0\nENDSEC\n0\nEOF\n"
        return dxf
    }

    // MARK: Archivos de ayuda incluidos en el ZIP
    private static let batScript: String = #"""
@echo off
cd /d "%~dp0"
where python >nul 2>&1
if %errorlevel%==0 (set PY=python) else (set PY=py)
%PY% -m pip install ezdxf
%PY% generar_dxf.py
pause
"""#

    private static let readme: String = #"""
INFORME DE VERIFICACION
=======================
informe.pdf              Plano con las fotos ubicadas (flechas) y una ficha por hallazgo.
hallazgos.csv / .json    Tabla de hallazgos (codigo, estado, X, Y, altura, nota, foto).
H-001.jpg ...            Fotografias.
plano.dxf                Plano original importado.
observaciones_simple.dxf Marcas y textos de los hallazgos (sin fotos).

DXF FINAL CON FOTOS
-------------------
Un DXF no guarda imagenes dentro: solo las enlaza. Por eso se arma en el PC:
1. Extrae TODO este ZIP en una carpeta (las fotos deben quedar junto al DXF).
2. Instala Python (python.org) si no lo tienes.
3. Doble clic en generar_dxf.bat
4. Se crea plano_con_fotos.dxf: es tu plano ORIGINAL (con sus imagenes) mas cada foto
   ubicada, con una flecha al punto exacto. Abrelo en AutoCAD dejando las fotos en la misma carpeta.
Tamano de las fotos: cambia ANCHO_FOTO_M al inicio de generar_dxf.py.
"""#

    private static let pythonScript: String = #"""
# -*- coding: utf-8 -*-
# Genera plano_con_fotos.dxf: toma el plano ORIGINAL (plano.dxf), conserva todo su contenido
# (incluidas sus imagenes) y le agrega cada foto ubicada en el plano con una flecha al punto exacto.
import json
import math
import os
import sys

try:
    import ezdxf
except ImportError:
    print("Falta la libreria ezdxf. Ejecuta:  pip install ezdxf")
    sys.exit(1)

AQUI = os.path.dirname(os.path.abspath(__file__))
ANCHO_FOTO_M = 2.5      # ancho de cada foto en el plano (metros reales)
SEPARACION_M = 2.0      # distancia de la foto al punto (metros reales)
COLORES = {"conforme": 3, "noConforme": 1, "faltante": 30}
ETIQUETAS = {"conforme": "CONFORME", "noConforme": "NO CONFORME", "faltante": "FALTANTE"}
SIGNOS = [(1, 1), (-1, 1), (1, -1), (-1, -1)]

with open(os.path.join(AQUI, "hallazgos.json"), encoding="utf-8") as f:
    datos = json.load(f)

mpu = float(datos["metros_por_unidad"])      # metros por unidad del dibujo
u = 1.0 / mpu                                # unidades del dibujo por metro

doc = ezdxf.readfile(os.path.join(AQUI, "plano.dxf"))
msp = doc.modelspace()
for nombre in ("OBS_FOTOS", "OBS_FLECHAS", "OBS_TEXTO"):
    if not doc.layers.has_entry(nombre):
        doc.layers.add(nombre)

puestas = 0
for i, h in enumerate(datos["hallazgos"]):
    px, py = float(h["x"]), float(h["y"])
    color = COLORES.get(h["estado"], 7)
    pw, ph = int(h.get("ancho_px") or 0), int(h.get("alto_px") or 0)
    foto = h.get("foto")
    w = ANCHO_FOTO_M * u
    hh = w * ph / pw if pw and ph else w * 0.75
    sx, sy = SIGNOS[i % 4]
    cx = px + sx * (w / 2 + SEPARACION_M * u)
    cy = py + sy * (hh / 2 + SEPARACION_M * u)

    # punto exacto
    msp.add_circle((px, py), 0.12 * u, dxfattribs={"layer": "OBS_FLECHAS", "color": color})
    # linea y punta de flecha desde la foto hasta el punto
    dx, dy = px - cx, py - cy
    largo = math.hypot(dx, dy) or 1.0
    ux, uy = dx / largo, dy / largo
    msp.add_line((cx, cy), (px, py), dxfattribs={"layer": "OBS_FLECHAS", "color": color})
    punta = 0.5 * u
    bx, by = px - ux * punta, py - uy * punta
    nx, ny = -uy, ux
    msp.add_solid([(px, py), (bx + nx * punta / 3, by + ny * punta / 3), (bx - nx * punta / 3, by - ny * punta / 3)],
                  dxfattribs={"layer": "OBS_FLECHAS", "color": color})

    x0, y0 = cx - w / 2, cy - hh / 2
    if foto and os.path.exists(os.path.join(AQUI, foto)) and pw and ph:
        definicion = doc.add_image_def(filename=foto, size_in_pixel=(pw, ph))
        msp.add_image(definicion, insert=(x0, y0), size_in_units=(w, hh), rotation=0,
                      dxfattribs={"layer": "OBS_FOTOS"})
        puestas += 1
    # marco y texto
    msp.add_lwpolyline([(x0, y0), (x0 + w, y0), (x0 + w, y0 + hh), (x0, y0 + hh)], close=True,
                       dxfattribs={"layer": "OBS_FOTOS", "color": color})
    texto = msp.add_text(h["code"] + " " + ETIQUETAS.get(h["estado"], ""),
                         dxfattribs={"layer": "OBS_TEXTO", "color": color, "height": 0.25 * u})
    texto.set_placement((x0, y0 - 0.4 * u))

salida = os.path.join(AQUI, "plano_con_fotos.dxf")
doc.saveas(salida)
print("Listo:", salida)
print("Hallazgos:", len(datos["hallazgos"]), " fotos colocadas:", puestas)
"""#
}
