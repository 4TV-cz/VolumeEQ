import Observation
import ServiceManagement

/// Wraps `SMAppService.mainApp` so the settings toggle reflects the real login-item state.
@MainActor
@Observable
final class LoginItemController {
    private(set) var isEnabled = SMAppService.mainApp.status == .enabled
    private(set) var error: String?

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            // Fails for unbundled `swift run` builds; works for the bundled, signed app.
            self.error = error.localizedDescription
        }
        isEnabled = SMAppService.mainApp.status == .enabled
    }
}
