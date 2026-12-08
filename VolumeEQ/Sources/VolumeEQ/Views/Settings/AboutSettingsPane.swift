import SwiftUI

/// Settings → About: version, build number and release date.
struct AboutSettingsPane: View {
    private let info = BuildInfo.current

    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: info.version)
                LabeledContent("Build", value: info.build)
                if let released = info.releaseDate {
                    LabeledContent("Released", value: released.formatted(date: .long, time: .shortened))
                } else if let built = info.executableDate {
                    LabeledContent("Built", value: built.formatted(date: .long, time: .shortened) + " · development build")
                }
            } header: {
                header
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [.accentColor, .accentColor.opacity(0.7)],
                                             startPoint: .top, endPoint: .bottom))
                )
            Text("VolumeEQ")
                .font(.title2.bold())
                .foregroundStyle(.primary)
            Text("Per-app volume, equalizer and routing for macOS")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .textCase(nil)
    }
}
