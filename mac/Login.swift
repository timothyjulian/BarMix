import Foundation
import ServiceManagement

enum Login {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static func set(_ enabled: Bool) throws {
        if enabled {
            if status == .requiresApproval {
                throw AudioFailure("Approve BarMix in System Settings → General → Login Items & Extensions.")
            }
            if status != .enabled { try SMAppService.mainApp.register() }
        } else if status == .enabled || status == .requiresApproval {
            try SMAppService.mainApp.unregister()
        }
    }

    static func report() {
        switch status {
        case .enabled: print("Open at Login enabled")
        case .notRegistered: print("Open at Login disabled")
        case .requiresApproval: print("Open at Login requires approval")
        case .notFound: print("Login item not found")
        @unknown default: print("Unknown login item status")
        }
    }
}
