import Foundation
import Observation
import Security
import WebKit

/// The YouTube Music session: the cookie captured by the sign-in web view,
/// kept in the Keychain (the iOS twin of Android's `EncryptedPrefs`).
@Observable
@MainActor
final class AuthStore {
    static let shared = AuthStore()

    private(set) var account: Account?
    private(set) var isSignedIn = false
    private(set) var isSyncing = false
    private(set) var lastSync: Date?
    private(set) var syncError: String?

    private let service = "com.music.gamadev09.ondelo.session"
    private let key = "ytmusic-cookie"

    private init() {
        if let cookie = readKeychain() {
            isSignedIn = true
            Task {
                await InnerTube.shared.setCookie(cookie)
                await refreshAccount()
                await syncLibrary()
            }
        }
    }

    /// Called by the login web view once Google has set the session cookies.
    func signIn(cookies: [HTTPCookie]) async {
        let relevant = cookies.filter { $0.domain.hasSuffix("youtube.com") }
        guard relevant.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else { return }
        // Collapse duplicates by name, preferring youtube.com-scoped values.
        var byName: [String: String] = [:]
        for cookie in relevant { byName[cookie.name] = cookie.value }
        let header = byName.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
        writeKeychain(header)
        await InnerTube.shared.setCookie(header)
        isSignedIn = true
        await refreshAccount()
        await syncLibrary()
    }

    func signOut() async {
        deleteKeychain()
        await InnerTube.shared.setCookie(nil)
        isSignedIn = false
        account = nil
        lastSync = nil
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                               for: records.filter { $0.displayName.contains("google") || $0.displayName.contains("youtube") })
    }

    func refreshAccount() async {
        account = try? await MusicRepository.account()
    }

    /// Pulls the account's likes into the local library.
    func syncLibrary() async {
        guard isSignedIn, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let likes = try await MusicRepository.allLikedSongs()
            LibraryStore.shared.mergeRemoteLikes(likes)
            lastSync = Date()
            syncError = nil
        } catch {
            syncError = error.localizedDescription
        }
    }

    // MARK: Keychain

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    private func readKeychain() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func writeKeychain(_ value: String) {
        deleteKeychain()
        var q = query
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    private func deleteKeychain() {
        SecItemDelete(query as CFDictionary)
    }
}
