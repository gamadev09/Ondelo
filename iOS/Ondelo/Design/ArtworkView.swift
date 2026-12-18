import SwiftUI

/// Remote artwork with a soft placeholder; prefers the offline copy of a downloaded song.
struct ArtworkView: View {
    var url: URL?
    var localFile: URL? = nil
    var cornerRadius: CGFloat = 6
    var circle = false

    var body: some View {
        // Color.clear takes the size it's offered, so a widescreen image fills
        // and is cropped to that box instead of spilling past it.
        Color.clear
            .overlay {
                if let localFile, let image = UIImage(contentsOfFile: localFile.path) {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFill()
                        default: placeholder
                        }
                    }
                }
            }
            .clipShape(circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
            .contentShape(Rectangle())
    }

    private var placeholder: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.15))
            Image(systemName: "music.note").foregroundStyle(.secondary)
        }
    }
}

extension Image {
    init(platformImage image: UIImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}
