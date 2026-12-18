import SwiftUI

/// What to call this device in text ("On This iPhone", "On This Mac").
enum DeviceName {
    #if os(macOS)
    static let short = "Mac"
    static let streamingLabel: LocalizedStringKey = "Streaming"
    static let filesHint = "Imported files are copied into Sonora; watched folders play from where they are, including mounted servers."
    #else
    static let short = "iPhone"
    static let streamingLabel: LocalizedStringKey = "Wi-Fi streaming"
    static let filesHint = "Files can come from any place Files can reach, including SMB servers you've connected in Files (Connect to Server)."
    #endif
}
