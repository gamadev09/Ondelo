import SwiftUI

/// First-launch flow (Android `OnboardingScreen`): pick a name, then connect a
/// YouTube Music account or skip.
struct OnboardingView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AuthStore.self) private var auth
    @State private var page = 0
    @State private var name = ""
    @State private var showLogin = false
    @FocusState private var nameFocused: Bool

    private let nameLimit = 30

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.09, blue: 0.13), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            Group {
                if page == 0 { namePage.transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                               removal: .move(edge: .leading).combined(with: .opacity))) }
                else { connectPage.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                         removal: .move(edge: .trailing).combined(with: .opacity))) }
            }
            .padding(28)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear { name = settings.displayName }
        .onChange(of: auth.isSignedIn) { _, signedIn in
            if signedIn && page == 1 { finish() }
        }
        .sheet(isPresented: $showLogin) { LoginView() }
    }

    private var namePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Image(systemName: "waveform")
                .font(.system(size: 54, weight: .semibold))
                .foregroundStyle(Color.sonoraAccent)
            Text("Millions of songs, stream on Sonora")
                .font(.largeTitle.bold())
            Text("What should we call you?")
                .font(.title3.weight(.semibold))
                .padding(.top, 12)
            TextField("Your name", text: $name)
                .textContentType(.givenName)
                .submitLabel(.next)
                .focused($nameFocused)
                .onSubmit(next)
                .onChange(of: name) { _, value in if value.count > nameLimit { name = String(value.prefix(nameLimit)) } }
                .padding(14)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("Friends see this when you Listen Together. You can change it later in Settings.")
                .font(.footnote)
                .opacity(0.6)
            Spacer()
            pill("Next", disabled: name.trimmingCharacters(in: .whitespaces).isEmpty, action: next)
        }
    }

    private var connectPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { withAnimation(.spring(response: 0.45)) { page = 0 } } label: {
                Label("Back", systemImage: "chevron.left").font(.body.weight(.medium))
            }
            Spacer()
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 54, weight: .semibold))
                .foregroundStyle(Color.sonoraAccent)
            Text("Connect your YouTube account")
                .font(.largeTitle.bold())
            Text("Bring your library, playlists and mixes with you, and start a Listen Together party with friends.")
                .opacity(0.75)
            Spacer()
            pill("Sign in with Google") { showLogin = true }
            Button("Skip sign in", action: finish)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .opacity(0.8)
        }
    }

    private func pill(_ title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(disabled ? .white : Color.onSonoraAccent)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(disabled ? Color.white.opacity(0.15) : Color.sonoraAccent, in: Capsule())
        }
        .disabled(disabled)
    }

    private func next() {
        let chosen = name.trimmingCharacters(in: .whitespaces)
        guard !chosen.isEmpty else { return }
        nameFocused = false
        settings.displayName = chosen
        if auth.isSignedIn { finish() } else { withAnimation(.spring(response: 0.45)) { page = 1 } }
    }

    private func finish() {
        settings.onboardingDone = true
    }
}
