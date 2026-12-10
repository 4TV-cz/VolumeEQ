import AudioDevices
import SwiftUI

/// Settings → Devices: which devices the menu bar panel offers. Output and input are separate, so a device can be
/// hidden as an input and still be used as an output.
struct DevicesSettingsPane: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        Form {
            section(.output, title: "Output Devices", devices: model.outputDevices)
            section(.input, title: "Input Devices", devices: model.inputDevices)
        }
        .formStyle(.grouped)
    }

    private func section(_ direction: AudioDirection, title: String, devices: [AudioDevice]) -> some View {
        Section {
            if devices.isEmpty {
                Text("No devices").foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                Toggle(isOn: Binding(
                    get: { !model.isHidden(device, direction) },
                    set: { model.setHidden(!$0, device, direction) }
                )) {
                    Label {
                        Text(device.name)
                        Text(device.transportType.label)
                    } icon: {
                        Image(systemName: device.transportType.symbolName(for: direction))
                    }
                }
                .help("Show \(device.name) in the menu bar panel")
                .accessibilityLabel(device.name)
            }
        } header: {
            Text(title)
        } footer: {
            if direction == .input {
                Text("Switch a device off to hide it in the menu bar panel: in the Output and Input pickers and in each app's output picker. It keeps working, and the device in use is always listed. Virtual devices are installed by other apps, for example meeting apps for sharing your computer's sound.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
