import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Sheet for pasting a Spotify playlist or album link, matching its tracks on
/// YouTube Music, and saving the result to the account or this device.
struct SpotifyImportSheet: View {
    var onFinished: (() -> Void)? = nil

    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var saveToYouTube = true
    @State private var privacy: SpotifyImport.Privacy = .privateList

    private var importer: SpotifyImport { .shared }

    private var isBusy: Bool {
        switch importer.phase {
        case .reading, .matching: return true
        default: return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Copy a public Spotify playlist or album into Ondelo. Tracks are matched on YouTube Music by title, artist, and length.")
                        .type(.bodyMedium)
                        .foregroundStyle(Color.sonoraSecondary)

                    // Link input + Paste button
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SPOTIFY LINK")
                            .type(.labelSmall)
                            .foregroundStyle(Color.sonoraSecondary)
                            .padding(.horizontal, 4)

                        HStack(spacing: 10) {
                            TextField("https://open.spotify.com/playlist/...", text: $link)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                                .disabled(isBusy)
                                .font(.inter(15, .regular))
                                .submitLabel(.go)
                                .onSubmit { startImport() }

                            #if canImport(UIKit)
                            Button("Paste") {
                                if let pasted = UIPasteboard.general.string {
                                    link = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .font(.inter(13, .semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                            .disabled(isBusy)
                            #endif
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    // Destination & privacy (only when signed in)
                    if auth.isSignedIn {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("SAVE TO")
                                .type(.labelSmall)
                                .foregroundStyle(Color.sonoraSecondary)
                                .padding(.horizontal, 4)

                            Picker("Save to", selection: $saveToYouTube) {
                                Text("YouTube Music").tag(true)
                                Text("On This Device").tag(false)
                            }
                            .pickerStyle(.segmented)
                            .disabled(isBusy)

                            if saveToYouTube {
                                Picker("Privacy", selection: $privacy) {
                                    ForEach(SpotifyImport.Privacy.allCases) { option in
                                        Text(option.label).tag(option)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .disabled(isBusy)
                            }
                        }
                    }

                    // Phase status / progress / results
                    statusSection

                    // Primary action button
                    actionButton
                }
                .padding(pageGutter)
            }
            .background(Color.sonoraBackground)
            .navigationTitle("Import from Spotify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                saveToYouTube = auth.isSignedIn
            }
            .onDisappear {
                if !isBusy {
                    importer.reset()
                }
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch importer.phase {
        case .idle:
            EmptyView()

        case .reading:
            HStack(spacing: 12) {
                OndeloLoadingMark(size: 22)
                Text("Reading Spotify link…")
                    .type(.bodyMedium)
                    .foregroundStyle(Color.sonoraSecondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        case .matching(let done, let total):
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Matching tracks on YouTube Music…")
                        .type(.bodyMedium)
                    Spacer()
                    Text("\(done) / \(total)")
                        .type(.labelMedium)
                        .monospacedDigit()
                        .foregroundStyle(Color.sonoraSecondary)
                }
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .tint(Color.sonoraAccent)
            }
            .padding(14)
            .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        case .finished(let name, let matched, let total):
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Imported “\(name)”")
                            .type(.titleMedium)
                        Text("Matched \(matched) of \(total) tracks · Saved to \(importer.savedToYouTube ? "YouTube Music" : "this \(DeviceName.short)")")
                            .type(.bodySmall)
                            .foregroundStyle(Color.sonoraSecondary)
                    }
                }

                if !importer.unmatched.isEmpty {
                    Divider()
                    Text("Couldn't match (\(importer.unmatched.count))")
                        .type(.labelMedium)
                        .foregroundStyle(Color.sonoraSecondary)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(importer.unmatched, id: \.self) { track in
                            Text(track)
                                .type(.bodySmall)
                                .foregroundStyle(Color.sonoraSecondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        case .failed(let message):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .type(.bodyMedium)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.sonoraSurfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if case .finished = importer.phase {
            Button {
                onFinished?()
                dismiss()
            } label: {
                Text("Done")
                    .font(.inter(16, .semibold))
                    .foregroundStyle(Color.onSonoraAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.sonoraAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        } else {
            Button(action: startImport) {
                Text(isBusy ? "Importing…" : "Import")
                    .font(.inter(16, .semibold))
                    .foregroundStyle(Color.onSonoraAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        Color.sonoraAccent.opacity(isBusy || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isBusy || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func startImport() {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isBusy else { return }
        let useYT = auth.isSignedIn && saveToYouTube
        let selectedPrivacy = privacy
        Task {
            await importer.run(trimmed, saveToYouTube: useYT, privacy: selectedPrivacy)
            if case .finished = importer.phase {
                onFinished?()
            }
        }
    }
}
