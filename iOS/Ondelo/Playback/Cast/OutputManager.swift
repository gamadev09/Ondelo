import AVFoundation
import Foundation
import Observation

/// Unified audio output coordinator matching Android's `UnifiedAudioOutput.kt`.
/// Aggregates local `AVAudioSession` routes (including AirPlay & Bluetooth),
/// Google Cast, DLNA / UPnP MediaRenderers, and Ondelo TV Remote.
@Observable
@MainActor
final class OutputManager {
    static let shared = OutputManager()

    enum OutputProtocol: String, Hashable {
        case airplay = "AirPlay"
        case cast = "Google Cast"
        case dlna = "DLNA"
        case tvRemote = "Ondelo TV"

        var symbol: String {
            switch self {
            case .airplay: return "airplayaudio"
            case .cast: return "dot.radiowaves.left.and.right"
            case .dlna: return "network"
            case .tvRemote: return "tv"
            }
        }
    }

    struct DiscoveredDevice: Identifiable, Hashable {
        let id: String
        let name: String
        let `protocol`: OutputProtocol
        let connecting: Bool
        let connected: Bool
    }

    let castDiscovery = CastDiscovery()
    let dlnaDiscovery = DlnaDiscovery()
    let tvRemote = TvRemoteController.shared

    private(set) var localRouteName = DeviceName.short
    private(set) var localRouteSymbol = DeviceName.symbol
    private(set) var isAirPlayActive = false

    private(set) var activeProtocol: OutputProtocol?
    private(set) var activeDeviceId: String?
    private(set) var activeDeviceName: String?
    private(set) var connectingId: String?
    var errorMessage: String?

    private var discoveryRefs = 0
    private var routeObserver: NSObjectProtocol?

    private init() {
        refreshLocalRoute()
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshLocalRoute()
            }
        }
    }

    /// All network devices discovered across Cast, DLNA, and Ondelo TV.
    var discoveredDevices: [DiscoveredDevice] {
        var list: [DiscoveredDevice] = []
        for dev in castDiscovery.devices {
            list.append(DiscoveredDevice(
                id: "cast:\(dev.id)",
                name: dev.name,
                protocol: .cast,
                connecting: connectingId == "cast:\(dev.id)",
                connected: activeProtocol == .cast && activeDeviceId == "cast:\(dev.id)"
            ))
        }
        for dev in dlnaDiscovery.devices {
            list.append(DiscoveredDevice(
                id: "dlna:\(dev.id)",
                name: dev.name,
                protocol: .dlna,
                connecting: connectingId == "dlna:\(dev.id)",
                connected: activeProtocol == .dlna && activeDeviceId == "dlna:\(dev.id)"
            ))
        }
        for dev in tvRemote.devices {
            list.append(DiscoveredDevice(
                id: "tv:\(dev.id)",
                name: dev.name,
                protocol: .tvRemote,
                connecting: connectingId == "tv:\(dev.id)",
                connected: tvRemote.connectedDevice?.id == dev.id
            ))
        }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var isRemoteActive: Bool {
        activeProtocol != nil || isAirPlayActive || tvRemote.isConnected
    }

    var activeOutputName: String {
        if let tv = tvRemote.connectedDevice { return tv.name }
        if let activeDeviceName { return activeDeviceName }
        return localRouteName
    }

    var activeOutputSymbol: String {
        if tvRemote.isConnected { return "tv" }
        if let activeProtocol { return activeProtocol.symbol }
        return localRouteSymbol
    }

    func beginDiscovery() {
        discoveryRefs += 1
        guard discoveryRefs == 1 else { return }
        castDiscovery.start()
        dlnaDiscovery.start()
        tvRemote.startDiscovery()
    }

    func endDiscovery() {
        discoveryRefs = max(0, discoveryRefs - 1)
        guard discoveryRefs == 0 else { return }
        castDiscovery.stop(keepCache: true)
        dlnaDiscovery.stop(keepCache: true)
        tvRemote.stopDiscovery(keepCache: true)
    }

    func connect(_ device: DiscoveredDevice) {
        errorMessage = nil
        connectingId = device.id

        // Disconnect previous remote session cleanly.
        if tvRemote.isConnected { tvRemote.disconnect() }
        if PlayerController.shared.remoteName != nil {
            PlayerController.shared.setRemote(nil)
        }

        switch device.protocol {
        case .cast:
            let rawId = String(device.id.dropFirst(5))
            guard let target = castDiscovery.devices.first(where: { $0.id == rawId }) else {
                connectingId = nil
                return
            }
            let output = CastOutput(device: target)
            output.connect()
            activeProtocol = .cast
            activeDeviceId = device.id
            activeDeviceName = target.name
            connectingId = nil
            PlayerController.shared.setRemote(output)

        case .dlna:
            let rawId = String(device.id.dropFirst(5))
            guard let target = dlnaDiscovery.devices.first(where: { $0.id == rawId }) else {
                connectingId = nil
                return
            }
            let output = DlnaOutput(device: target)
            activeProtocol = .dlna
            activeDeviceId = device.id
            activeDeviceName = target.name
            connectingId = nil
            PlayerController.shared.setRemote(output)

        case .tvRemote:
            let rawId = String(device.id.dropFirst(3))
            guard let target = tvRemote.devices.first(where: { $0.id == rawId }) else {
                connectingId = nil
                return
            }
            tvRemote.connect(target)
            activeProtocol = .tvRemote
            activeDeviceId = device.id
            activeDeviceName = target.name
            connectingId = nil

        case .airplay:
            connectingId = nil
        }
    }

    func returnToPhone() {
        errorMessage = nil
        connectingId = nil
        if tvRemote.isConnected { tvRemote.disconnect() }
        if PlayerController.shared.remoteName != nil {
            PlayerController.shared.setRemote(nil)
        }
        activeProtocol = nil
        activeDeviceId = nil
        activeDeviceName = nil
        refreshLocalRoute()
    }

    func onRemoteLost() {
        activeProtocol = nil
        activeDeviceId = nil
        activeDeviceName = nil
        connectingId = nil
        refreshLocalRoute()
    }

    func refreshLocalRoute() {
        let output = AVAudioSession.sharedInstance().currentRoute.outputs.first
        guard let output else {
            localRouteName = DeviceName.short
            localRouteSymbol = DeviceName.symbol
            isAirPlayActive = false
            return
        }
        isAirPlayActive = output.portType == .airPlay
        switch output.portType {
        case .airPlay:
            localRouteName = output.portName
            localRouteSymbol = "airplayaudio"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            localRouteName = output.portName
            localRouteSymbol = output.portName.localizedCaseInsensitiveContains("airpods") ? "airpodspro" : "headphones"
        case .headphones:
            localRouteName = output.portName
            localRouteSymbol = "headphones"
        case .carAudio:
            localRouteName = output.portName
            localRouteSymbol = "car.fill"
        case .builtInSpeaker, .builtInReceiver:
            localRouteName = DeviceName.short
            localRouteSymbol = DeviceName.symbol
        default:
            localRouteName = output.portName.isEmpty ? DeviceName.short : output.portName
            localRouteSymbol = "hifispeaker.fill"
        }
    }
}
