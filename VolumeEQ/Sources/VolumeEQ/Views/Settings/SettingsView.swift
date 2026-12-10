import Observation
import SwiftUI

/// The panes of the Settings window, in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case devices
    case permissions
    case about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .devices: "Devices"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .devices: "hifispeaker.2"
        case .permissions: "hand.raised"
        case .about: "info.circle"
        }
    }
}

/// The Settings window's selected pane. Views can't keep `@State` in Command Line Tools builds, so the window
/// owns this object (and keeps it while closed: reopening shows the last pane).
@MainActor
@Observable
final class SettingsNavigation {
    var pane: SettingsPane = .general
}

/// Settings window: a sidebar of panes on the left, the selected pane on the right.
struct SettingsView: View {
    @Environment(MixerModel.self) private var model
    let loginItem: LoginItemController
    let navigation: SettingsNavigation

    static func present(model: MixerModel) {
        WindowPresenter.shared.show(id: "settings", title: "VolumeEQ Settings") {
            SettingsView(loginItem: LoginItemController(), navigation: SettingsNavigation()).environment(model)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 660, height: 460)
        .onAppear { model.refreshPermission() }
    }

    private var sidebar: some View {
        List(selection: Binding<SettingsPane?>(
            get: { navigation.pane },
            set: { if let pane = $0 { navigation.pane = pane } }
        )) {
            ForEach(SettingsPane.allCases) { pane in
                Label(pane.title, systemImage: pane.symbol)
                    .tag(pane)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 180)
    }

    @ViewBuilder
    private var detail: some View {
        switch navigation.pane {
        case .general: GeneralSettingsPane(loginItem: loginItem, navigation: navigation)
        case .devices: DevicesSettingsPane()
        case .permissions: PermissionsSettingsPane()
        case .about: AboutSettingsPane()
        }
    }
}
