import SwiftUI

/// Settings → Permissions: the macOS privacy permissions VolumeEQ uses, their state and where to change them.
struct PermissionsSettingsPane: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("System Audio Recording") {
                    PermissionBadge(state: audioState)
                }
                Button("Open Privacy & Security…") { model.openPrivacySettings() }
            } header: {
                Text("Audio")
            } footer: {
                Text("Required. VolumeEQ processes the audio of other apps to change their volume, apply equalizers and route them to other outputs. Audio never leaves your Mac. macOS asks the first time VolumeEQ processes an app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Accessibility") {
                    PermissionBadge(state: accessibilityState)
                }
                Button("Open Accessibility Settings…") { model.openAccessibilitySettings() }
            } header: {
                Text("Volume Keys")
            } footer: {
                Text("Only needed for “Use volume keys for outputs without volume control” in General: it lets VolumeEQ handle the keyboard volume keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshPermission() }
    }

    private var audioState: PermissionBadge.State {
        switch model.permission {
        case .authorized: .granted("Allowed")
        case .denied: .missing("Denied")
        case .notDetermined: .pending("Not requested yet")
        case .unknown: .pending("Unknown")
        }
    }

    private var accessibilityState: PermissionBadge.State {
        if model.accessibilityTrusted {
            return .granted(model.volumeKeysActive ? "Allowed · volume keys active" : "Allowed")
        }
        return model.volumeKeysEnabled ? .missing("Needed for the volume keys") : .notNeeded("Not needed (volume keys off)")
    }
}

/// A permission's state: a coloured symbol and a short label.
struct PermissionBadge: View {
    enum State {
        case granted(String)
        case pending(String)
        case missing(String)
        case notNeeded(String)
    }

    let state: State

    var body: some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private var text: String {
        switch state {
        case .granted(let text), .pending(let text), .missing(let text), .notNeeded(let text): text
        }
    }

    private var symbol: String {
        switch state {
        case .granted: "checkmark.circle.fill"
        case .pending: "questionmark.circle.fill"
        case .missing: "xmark.circle.fill"
        case .notNeeded: "minus.circle"
        }
    }

    private var color: Color {
        switch state {
        case .granted: .green
        case .pending: .orange
        case .missing: .red
        case .notNeeded: .secondary
        }
    }
}
