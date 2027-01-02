import Foundation
import Network
import Observation

struct CastDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let model: String
    let endpoint: NWEndpoint

    static func == (lhs: CastDevice, rhs: CastDevice) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Discovers Google Cast / Chromecast receivers on the local Wi-Fi network
/// using Bonjour (`_googlecast._tcp`) via Apple's `Network` framework.
@Observable
@MainActor
final class CastDiscovery {
    private(set) var devices: [CastDevice] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil)
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.update(results: results)
            }
        }
        newBrowser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor in
                    self?.browser?.cancel()
                    self?.browser = nil
                }
            }
        }
        browser = newBrowser
        newBrowser.start(queue: .main)
    }

    func stop(keepCache: Bool = true) {
        browser?.cancel()
        browser = nil
        if !keepCache {
            devices = []
        }
    }

    private func update(results: Set<NWBrowser.Result>) {
        var found: [CastDevice] = []
        for result in results {
            guard case .service(let serviceName, _, _, _) = result.endpoint else { continue }
            var friendlyName = serviceName
            var deviceId = serviceName
            var model = "Chromecast"

            if case .bonjour(let txt) = result.metadata {
                if let fn = txt.stringValue(forKey: "fn"), !fn.isEmpty { friendlyName = fn }
                if let id = txt.stringValue(forKey: "id"), !id.isEmpty { deviceId = id }
                if let md = txt.stringValue(forKey: "md"), !md.isEmpty { model = md }
            }

            found.append(CastDevice(id: deviceId, name: friendlyName, model: model, endpoint: result.endpoint))
        }
        devices = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

private extension NWTXTRecord {
    func stringValue(forKey key: String) -> String? {
        guard let entry = getEntry(for: key) else { return nil }
        if case .string(let value) = entry { return value }
        return nil
    }
}
