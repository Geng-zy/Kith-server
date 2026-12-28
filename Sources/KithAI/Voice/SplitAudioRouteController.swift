// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import AudioToolbox
import AVFAudio
import CoreAudio
import Foundation
import KithContracts

/// User preferences governing Bluetooth split routing and single-stage neural denoising.
public struct SplitAudioRoutePreference: Sendable, Equatable, Codable {
    public let preferBluetoothOutputWithBuiltInMic: Bool
    public let explicitOutputDeviceUID: String?
    public let explicitInputDeviceUID: String?
    public let enableSingleStageDenoiser: Bool

    public init(
        preferBluetoothOutputWithBuiltInMic: Bool = true,
        explicitOutputDeviceUID: String? = nil,
        explicitInputDeviceUID: String? = nil,
        enableSingleStageDenoiser: Bool = true,
    ) {
        self.preferBluetoothOutputWithBuiltInMic = preferBluetoothOutputWithBuiltInMic
        self.explicitOutputDeviceUID = explicitOutputDeviceUID
        self.explicitInputDeviceUID = explicitInputDeviceUID
        self.enableSingleStageDenoiser = enableSingleStageDenoiser
    }
}

/// Echo-processing topology selected for the active audio route (never stacks secondary software AEC).
public enum AudioEchoProcessingMode: String, Sendable, Equatable, Codable {
    case physicalIsolationNoVPIO = "physical_isolation_no_vpio"
    case singleLayerNativeVPIOOnly = "single_layer_native_vpio_only"
    case bypassed
}

/// Resolved audio route plan enforcing the hard invariant `allowsSecondarySoftwareAEC == false`.
public struct SplitAudioRoutePlan: Sendable, Equatable, Codable {
    public let outputDevice: AudioHardwareDeviceDescriptor?
    public let inputDevice: AudioHardwareDeviceDescriptor?
    public let isSplitBluetoothRoute: Bool
    public let echoProcessingMode: AudioEchoProcessingMode
    public let shouldEnableNativeVPIO: Bool
    public let shouldEnableSingleStageDenoiser: Bool
    public let allowsSecondarySoftwareAEC: Bool
    public let routeSummary: String

    public init(
        outputDevice: AudioHardwareDeviceDescriptor?,
        inputDevice: AudioHardwareDeviceDescriptor?,
        isSplitBluetoothRoute: Bool,
        echoProcessingMode: AudioEchoProcessingMode,
        shouldEnableNativeVPIO: Bool,
        shouldEnableSingleStageDenoiser: Bool,
        routeSummary: String,
    ) {
        self.outputDevice = outputDevice
        self.inputDevice = inputDevice
        self.isSplitBluetoothRoute = isSplitBluetoothRoute
        self.echoProcessingMode = echoProcessingMode
        self.shouldEnableNativeVPIO = shouldEnableNativeVPIO
        self.shouldEnableSingleStageDenoiser = shouldEnableSingleStageDenoiser
        allowsSecondarySoftwareAEC = false
        self.routeSummary = routeSummary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSecondaryAEC = try container.decodeIfPresent(Bool.self, forKey: .allowsSecondarySoftwareAEC) ?? false
        guard !decodedSecondaryAEC else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "voice.audio.secondary_aec_forbidden",
                diagnosticDetail: "SplitAudioRoutePlan forbids allowsSecondarySoftwareAEC == true.",
            )
        }
        outputDevice = try container.decodeIfPresent(AudioHardwareDeviceDescriptor.self, forKey: .outputDevice)
        inputDevice = try container.decodeIfPresent(AudioHardwareDeviceDescriptor.self, forKey: .inputDevice)
        isSplitBluetoothRoute = try container.decode(Bool.self, forKey: .isSplitBluetoothRoute)
        echoProcessingMode = try container.decode(AudioEchoProcessingMode.self, forKey: .echoProcessingMode)
        shouldEnableNativeVPIO = try container.decode(Bool.self, forKey: .shouldEnableNativeVPIO)
        shouldEnableSingleStageDenoiser = try container.decode(Bool.self, forKey: .shouldEnableSingleStageDenoiser)
        allowsSecondarySoftwareAEC = false
        routeSummary = try container.decode(String.self, forKey: .routeSummary)
    }
}

/// Deterministic split-route planner preventing Bluetooth HFP downgrade and double-AEC distortion.
public enum SplitAudioRoutePlanner: Sendable {
    public static func resolve(
        devices: [AudioHardwareDeviceDescriptor],
        preference: SplitAudioRoutePreference = .init(),
    ) -> SplitAudioRoutePlan {
        let output = selectOutputDevice(from: devices, preference: preference)
        let input = selectInputDevice(from: devices, selectedOutput: output, preference: preference)

        guard let output, let input else {
            return SplitAudioRoutePlan(
                outputDevice: output,
                inputDevice: input,
                isSplitBluetoothRoute: false,
                echoProcessingMode: .bypassed,
                shouldEnableNativeVPIO: false,
                shouldEnableSingleStageDenoiser: false,
                routeSummary: "音频设备未就绪",
            )
        }

        if output.transport.isBluetooth, !input.transport.isBluetooth {
            return SplitAudioRoutePlan(
                outputDevice: output,
                inputDevice: input,
                isSplitBluetoothRoute: true,
                echoProcessingMode: .physicalIsolationNoVPIO,
                shouldEnableNativeVPIO: false,
                shouldEnableSingleStageDenoiser: preference.enableSingleStageDenoiser,
                routeSummary: "蓝牙放音（\(output.name)）+ \(input.name)",
            )
        }

        return SplitAudioRoutePlan(
            outputDevice: output,
            inputDevice: input,
            isSplitBluetoothRoute: false,
            echoProcessingMode: .singleLayerNativeVPIOOnly,
            shouldEnableNativeVPIO: true,
            shouldEnableSingleStageDenoiser: false,
            routeSummary: "\(output.name) + \(input.name)（原生 VPIO）",
        )
    }

