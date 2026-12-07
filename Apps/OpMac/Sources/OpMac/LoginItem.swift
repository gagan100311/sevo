import Foundation
import ServiceManagement

/// "Open at login" via SMAppService (macOS 13+). Off until the user turns it on. Works only for a
/// signed app (Developer ID) installed in /Applications; elsewhere the status is `.notFound`.
@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem()

    @Published private(set) var status: SMAppService.Status = SMAppService.mainApp.status
    @Published private(set) var error: String?

    var isEnabled: Bool { status == .enabled || status == .requiresApproval }

    func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }

    func refresh() { status = SMAppService.mainApp.status }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    var statusText: String? {
        switch status {
        case .requiresApproval: "Allow it in System Settings > General > Login Items."
        case .notFound: "Available once the app is installed in Applications."
        default: nil
        }
    }
}
