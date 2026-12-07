import CoreAudio
import Foundation

struct SystemAudioOutput: Sendable {
    let name: String
    let transport: UInt32
    let isDefault: Bool

    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeUSB: "cable.connector"
        case kAudioDeviceTransportTypeAirPlay: "airplay.audio"
        default: "speaker.wave.2"
        }
    }

    static func discover() throws -> [Self] {
        let system = AudioHardwareSystem.shared
        let selectedID = try? system.defaultOutputDevice?.id
        return try system.devices.compactMap { device -> Self? in
            guard (try? device.isAlive) == true,
                  (try? device.outputStreamConfiguration.contains { $0.mNumberChannels > 0 }) == true,
                  let name = try? device.name, !name.isEmpty else { return nil }
            return Self(name: name, transport: (try? device.transportType) ?? 0, isDefault: device.id == selectedID)
        }.sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
