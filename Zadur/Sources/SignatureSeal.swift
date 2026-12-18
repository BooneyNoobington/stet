import SwiftUI
import ZadurKit

/// How the Verlauf shows a signature, on the Mac and on the device.
extension SignatureInfo.State {
    var symbol: String {
        switch self {
        case .good, .unknownKey: "checkmark.seal"
        case .expired: "checkmark.seal.fill"
        case .bad: "xmark.seal.fill"
        case .cannotCheck, .unsigned: "questionmark.diamond"
        }
    }

    var color: Color {
        switch self {
        case .good: .green
        case .unknownKey, .cannotCheck, .unsigned: .secondary
        case .expired: .orange
        case .bad: .red
        }
    }
}
