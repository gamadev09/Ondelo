import SwiftUI
import UIKit

/// What to call this device in text ("On This iPhone", "On This iPad").
enum DeviceName {
    static var short: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }
    static var symbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }
    static let streamingLabel: LocalizedStringKey = "Wi-Fi streaming"
    static let filesHint = "Files can come from any place Files can reach, including SMB servers you've connected in Files (Connect to Server)."
}
