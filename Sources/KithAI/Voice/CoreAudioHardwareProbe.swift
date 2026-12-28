// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreAudio
import Foundation
import KithContracts

/// Physical or virtual transport classification for a macOS CoreAudio hardware device.
public enum AudioDeviceTransport: String, Sendable, Equatable, Codable {
    case builtIn = "built_in"
    case bluetoothA2DP = "bluetooth_a2dp"
    case bluetoothLE = "bluetooth_le"
    case usb
    case aggregate
    case virtual
    case other

    /// Returns true for Bluetooth Classic/A2DP and Bluetooth LE audio endpoints.
    public var isBluetooth: Bool {
        self == .bluetoothA2DP || self == .bluetoothLE
    }
}

/// Immutable value descriptor of a discovered macOS audio input/output hardware endpoint.
public struct AudioHardwareDeviceDescriptor: Sendable, Equatable, Codable {
    public let deviceID: UInt32
    public let uid: String
    public let name: String
    public let transport: AudioDeviceTransport
    public let hasInput: Bool
    public let hasOutput: Bool
    public let isDefaultInput: Bool
    public let isDefaultOutput: Bool

    public init(
        deviceID: UInt32,
        uid: String,
        name: String,
        transport: AudioDeviceTransport,
        hasInput: Bool,
        hasOutput: Bool,
        isDefaultInput: Bool = false,
        isDefaultOutput: Bool = false,
    ) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.transport = transport
        self.hasInput = hasInput
        self.hasOutput = hasOutput
        self.isDefaultInput = isDefaultInput
        self.isDefaultOutput = isDefaultOutput
    }
}

/// Injectable hardware audio enumeration protocol enabling deterministic offline routing tests.
public protocol AudioHardwareProbe: Sendable {
    func enumerateDevices() throws -> [AudioHardwareDeviceDescriptor]
}

/// Production macOS CoreAudio hardware probe querying devices, default endpoints, transport, and stream counts.
public struct CoreAudioHardwareProbe: AudioHardwareProbe, Sendable {
    public init() {}

    public func enumerateDevices() throws -> [AudioHardwareDeviceDescriptor] {
        let deviceIDs = try queryAllDeviceIDs()
        let defaultInputID = queryDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        let defaultOutputID = queryDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)

        return deviceIDs.compactMap { deviceID in
            let inputChannels = queryChannelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeInput)
            let outputChannels = queryChannelCount(deviceID: deviceID, scope: kAudioDevicePropertyScopeOutput)
            guard inputChannels > 0 || outputChannels > 0 else { return nil }

            let uid = queryCFStringProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyDeviceUID,
            ) ?? "coreaudio-\(deviceID)"
            let name = queryCFStringProperty(
                objectID: deviceID,
                selector: kAudioObjectPropertyName,
            ) ?? uid
            let transport = Self.mapTransportType(queryTransportType(deviceID: deviceID))

            return AudioHardwareDeviceDescriptor(
                deviceID: deviceID,
                uid: uid,
                name: name,
                transport: transport,
                hasInput: inputChannels > 0,
                hasOutput: outputChannels > 0,
                isDefaultInput: deviceID == defaultInputID,
                isDefaultOutput: deviceID == defaultOutputID,
            )
        }
    }

    private func queryAllDeviceIDs() throws -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
        )
        guard sizeStatus == noErr else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.audio.probe_failed",
                diagnosticDetail: "CoreAudio device list size query failed (OSStatus=\(sizeStatus)).",
            )
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }

        var deviceIDs = Array(repeating: AudioDeviceID(0), count: count)
        let fetchStatus = deviceIDs.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                baseAddress,
            )
        }
        guard fetchStatus == noErr else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.audio.probe_failed",
                diagnosticDetail: "CoreAudio device list fetch failed (OSStatus=\(fetchStatus)).",
            )
        }
        return deviceIDs
    }

    private func queryDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var deviceID = AudioDeviceID(0)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID,
        )
        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }

    private func queryCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var unmanaged: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanaged) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, pointer)
        }
        guard status == noErr, let cfString = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    private func queryTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain,
        )
        var transport: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &transport)
        return status == noErr ? transport : 0
    }

    private func queryChannelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain,
        )
        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize)
        guard sizeStatus == noErr, Int(dataSize) >= MemoryLayout<AudioBufferList>.size else {
            return 0
        }
        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment,
        )
        defer { rawPointer.deallocate() }
        let fetchStatus = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer)
        guard fetchStatus == noErr else { return 0 }
        let bufferList = UnsafeMutableAudioBufferListPointer(
            rawPointer.assumingMemoryBound(to: AudioBufferList.self),
        )
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func mapTransportType(_ rawValue: UInt32) -> AudioDeviceTransport {
        switch rawValue {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth: .bluetoothA2DP
        case kAudioDeviceTransportTypeBluetoothLE: .bluetoothLE
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeAggregate: .aggregate
        case kAudioDeviceTransportTypeVirtual: .virtual
        default: .other
        }
    }
}
