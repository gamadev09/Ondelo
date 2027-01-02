import AVFoundation
import AVKit
import MediaPlayer
import Observation
import SwiftUI

/// Unified audio output drawer matching Android's `UnifiedAudioOutput.kt`:
/// shows the active output with a sleek always-visible volume slider, inline
/// Ondelo TV remote when connected, AirPlay/Bluetooth picker, and concurrently
/// discovered Google Cast, DLNA / UPnP, and Ondelo TV receivers.
struct AudioOutputSheet: View {
    var onDismiss: () -> Void
    @Environment(PlayerController.self) private var player
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var outputManager: OutputManager { OutputManager.shared }
    private var tvRemote: TvRemoteController { TvRemoteController.shared }
    @State private var searching = true
    @State private var triggerAirPlay = false
    @State private var simulatorNote: String?
    @State private var systemVolume = SystemVolumeController()
    @State private var dragOffset: CGFloat = 0

    private var isPadStyle: Bool {
        UIDevice.current.userInterfaceIdiom == .pad || sizeClass == .regular
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let phoneShape = UnevenRoundedRectangle(
            topLeadingRadius: 26,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 26,
            style: .continuous
        )

        VStack(spacing: 0) {
            Capsule()
                .fill(.white.opacity(0.32))
                .frame(width: 36, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 6)

            HStack {
                Text("Audio Output")
                    .font(.inter(18, .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 12)

            ViewThatFits(in: .vertical) {
                drawerContent
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    drawerContent
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 540)
            }
        }
        .padding(.bottom, isPadStyle ? 16 : 24)
        .frame(maxWidth: 520)
        .background {
            if isPadStyle {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(Color(hex: 0x161618).opacity(0.88))
                }
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            } else {
                ZStack {
                    phoneShape.fill(.ultraThinMaterial)
                    phoneShape.fill(Color(hex: 0x161618).opacity(0.88))
                }
                .overlay(phoneShape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            }
        }
        .padding(.horizontal, isPadStyle ? 16 : 0)
        .padding(.bottom, isPadStyle ? 12 : 0)
        .offset(y: max(0, dragOffset))
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    if value.translation.height > 0 {
                        dragOffset = value.translation.height
                    }
                }
                .onEnded { value in
                    if value.translation.height > 80 || value.predictedEndTranslation.height > 220 {
                        onDismiss()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear {
            try? AVAudioSession.sharedInstance().setActive(true)
            systemVolume.start()
            outputManager.refreshLocalRoute()
            outputManager.beginDiscovery()
        }
        .onDisappear {
            systemVolume.stop()
            outputManager.endDiscovery()
        }
        .task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            searching = false
        }
        #if !targetEnvironment(simulator)
        .background {
            SystemVolumeBridge(controller: systemVolume)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
        }
        #endif
    }

    private var drawerContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            activeOutputCard

            if let tv = tvRemote.connectedDevice {
                tvRemoteCard(tv)
            }

            if let error = outputManager.errorMessage ?? tvRemote.error {
                Text(error)
                    .type(.bodySmall)
                    .foregroundStyle(Color(hex: 0xFF8A80))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let simulatorNote {
                Text(simulatorNote)
                    .type(.bodySmall)
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            VStack(spacing: 2) {
                Text("AirPlay · Cast · DLNA · TV")
                    .type(.labelMedium)
                    .foregroundStyle(.white)
                Text("Available devices")
                    .type(.labelSmall)
                    .foregroundStyle(.white.opacity(0.62))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 2)

            VStack(spacing: 8) {
                // Return to this device when casting or on TV Remote.
                if outputManager.activeProtocol != nil {
                    deviceRow(
                        icon: outputManager.localRouteSymbol,
                        title: outputManager.localRouteName,
                        subtitle: "This \(DeviceName.short)",
                        isBusy: false
                    ) {
                        outputManager.returnToPhone()
                    }
                }

                airPlayRow

                let candidates = outputManager.discoveredDevices.filter { !$0.connected }
                ForEach(candidates) { device in
                    deviceRow(
                        icon: device.protocol.symbol,
                        title: device.name,
                        subtitle: device.connecting ? "Connecting to \(device.protocol.rawValue)…" : device.protocol.rawValue,
                        isBusy: device.connecting
                    ) {
                        outputManager.connect(device)
                    }
                }

                if candidates.isEmpty {
                    HStack(spacing: 10) {
                        if searching {
                            ProgressView().tint(.white.opacity(0.75))
                        }
                        Text(searching ? "Searching local network…" : "No other network devices found")
                            .type(.bodySmall)
                            .foregroundStyle(.white.opacity(0.64))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 68)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 4)
    }

    private var airPlayRow: some View {
        HStack(spacing: 14) {
            #if targetEnvironment(simulator)
            Image(systemName: "airplayaudio")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.10), in: Circle())
            #else
            NativeAirPlayPicker(trigger: $triggerAirPlay)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.10), in: Circle())
            #endif

            Button {
                #if targetEnvironment(simulator)
                simulatorNote = "AirPlay & Bluetooth route picking is only available on a physical iPhone or iPad. Google Cast, DLNA, and Ondelo TV work in Simulator."
                #else
                triggerAirPlay = true
                #endif
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AirPlay & Bluetooth").type(.bodyLarge).foregroundStyle(.white).lineLimit(1)
                        Text("Apple TV, HomePod, AirPods & speakers").type(.bodySmall).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var activeOutputCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: outputManager.activeOutputSymbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.white.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(outputManager.activeOutputName)
                        .type(.titleMedium)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(activeSubtitle)
                        .type(.bodySmall)
                        .foregroundStyle(.white.opacity(0.68))
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }

            if outputManager.activeProtocol == .cast || outputManager.activeProtocol == .dlna {
                VolumeBarSlider(value: Binding(
                    get: { player.outputVolume },
                    set: { player.outputVolume = $0 }
                ))
            } else if outputManager.activeProtocol != .tvRemote {
                #if targetEnvironment(simulator)
                VolumeBarSlider(value: Binding(
                    get: { player.volume },
                    set: { player.volume = $0 }
                ))
                #else
                VolumeBarSlider(value: Binding(
                    get: { systemVolume.level },
                    set: { systemVolume.set($0) }
                ))
                #endif
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var activeSubtitle: String {
        if let proto = outputManager.activeProtocol {
            return "Connected · \(proto.rawValue)"
        }
        if outputManager.isAirPlayActive {
            return "Connected · AirPlay"
        }
        return "Playing"
    }

    private func tvRemoteCard(_ device: TvRemoteController.TvDevice) -> some View {
        let status = tvRemote.status
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(status?.title ?? device.name)
                        .type(.titleSmall)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(status?.artist ?? "Ondelo TV")
                        .type(.bodySmall)
                        .foregroundStyle(.white.opacity(0.64))
                        .lineLimit(1)
                }
                Spacer()
                Button("Disconnect") { outputManager.returnToPhone() }
                    .font(.inter(12, .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 24) {
                Spacer()
                Button { tvRemote.previous() } label: {
                    Image(systemName: "backward.fill").font(.system(size: 20)).frame(width: 40, height: 40)
                }
                Button { tvRemote.playPause() } label: {
                    Image(systemName: status?.isPlaying == true ? "pause.fill" : "play.fill")
                        .font(.system(size: 24))
                        .frame(width: 48, height: 48)
                        .background(Color.white.opacity(0.16), in: Circle())
                }
                Button { tvRemote.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 20)).frame(width: 40, height: 40)
                }
                Spacer()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)

            VolumeBarSlider(value: Binding(
                get: { Double(status?.volumePercent ?? 50) / 100.0 },
                set: { tvRemote.setVolume(percent: Int(($0 * 100).rounded())) }
            ))

            if let song = player.currentSong {
                Button { tvRemote.playSong(song) } label: {
                    Label("Play Current Song on TV", systemImage: "play.tv")
                        .font(.inter(14, .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func deviceRow(
        icon: String,
        title: String,
        subtitle: String,
        isBusy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).type(.bodyLarge).foregroundStyle(.white).lineLimit(1)
                    Text(subtitle).type(.bodySmall).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer()
                if isBusy {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Sleek capsule volume slider matching Android's `AudioOutputSheet` that is
/// always visible on both iOS Simulator and physical devices.
private struct VolumeBarSlider: View {
    @Binding var value: Double
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: value <= 0.01 ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 16)

            GeometryReader { geo in
                let fraction = min(max(value, 0), 1)
                let height: CGFloat = dragging ? 10 : 7
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: height)
                    Capsule()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: max(height, geo.size.width * fraction), height: height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            dragging = true
                            guard geo.size.width > 0 else { return }
                            value = min(max(drag.location.x / geo.size.width, 0), 1)
                        }
                        .onEnded { _ in
                            dragging = false
                        }
                )
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: dragging)
            }
            .frame(height: 24)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 18)
        }
    }
}

