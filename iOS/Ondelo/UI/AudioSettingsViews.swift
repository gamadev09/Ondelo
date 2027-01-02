import SwiftUI

/// Android's equalizer: 7 bands (60 Hz – 14 kHz) with its presets and
/// left/right balance, applied live.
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
                LabeledContent("Balance") {
                    Slider(value: $settings.balance, in: -1...1, step: 0.05)
                }
                Button("Reset") {
                    settings.equalizerBands = EqualizerPreset.flat.bands
                    settings.equalizerPreamp = 0
                    settings.balance = 0
                }
            } footer: {
                Text("Songs streamed as HLS (rare) play without the equalizer.")
            }
        }
        .navigationTitle("Equalizer")
        .onChange(of: settings.equalizerBands) { _, _ in player.applyEqualizer() }
        .onChange(of: settings.equalizerEnabled) { _, _ in player.applyEqualizer() }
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
                Capsule().fill(Color.primary).frame(width: 4, height: max(0, height * fraction))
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
