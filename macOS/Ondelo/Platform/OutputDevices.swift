import CoreAudio
import Foundation
import Observation

struct OutputDevice: Identifiable, Hashable {
    var id: AudioDeviceID
    var uid: String
    var name: String
    var transport: UInt32

    var icon: String {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeAirPlay: "airplay.audio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "display"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt: "hifispeaker"
        case kAudioDeviceTransportTypeBuiltIn: "laptopcomputer"
        default: "speaker.wave.2"
        }
    }
}

/// The Mac's sound outputs, and which one Sonora uses: the system's choice, or
/// one picked just for this app.
@MainActor
@Observable
final class OutputDevices {
    static let shared = OutputDevices()

    private(set) var all: [OutputDevice] = []
    /// The picked device's UID; nil follows the system.
    private(set) var pickedUID: String? = UserDefaults.standard.string(forKey: "outputDeviceUID")

    /// The output in use disappeared (headphones unplugged, Bluetooth dropped).
    /// Switching by hand doesn't count: the old device is still there.
    @ObservationIgnored var onLost: (() -> Void)?
    @ObservationIgnored var onChange: ((OutputDevice) -> Void)? { didSet { if pickedUID != nil { announce() } } }
    @ObservationIgnored private var currentID: AudioDeviceID = 0

    var current: OutputDevice? {
        all.first { $0.uid == pickedUID } ?? all.first { $0.id == Self.defaultOutput() }
    }
    var followsSystem: Bool { pickedUID == nil || !all.contains { $0.uid == pickedUID } }

    private init() {
        all = Self.devices()
        currentID = current?.id ?? 0
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func pick(_ device: OutputDevice?) {
        pickedUID = device?.uid
        UserDefaults.standard.set(pickedUID, forKey: "outputDeviceUID")
        announce()
    }

    private func refresh() {
        all = Self.devices()
        let lost = currentID != 0 && !all.contains { $0.id == currentID }
        if lost { onLost?() }
        if current?.id != currentID { announce() }
    }

    private func announce() {
        guard let device = current else { return }
        currentID = device.id
        onChange?(device)
    }

    // MARK: Core Audio

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutput() -> AudioDeviceID {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }

    private static func text(_ selector: AudioObjectPropertySelector, of device: AudioDeviceID) -> String? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func devices() -> [OutputDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            // Only devices with output streams, and none the system keeps for itself.
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let uid = text(kAudioDevicePropertyDeviceUID, of: id), let name = text(kAudioObjectPropertyName, of: id) else { return nil }
            var number: UInt32 = 0
            var numberSize = UInt32(MemoryLayout<UInt32>.size)
            var hidden = address(kAudioDevicePropertyIsHidden)
            if AudioObjectGetPropertyData(id, &hidden, 0, nil, &numberSize, &number) == noErr, number != 0 { return nil }
            var kind = address(kAudioDevicePropertyTransportType)
            number = 0
            AudioObjectGetPropertyData(id, &kind, 0, nil, &numberSize, &number)
            // AVAudioEngine's own private aggregate shows up here too.
            if number == kAudioDeviceTransportTypeAggregate, uid.hasPrefix("CADefaultDevice") { return nil }
            return OutputDevice(id: id, uid: uid, name: name, transport: number)
        }
    }
}
