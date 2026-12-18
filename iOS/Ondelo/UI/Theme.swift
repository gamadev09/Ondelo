import SwiftUI

// Colours, type and glass live in `Design/DesignSystem.swift`.

/// The account picture in a glass circle, top right on every tab (Android's
/// toolbar avatar). Opens Settings.
struct AccountButton: View {
    @Environment(AuthStore.self) private var auth

    var body: some View {
        #if os(macOS)
        EmptyView()  // The sidebar has it.
        #else
        NavigationLink(value: Route.settings) {
            Group {
                if let url = Artwork.url(auth.account?.avatarUrl, size: 120) {
                    ArtworkView(url: url, circle: true).padding(6)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
            .glassDisc()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        #endif
    }
}

/// A shelf or page heading (`SectionHeader`).
struct SectionHeader: View {
    var title: String
    var subtitle: String = ""
    var showAll: Route? = nil

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).type(.titleMedium).lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle).type(.bodyMedium).foregroundStyle(Color.sonoraSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let showAll {
                NavigationLink(value: showAll) {
                    Text("Show all").type(.titleSmall).foregroundStyle(Color.sonoraSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, pageGutter)
        .padding(.vertical, 10)
    }
}
