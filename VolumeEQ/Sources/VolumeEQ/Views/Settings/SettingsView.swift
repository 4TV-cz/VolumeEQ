import AudioTaps
import Observation
import ServiceManagement
import SwiftUI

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

struct SettingsView: View {
    @Environment(MixerModel.self) private var model
    let loginItem: LoginItemController

    static func present(model: MixerModel) {
        WindowPresenter.shared.show(id: "settings", title: "VolumeEQ Settings") {
            SettingsView(loginItem: LoginItemController()).environment(model)
        }
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { loginItem.setEnabled($0) }
                ))
                if let error = loginItem.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Menu Panel") {
                Toggle("Keep the menu panel open while an equalizer editor is open", isOn: Binding(
                    get: { model.keepsPanelOpenWhileEditing },
                    set: { model.setKeepsPanelOpenWhileEditing($0) }
                ))
            }

            Section {
                Toggle("Use volume keys for outputs without volume control", isOn: Binding(
                    get: { model.volumeKeysEnabled },
                    set: { model.setVolumeKeysEnabled($0) }
                ))
                if model.volumeKeysEnabled {
                    LabeledContent("Accessibility") {
                        Text(model.accessibilityTrusted ? (model.volumeKeysActive ? "Allowed · active" : "Allowed") : "Needed")
                            .foregroundStyle(model.accessibilityTrusted ? .secondary : Color.red)
                    }
                    if !model.accessibilityTrusted {
                        Button("Open Accessibility Settings…") { model.openAccessibilitySettings() }
                    }
                }
            } header: {
                Text("Volume Keys")
            } footer: {
                Text("For displays and HDMI/DisplayPort outputs that macOS can't change the volume of, the keyboard volume keys control VolumeEQ's software volume instead (Shift-Option for fine steps). Other devices are left to macOS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Permissions") {
                LabeledContent("System Audio Recording") {
                    Text(permissionLabel)
                        .foregroundStyle(model.permission == .denied ? .red : .secondary)
                }
                Button("Open Privacy & Security…") { model.openPrivacySettings() }
            }

            Section("Reset") {
                Button("Reset All App Settings", role: .destructive) { model.resetAllApps() }
            }

            Section("About") {
                LabeledContent("Version", value: Self.version)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 580)
        .onAppear { model.refreshPermission() }
    }

    private var permissionLabel: String {
        switch model.permission {
        case .authorized: "Allowed"
        case .denied: "Denied"
        case .notDetermined: "Not requested yet"
        case .unknown: "Unknown"
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }
}
