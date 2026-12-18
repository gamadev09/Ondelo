import SwiftUI

struct SettingsWindow: View {
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            SettingsView().sonoraDestinations()
        }
        .background(ToolbarFix())
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "SonoraDebugParty") { path = [.listenTogether] } }
        #endif
    }

    /// Settings windows centre their toolbar for tabs, which squashes the back button. Use an ordinary one.
    private struct ToolbarFix: NSViewRepresentable {
        final class Probe: NSView {
            private var watch: NSKeyValueObservation?

            override func viewDidMoveToWindow() {
                watch = window?.observe(\.toolbarStyle, options: [.initial, .new]) { window, _ in
                    MainActor.assumeIsolated {
                        if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
                    }
                }
            }
        }

        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ nsView: Probe, context: Context) {}
    }
}

/// A switch in the app's white: the system's has a white knob, which would vanish on it.
struct SonoraSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Button { configuration.isOn.toggle() } label: {
                Capsule()
                    .fill(.primary.opacity(configuration.isOn ? 0.95 : 0.16))
                    .frame(width: 36, height: 21)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? Color.onSonoraAccent : .white).padding(2.5)
                    }
                    .animation(.snappy(duration: 0.2), value: configuration.isOn)
            }
            .buttonStyle(.plain)
        } label: {
            configuration.label
        }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}
