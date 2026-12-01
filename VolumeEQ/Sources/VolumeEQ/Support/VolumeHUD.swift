import AppKit
import Observation
import SwiftUI

/// A small on-screen volume indicator, shown when VolumeEQ handles the volume keys (software volume).
@MainActor
final class VolumeHUD {
    @MainActor
    @Observable
    final class State {
        var volume: Float = 0
        var isMuted = false
        var deviceName = ""
    }

    private let state = State()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(volume: Float, isMuted: Bool, deviceName: String) {
        state.volume = volume
        state.isMuted = isMuted
        state.deviceName = deviceName

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 140))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_300))
            guard !Task.isCancelled, let panel = self?.panel else { return }
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 92),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: VolumeHUDView(state: state))
        return panel
    }
}

private struct VolumeHUDView: View {
    let state: VolumeHUD.State

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title2)
                    .frame(width: 28)
                ProgressView(value: state.isMuted ? 0 : Double(state.volume))
                    .progressViewStyle(.linear)
            }
            Text(state.deviceName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(16)
        .frame(width: 240, height: 92)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var symbol: String {
        if state.isMuted || state.volume == 0 { return "speaker.slash.fill" }
        if state.volume < 0.34 { return "speaker.wave.1.fill" }
        if state.volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}
