import SwiftUI

/// Minimalist OLED Now Playing screen for Ondelo on Apple Watch.
struct WatchNowPlayingView: View {
    @Environment(WatchSessionManager.self) private var session

    var body: some View {
        @Bindable var bindable = session
        ZStack {
            Color.black.ignoresSafeArea()

            if !session.hasTrack {
                VStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Not Playing")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Start Ondelo on iPhone")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                }
                .padding()
            } else {
                VStack(spacing: 10) {
                    VStack(spacing: 2) {
                        Text(session.title)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(session.artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)

                    ProgressView(value: session.progress)
                        .tint(.white)
                        .padding(.horizontal, 10)

                    HStack(spacing: 14) {
                        Button { session.send("previous") } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 16))
                        }
                        .buttonStyle(.plain)

                        Button { session.send("togglePlay") } label: {
                            ZStack {
                                Circle().fill(.white).frame(width: 44, height: 44)
                                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.black)
                            }
                        }
                        .buttonStyle(.plain)

                        Button { session.send("next") } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 16))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Button { session.send("toggleLike") } label: {
                            Image(systemName: session.isLiked ? "heart.fill" : "heart")
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        NavigationLink(destination: WatchQueueView()) {
                            Image(systemName: "list.bullet")
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                }
                .focusable(true)
                .digitalCrownRotation(
                    $bindable.crownVolume,
                    from: 0.0,
                    through: 1.0,
                    by: 0.05,
                    sensitivity: .medium,
                    isContinuous: false,
                    isHapticFeedbackEnabled: true
                )
            }
        }
        .navigationTitle("Ondelo")
    }
}