/// Bridges `AVAudioSession.outputVolume` KVO and a hidden `MPVolumeView` slider
/// for smooth hardware/AirPlay volume control on physical iOS devices.
@Observable
@MainActor
private final class SystemVolumeController {
    var level: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    fileprivate weak var slider: UISlider?
    private var observation: NSKeyValueObservation?

    func start() {
        let session = AVAudioSession.sharedInstance()
        level = Double(session.outputVolume)
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let newValue = change.newValue else { return }
            Task { @MainActor in
                self?.level = Double(newValue)
            }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
    }

    func set(_ newValue: Double) {
        let clamped = max(0, min(1, newValue))
        level = clamped
        slider?.setValue(Float(clamped), animated: false)
    }
}

#if !targetEnvironment(simulator)
private struct SystemVolumeBridge: UIViewRepresentable {
    let controller: SystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        if let slider = view.subviews.first(where: { $0 is UISlider }) as? UISlider {
            controller.slider = slider
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if controller.slider == nil, let slider = uiView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            controller.slider = slider
        }
    }
}

/// Real, visible, unmodified `AVRoutePickerView` so physical iOS devices present
/// the native AirPlay / Bluetooth route picker cleanly.
private struct NativeAirPlayPicker: UIViewRepresentable {
    @Binding var trigger: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .white
        picker.prioritizesVideoDevices = false
        picker.accessibilityLabel = "AirPlay & Bluetooth"
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        guard trigger else { return }
        DispatchQueue.main.async {
            trigger = false
            Self.sendTap(in: uiView)
        }
    }

    private static func sendTap(in view: UIView) -> Bool {
        for subview in view.subviews {
            if let control = subview as? UIControl {
                control.sendActions(for: .touchUpInside)
                return true
            }
            if sendTap(in: subview) { return true }
        }
        return false
    }
}
#endif
