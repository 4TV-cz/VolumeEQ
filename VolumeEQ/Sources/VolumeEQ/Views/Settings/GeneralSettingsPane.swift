import SwiftUI

/// Settings → General: login item, menu bar panel behaviour, volume keys and reset.
struct GeneralSettingsPane: View {
    @Environment(MixerModel.self) private var model
    let loginItem: LoginItemController
    let navigation: SettingsNavigation

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { loginItem.setEnabled($0) }
                ))
                if let error = loginItem.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Menu Bar Panel") {
                Toggle("Keep the menu bar panel open while an EQ editor is open", isOn: Binding(
                    get: { model.keepsPanelOpenWhileEditing },
                    set: { model.setKeepsPanelOpenWhileEditing($0) }
                ))
            }

            Section {
                Toggle("Use volume keys for outputs without volume control", isOn: Binding(
                    get: { model.volumeKeysEnabled },
                    set: { model.setVolumeKeysEnabled($0) }
                ))
                if model.volumeKeysEnabled && !model.accessibilityTrusted {
                    LabeledContent {
                        Button("Show Permissions") { navigation.pane = .permissions }
                    } label: {
                        Label("Needs the Accessibility permission", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Volume Keys")
            } footer: {
                Text("For displays and HDMI/DisplayPort outputs that macOS can't change the volume of, the keyboard volume keys control VolumeEQ's software volume instead (Shift-Option for fine steps). Other devices are left to macOS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Reset") {
                Button("Reset All App Settings", role: .destructive) { model.resetAllApps() }
            }
        }
        .formStyle(.grouped)
    }
}
