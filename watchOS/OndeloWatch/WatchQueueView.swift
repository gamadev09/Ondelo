import SwiftUI

/// Up Next queue list on Apple Watch.
struct WatchQueueView: View {
    @Environment(WatchSessionManager.self) private var session

    var body: some View {
        List {
            if session.upNext.isEmpty {
                Text("Nothing up next")
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                ForEach(session.upNext) { track in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Up Next")
    }
}
