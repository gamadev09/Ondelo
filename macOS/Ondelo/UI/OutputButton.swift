import AppKit
import SwiftUI

/// Where the sound goes: this Mac's outputs, speakers on the network, or the
/// system's AirPlay picker.
struct OutputButton: View {
    var size: CGFloat = 15
    /// Puts the volume at the top of the list, for players with no slider of their own.
    var showsVolume = false
    @State private var open = false
    private var remote: String? { PlayerController.shared.remoteName }

    var body: some View {
        BarButton(icon: remote != nil ? "hifispeaker.fill" : OutputDevices.shared.current?.icon ?? "airplay.audio",
                  label: "Sound Output", active: remote != nil, size: size) { open = true }
            .popover(isPresented: $open) {
                VStack(spacing: 0) {
                    if showsVolume {
                        VolumeSlider().padding(.horizontal, 16).padding(.top, 14)
                        Divider().padding(.top, 10)
                    }
                    OutputList()
                }
                .frame(width: 310)
            }
            #if DEBUG
            .onAppear { if showsVolume, UserDefaults.standard.bool(forKey: "SonoraDebugOutput") { open = true } }
            #endif
    }
}

private struct OutputList: View {
    private var outputs: OutputDevices { .shared }
    private var network: SpeakerBrowser { .shared }
    private var local: Bool { PlayerController.shared.remoteName == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                heading("This Mac")
                row("System Output", "macwindow", chosen: local && outputs.followsSystem) { choose(nil) }
                ForEach(outputs.all) { device in
                    row(device.name, device.icon, chosen: local && !outputs.followsSystem && outputs.pickedUID == device.uid) { choose(device) }
                }
                heading("On Your Network").padding(.top, 8)
                ForEach(network.speakers) { speaker in
                    row(speaker.name, "hifispeaker", detail: speaker.kindName, chosen: !local && network.connected == speaker.id,
                        busy: network.connecting == speaker.id) { network.connect(to: speaker) }
                }
                if let error = network.error {
                    Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 8)
                } else if network.speakers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking for Chromecast and DLNA speakers").foregroundStyle(.secondary)
                    }
                    .font(.callout).padding(8)
                }
                Divider().padding(.vertical, 6)
                // AirPlay speakers become the system output there, and Sonora follows.
                row("AirPlay and Sound Settings…", "airplay.audio", chosen: false) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                }
            }
            .padding(12)
        }
        .frame(width: 310)
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            #if DEBUG
            // Looking asks for network permission; a test run shouldn't.
            if UserDefaults.standard.bool(forKey: "SonoraDebugOutput") { return }
            #endif
            network.start()
        }
        .onDisappear { network.stop() }
    }

    private func choose(_ device: OutputDevice?) {
        outputs.pick(device)
        network.disconnect()
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 2)
    }

    private func row(_ title: String, _ icon: String, detail: String? = nil, chosen: Bool, busy: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) } else if chosen { Image(systemName: "checkmark").foregroundStyle(Color.sonoraAccent) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
            .rowHover()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
