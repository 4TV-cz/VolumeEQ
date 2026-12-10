import AppKit
import AudioDSP
import SwiftUI
import UniformTypeIdentifiers

/// The equalizer preset dropdown: built-in presets, your saved presets, save/delete and AutoEq import.
/// Shared by the menu bar panel (every channel strip with an EQ) and the equalizer editor so both offer exactly the same choices.
struct EqualizerPresetMenu: View {
    enum Style {
        /// A slot in a channel strip, like the other dropdowns in the menu bar panel.
        case panel
        /// Standard bordered pop-up button, for regular windows.
        case window
    }

    @Environment(MixerModel.self) private var model
    let target: EqualizerTarget
    var style: Style = .window

    var body: some View {
        let title = model.equalizer(for: target).presetName ?? "Custom"
        switch style {
        case .panel:
            PanelMenu(title: title, help: "Equalizer preset: \(title)") { items }
        case .window:
            Menu { items } label: { Text(title).lineLimit(1) }
                .fixedSize()
                .help("Equalizer preset")
        }
    }

    @ViewBuilder
    private var items: some View {
        let equalizer = model.equalizer(for: target)
        Section("Built-in") {
            ForEach(EqualizerPreset.builtIn) { preset in
                CheckmarkItem(title: preset.name, isSelected: equalizer.presetName == preset.name) {
                    EqualizerPresetActions.apply(preset, to: target, model: model)
                }
            }
        }
        if !model.customPresets.isEmpty {
            Section("My Presets") {
                ForEach(model.customPresets) { preset in
                    CheckmarkItem(title: preset.name, isSelected: equalizer.presetName == preset.name) {
                        model.setEqualizer(preset.equalizer, for: target)
                    }
                }
            }
        }
        Divider()
        Button("Save as Preset…") { EqualizerPresetActions.saveAsPreset(target: target, model: model) }
        if let current = model.customPresets.first(where: { $0.name == equalizer.presetName }) {
            Button("Delete “\(current.name)”", role: .destructive) { model.deleteCustomPreset(current) }
        }
        Divider()
        Button("Import AutoEq Profile…") { EqualizerPresetActions.importAutoEq(target: target, model: model) }
    }
}

@MainActor
enum EqualizerPresetActions {
    static func apply(_ preset: EqualizerPreset, to target: EqualizerTarget, model: MixerModel) {
        var updated = model.equalizer(for: target)
        updated.apply(preset)
        updated.isEnabled = true
        model.setEqualizer(updated, for: target)
    }

    static func saveAsPreset(target: EqualizerTarget, model: MixerModel) {
        NSApp.activate() // dialogs from the menu bar panel must come to the front
        let alert = NSAlert()
        alert.messageText = "Save Preset"
        alert.informativeText = "Name for the current equalizer settings:"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = model.equalizer(for: target).presetName ?? ""
        field.placeholderString = "My preset"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let preset = model.saveCustomPreset(named: name, from: model.equalizer(for: target))
        model.setEqualizer(preset.equalizer, for: target)
    }

    static func importAutoEq(target: EqualizerTarget, model: MixerModel) {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "Import AutoEq Profile"
        panel.message = "Choose a ParametricEQ.txt file from github.com/jaakkopasanen/AutoEq"
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let name = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: " ParametricEQ", with: "")
            model.setEqualizer(try AutoEqImport.parse(text, name: name), for: target)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't import the profile"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }
}