    private static func selectOutputDevice(
        from devices: [AudioHardwareDeviceDescriptor],
        preference: SplitAudioRoutePreference,
    ) -> AudioHardwareDeviceDescriptor? {
        if let explicitUID = preference.explicitOutputDeviceUID,
           let matched = devices.first(where: { $0.uid == explicitUID && $0.hasOutput }) {
            return matched
        }
        return devices.first(where: { $0.isDefaultOutput && $0.hasOutput })
            ?? devices.first(where: \.hasOutput)
    }

    private static func selectInputDevice(
        from devices: [AudioHardwareDeviceDescriptor],
        selectedOutput: AudioHardwareDeviceDescriptor?,
        preference: SplitAudioRoutePreference,
    ) -> AudioHardwareDeviceDescriptor? {
        if let explicitUID = preference.explicitInputDeviceUID,
           let matched = devices.first(where: { $0.uid == explicitUID && $0.hasInput }) {
            return matched
        }

        if let selectedOutput,
           selectedOutput.transport.isBluetooth,
           preference.preferBluetoothOutputWithBuiltInMic {
            return devices.first(where: { $0.hasInput && $0.transport == .builtIn })
                ?? devices.first(where: { $0.hasInput && $0.transport == .usb })
                ?? devices.first(where: { $0.hasInput && !$0.transport.isBluetooth })
                ?? devices.first(where: { $0.hasInput && $0.isDefaultInput })
                ?? devices.first(where: \.hasInput)
        }

        return devices.first(where: { $0.hasInput && $0.isDefaultInput })
            ?? devices.first(where: { $0.hasInput && $0.transport == .builtIn })
            ?? devices.first(where: \.hasInput)
    }
}

/// Injectable route application boundary decoupling AVAudioEngine hardware calls from tests.
public protocol AudioEngineRouteApplier: Sendable {
    func applyRoutePlan(_ plan: SplitAudioRoutePlan) async throws
}

/// Production AVAudioEngine route applier binding CoreAudio device IDs and single-layer native VPIO.
public actor SystemAVAudioEngineRouteApplier: AudioEngineRouteApplier {
    private let engine = AVAudioEngine()

    public init() {}

    public func applyRoutePlan(_ plan: SplitAudioRoutePlan) async throws {
        guard !plan.allowsSecondarySoftwareAEC else {
            throw KithDomainError(
                code: .invalidContractFormat,
                userFacingSummaryKey: "voice.audio.secondary_aec_forbidden",
                diagnosticDetail: "Secondary software AEC cannot be enabled.",
            )
        }
        if engine.isRunning {
            engine.stop()
        }
        if let outputDevice = plan.outputDevice, let outputUnit = engine.outputNode.audioUnit {
            try Self.bindDevice(outputDevice.deviceID, to: outputUnit, label: "output")
        }
        if let inputDevice = plan.inputDevice, let inputUnit = engine.inputNode.audioUnit {
            try Self.bindDevice(inputDevice.deviceID, to: inputUnit, label: "input")
        }
        do {
            try engine.inputNode.setVoiceProcessingEnabled(plan.shouldEnableNativeVPIO)
        } catch {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.audio.route_apply_failed",
                diagnosticDetail: "Failed to configure native Voice Processing: \(error)",
            )
        }
    }

    private static func bindDevice(_ deviceID: UInt32, to unit: AudioUnit, label: String) throws {
        var mutableID = AudioDeviceID(deviceID)
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableID,
            UInt32(MemoryLayout<AudioDeviceID>.size),
        )
        guard status == noErr else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "voice.audio.route_apply_failed",
                diagnosticDetail: "Failed to bind \(label) CoreAudio device \(deviceID) (OSStatus=\(status)).",
            )
        }
    }
}

/// Actor coordinating CoreAudio device probing, split-route resolution, and AVAudioEngine binding.
public actor SplitAudioRouteController {
    private let probe: any AudioHardwareProbe
    private let applier: any AudioEngineRouteApplier
    private var preference: SplitAudioRoutePreference
    private var activePlan: SplitAudioRoutePlan?

    public init(
        probe: any AudioHardwareProbe = CoreAudioHardwareProbe(),
        applier: any AudioEngineRouteApplier = SystemAVAudioEngineRouteApplier(),
        preference: SplitAudioRoutePreference = .init(),
    ) {
        self.probe = probe
        self.applier = applier
        self.preference = preference
    }

    @discardableResult
    public func refreshRoute() async throws -> SplitAudioRoutePlan {
        try await applyRoute(for: preference)
    }

    @discardableResult
    public func updatePreference(_ newPreference: SplitAudioRoutePreference) async throws -> SplitAudioRoutePlan {
        let plan = try await applyRoute(for: newPreference)
        preference = newPreference
        return plan
    }

    private func applyRoute(for targetPreference: SplitAudioRoutePreference) async throws -> SplitAudioRoutePlan {
        let devices = try probe.enumerateDevices()
        let plan = SplitAudioRoutePlanner.resolve(devices: devices, preference: targetPreference)
        try await applier.applyRoutePlan(plan)
        activePlan = plan
        return plan
    }

    public func currentPlan() -> SplitAudioRoutePlan? {
        activePlan
    }

    public func currentPreference() -> SplitAudioRoutePreference {
        preference
    }
}
