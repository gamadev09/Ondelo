import SwiftUI

// Colours, type and glass live in `Design/DesignSystem.swift`.

/// The account picture in a 44pt glass circle, top right on every tab (Android's
/// toolbar avatar). Opens Settings.
struct AccountButton: View {
    @Environment(AuthStore.self) private var auth

    var body: some View {
        NavigationLink(value: Route.settings) {
            Group {
                if let url = Artwork.url(auth.account?.avatarUrl, size: 120) {
                    ArtworkView(url: url, circle: true).padding(5)
                } else {
                    Image(systemName: "person.fill").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
            .glassDisc(size: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }
}

/// Reusable 44pt circular glass top-bar action button matching Android `TOP_CONTROL_SIZE`.
struct TopGlassButton<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .foregroundStyle(.primary)
            .glassDisc(size: 44)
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
                Text(title).type(.headlineMedium).lineLimit(2)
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

/// On iPad, renders a left-aligned `Home`-style `displayLarge` title below the
/// navigation bar and hides the centered inline title behind the Top Floating Pill.
private struct OndeloPageTitle: ViewModifier {
    var title: String
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if horizontalSizeClass == .regular {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    Text(title)
                        .type(.displayLarge)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, pageGutter)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .background(Color.sonoraBackground)
                }
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content.navigationTitle(title)
        }
    }
}

extension View {
    func ondeloPageTitle(_ title: String) -> some View {
        modifier(OndeloPageTitle(title: title))
    }
}
