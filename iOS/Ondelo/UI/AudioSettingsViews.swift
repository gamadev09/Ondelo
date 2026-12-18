import SwiftUI

/// Android's equalizer: 7 bands (60 Hz – 14 kHz) with its presets, a
/// pre-amp and left/right balance, applied live.
struct EqualizerView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player

    private let labels = ["60", "150", "400", "1k", "2.5k", "6k", "14k"]

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle("Equalizer", isOn: $settings.equalizerEnabled)
                Picker("Preset", selection: Binding(
                    get: { EqualizerPreset.matching(settings.equalizerBands)?.rawValue ?? "Custom" },
                    set: { name in
                        if let preset = EqualizerPreset(rawValue: name) { settings.equalizerBands = preset.bands }
                    })) {
                    ForEach(EqualizerPreset.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    if EqualizerPreset.matching(settings.equalizerBands) == nil { Text("Custom").tag("Custom") }
                }
            }
            Section {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<7, id: \.self) { band in
                        VStack(spacing: 6) {
                            Text(String(format: "%+.0f", settings.equalizerBands[band]))
                                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            VerticalSlider(value: Binding(get: { settings.equalizerBands[band] },
                                                          set: { settings.equalizerBands[band] = ($0 * 2).rounded() / 2 }),
                                           range: -12...12)
                                .frame(height: 170)
                            Text(labels[band]).font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 8)
                .disabled(!settings.equalizerEnabled)
                .opacity(settings.equalizerEnabled ? 1 : 0.45)
            } header: {
                Text("Bands (dB)")
            }
            Section {
                LabeledContent("Pre-amp") {
                    Slider(value: $settings.equalizerPreamp, in: -12...6, step: 0.5)
                }
                LabeledContent("Balance") {
                    Slider(value: $settings.balance, in: -1...1, step: 0.05)
                }
                Button("Reset") {
                    settings.equalizerBands = EqualizerPreset.flat.bands
                    settings.equalizerPreamp = 0
                    settings.balance = 0
                }
            } footer: {
                Text("Turn the pre-amp down when boosting several bands to avoid clipping. Songs streamed as HLS (rare) play without the equalizer.")
            }
        }
        .navigationTitle("Equalizer")
        .onChange(of: settings.equalizerBands) { _, _ in player.applyEqualizer() }
        .onChange(of: settings.equalizerEnabled) { _, _ in player.applyEqualizer() }
        .onChange(of: settings.equalizerPreamp) { _, _ in player.applyEqualizer() }
        .onChange(of: settings.balance) { _, _ in player.applyEqualizer() }
    }
}

struct VerticalSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.secondary.opacity(0.25)).frame(width: 4)
                Capsule().fill(Color.sonoraAccent).frame(width: 4, height: max(0, height * fraction))
                Circle().fill(.white).shadow(radius: 1.5).frame(width: 22, height: 22)
                    .offset(y: -(height - 22) * fraction)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let f = 1 - min(max(drag.location.y / height, 0), 1)
                value = range.lowerBound + f * (range.upperBound - range.lowerBound)
            })
            .accessibilityElement()
            .accessibilityValue(String(format: "%.1f decibels", value))
            .accessibilityAdjustableAction { direction in
                value = min(max(value + (direction == .increment ? 1 : -1), range.lowerBound), range.upperBound)
            }
        }
    }
}

/// Crossfade, AutoMix, Skip silence, higher quality and the cache: the
/// transition and engine options.
struct PlaybackEngineSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player
    @State private var cacheBytes = 0

    var body: some View {
        @Bindable var settings = settings
        Section {
            NavigationLink(value: Route.equalizer) {
                LabeledContent("Equalizer", value: settings.equalizerEnabled
                               ? (EqualizerPreset.matching(settings.equalizerBands)?.rawValue ?? "Custom") : "Off")
            }
            VStack(alignment: .leading) {
                Text(settings.crossfadeSeconds == 0 ? "Crossfade: off (gapless)" : "Crossfade: \(Int(settings.crossfadeSeconds)) s")
                Slider(value: $settings.crossfadeSeconds, in: 0...12, step: 1)
            }
            Toggle("AutoMix", isOn: $settings.autoMix)
            Toggle("Skip silence", isOn: $settings.skipSilence)
            Toggle("Prefer 320 kbps when available", isOn: $settings.preferHigherQuality)
        } header: {
            Text("Transitions & Sound")
        } footer: {
            Text("AutoMix blends the end of one song into the start of the next, skipping dead air and matching their beats when both are clear. 320 kbps copies come from JioSaavn when it has the exact same recording.")
        }
        Section {
            Picker("Stream cache", selection: $settings.audioCacheLimitMB) {
                ForEach([200, 500, 1000, 2000, 5000], id: \.self) { Text($0 >= 1000 ? "\($0 / 1000) GB" : "\($0) MB").tag($0) }
            }
            Button("Clear Stream Cache (\(ByteCountFormatter.string(fromByteCount: Int64(cacheBytes), countStyle: .file)))") {
                player.clearStreamCache()
                cacheBytes = player.streamCacheBytes
            }
        } footer: {
            Text("Songs you stream are kept for instant replays and offline-safe skips, oldest dropped first.")
        }
        .onAppear { cacheBytes = player.streamCacheBytes }
    }
}
