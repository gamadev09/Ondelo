import AVFoundation
import SwiftUI

/// Displays static `ArtworkView` immediately, then crossfades in Apple Music's
/// looping HLS animated album art when available.
struct AnimatedArtworkView: View {
    let title: String?
    let artist: String?
    let album: String?
    let artworkURL: URL?
    let localFile: URL?
    var cornerRadius: CGFloat = 10
    var isPlaying: Bool = true

    @State private var videoURL: URL?
    @State private var videoReady = false
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ZStack {
            ArtworkView(url: artworkURL, localFile: localFile, cornerRadius: cornerRadius)

            if settings.animatedCanvas, let videoURL {
                LoopingHLSPlayerView(url: videoURL, isPlaying: isPlaying) {
                    withAnimation(.easeInOut(duration: 0.35)) {
                        videoReady = true
                    }
                }
                .opacity(videoReady ? 1 : 0)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .task(id: "\(settings.animatedCanvas)|\(artist ?? "")|\(album ?? "")|\(title ?? "")") {
            videoReady = false
            videoURL = nil
            guard settings.animatedCanvas, let title, !title.isEmpty, let artist, !artist.isEmpty else { return }
            let fetched = await AnimatedArtworkService.shared.videoURL(
                title: title,
                artist: artist,
                album: album
            )
            if !Task.isCancelled {
                videoURL = fetched
            }
        }
    }
}

struct LoopingHLSPlayerView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let onReady: () -> Void
    #if os(iOS)
    @Environment(\.artworkGlow) private var glow
    @Environment(\.liveMeshSource) private var liveMesh
    /// Seconds between the frames whose colours the page's background takes.
    static let sampleEvery = 0.4
    #endif

    func makeCoordinator() -> Coordinator { Coordinator(onReady: onReady) }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        let item = AVPlayerItem(url: url)
        let queue = AVQueuePlayer()
        queue.isMuted = true
        queue.actionAtItemEnd = .none
        queue.preventsDisplaySleepDuringVideoPlayback = false
        let looper = AVPlayerLooper(player: queue, templateItem: item)
        view.playerLayer.player = queue
        view.playerLayer.videoGravity = .resizeAspectFill
        context.coordinator.player = queue
        context.coordinator.looper = looper
        context.coordinator.observe(layer: view.playerLayer)
        if isPlaying { queue.play() }
        #if os(iOS)
        if glow != nil || liveMesh != nil { context.coordinator.sample(into: glow, liveMesh: liveMesh) }
        #endif
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if isPlaying {
            context.coordinator.player?.play()
        } else {
            context.coordinator.player?.pause()
        }
    }

    static func dismantleUIView(_ uiView: PlayerLayerView, coordinator: Coordinator) {
        coordinator.teardown()
        uiView.playerLayer.player = nil
    }

    final class Coordinator: NSObject {
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        private var statusObs: NSKeyValueObservation?
        private let onReady: () -> Void
        private var notified = false

        init(onReady: @escaping () -> Void) {
            self.onReady = onReady
        }

        /// The looper plays copies of the template item, which itself never
        /// becomes ready, so wait for the layer to have a frame to show.
        func observe(layer: AVPlayerLayer) {
            statusObs = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard let self, !self.notified, layer.isReadyForDisplay else { return }
                self.notified = true
                DispatchQueue.main.async { self.onReady() }
            }
        }

        #if os(iOS)
        private var sampling: Timer?

        func sample(into glow: ArtworkGlow?, liveMesh: LiveMeshSource?) {
            // The looper plays several copies of the video in turn, and each needs its own output.
            let outputs = NSMapTable<AVPlayerItem, AVPlayerItemVideoOutput>.weakToStrongObjects()
            var last = 0.0
            // Asked often, because a frame isn't always ready; taken no more than once every `sampleEvery`.
            sampling = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self, weak glow, weak liveMesh] _ in
                let now = CACurrentMediaTime()
                guard now - last >= LoopingHLSPlayerView.sampleEvery - 0.05,
                      let player = self?.player, player.rate > 0,
                      let item = player.currentItem,
                      glow != nil || liveMesh != nil else { return }
                guard let output = outputs.object(forKey: item) else {
                    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                    item.add(output)
                    outputs.setObject(output, forKey: item)
                    return
                }
                let time = item.currentTime()
                guard output.hasNewPixelBuffer(forItemTime: time),
                      let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
                last = now
                MainActor.assumeIsolated {
                    glow?.show(frame: frame)
                    liveMesh?.show(frame: frame)
                }
            }
        }
        #endif

        func teardown() {
            #if os(iOS)
            sampling?.invalidate()
            sampling = nil
            #endif
            statusObs?.invalidate()
            statusObs = nil
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player = nil
        }
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// The motion artwork filling the whole player, behind everything, the way Apple Music shows it:
/// the 3:4 video where the album has one, otherwise the square one scaled up.
struct FullScreenArtworkVideo: View {
    let url: URL
    let isPlaying: Bool
    @State private var ready = false

    var body: some View {
        LoopingHLSPlayerView(url: url, isPlaying: isPlaying) {
            withAnimation(.easeInOut(duration: 0.6)) { ready = true }
        }
        .id(url)
        .opacity(ready ? 1 : 0)
        .allowsHitTesting(false)
        .onChange(of: url) { ready = false }
    }
}
