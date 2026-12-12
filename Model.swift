import SwiftUI

enum FindingStatus: String, Codable, CaseIterable {
    case conforme, noConforme, faltante

    var label: String {
        switch self {
        case .conforme: return "Conforme"
        case .noConforme: return "No conforme"
        case .faltante: return "Faltante"
        }
    }
    var color: Color {
        switch self {
        case .conforme: return .green
        case .noConforme: return .red
        case .faltante: return .orange
        }
    }
    /// Color AutoCAD (ACI) para el DXF exportado
    var aci: Int {
        switch self {
        case .conforme: return 3
        case .noConforme: return 1
        case .faltante: return 30
        }
    }
}

struct Finding: Identifiable, Codable {
    var id = UUID()
    var code = ""
    var status: FindingStatus
    var planX: Float
    var planY: Float
    var heightM: Float
    var note = ""
    var photo: String?
    var date = Date()
}
