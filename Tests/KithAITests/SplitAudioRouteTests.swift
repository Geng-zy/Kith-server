// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import Testing

@Suite("SplitAudioRouteController & Anti-Double-AEC Tests")
struct SplitAudioRouteTests {
    @Test
    func `Bluetooth A2DP/LE output automatically splits to built-in or USB mic to avoid HFP ducking`() {
        let airPodsOutIn = AudioHardwareDeviceDescriptor(
            deviceID: 101,
            uid: "bt-airpods-pro",
            name: "AirPods Pro",
            transport: .bluetoothA2DP,
            hasInput: true,
            hasOutput: true,
            isDefaultInput: true,
            isDefaultOutput: true,
        )
        let builtInMic = AudioHardwareDeviceDescriptor(
            deviceID: 102,
            uid: "builtin-mic",
            name: "MacBook Built-in Mic",
            transport: .builtIn,
            hasInput: true,
            hasOutput: false,
        )

        let splitPlan = SplitAudioRoutePlanner.resolve(devices: [airPodsOutIn, builtInMic])
        #expect(splitPlan.outputDevice == airPodsOutIn)
        #expect(splitPlan.inputDevice == builtInMic)
        #expect(splitPlan.isSplitBluetoothRoute)
        #expect(splitPlan.echoProcessingMode == .physicalIsolationNoVPIO)
        #expect(!splitPlan.shouldEnableNativeVPIO)
        #expect(splitPlan.shouldEnableSingleStageDenoiser)
        #expect(!splitPlan.allowsSecondarySoftwareAEC)
        #expect(splitPlan.routeSummary.contains("AirPods Pro"))
        #expect(splitPlan.routeSummary.contains("MacBook Built-in Mic"))

        // Bluetooth LE with USB mic (no built-in mic present) -> falls back to USB non-BT mic
        let airPodsLE = AudioHardwareDeviceDescriptor(
            deviceID: 201,
            uid: "bt-airpods-le",
            name: "AirPods LE",
            transport: .bluetoothLE,
            hasInput: true,
            hasOutput: true,
            isDefaultInput: true,
            isDefaultOutput: true,
        )
        let usbMic = AudioHardwareDeviceDescriptor(
            deviceID: 202,
            uid: "usb-condenser",
            name: "USB Condenser Mic",
            transport: .usb,
            hasInput: true,
            hasOutput: false,
        )
        let usbSplitPlan = SplitAudioRoutePlanner.resolve(devices: [airPodsLE, usbMic])
        #expect(usbSplitPlan.outputDevice == airPodsLE)
        #expect(usbSplitPlan.inputDevice == usbMic)
        #expect(usbSplitPlan.isSplitBluetoothRoute)
        #expect(usbSplitPlan.echoProcessingMode == .physicalIsolationNoVPIO)
        #expect(!usbSplitPlan.shouldEnableNativeVPIO)
        #expect(!usbSplitPlan.allowsSecondarySoftwareAEC)

        // Bluetooth only (no non-Bluetooth input available) -> falls back cleanly to single-layer VPIO
        let btOnlyPlan = SplitAudioRoutePlanner.resolve(devices: [airPodsOutIn])
        #expect(btOnlyPlan.outputDevice == airPodsOutIn)
        #expect(btOnlyPlan.inputDevice == airPodsOutIn)
        #expect(!btOnlyPlan.isSplitBluetoothRoute)
        #expect(btOnlyPlan.echoProcessingMode == .singleLayerNativeVPIOOnly)
        #expect(btOnlyPlan.shouldEnableNativeVPIO)
        #expect(!btOnlyPlan.allowsSecondarySoftwareAEC)
    }

    @Test
    func `Speaker playback uses single-layer native VPIO only and controller respects explicit user override`(
    ) async throws {
        let speakers = AudioHardwareDeviceDescriptor(
            deviceID: 301,
            uid: "builtin-speakers",
            name: "Mac Studio Speakers",
            transport: .builtIn,
            hasInput: false,
            hasOutput: true,
            isDefaultOutput: true,
        )
        let builtInMic = AudioHardwareDeviceDescriptor(
            deviceID: 302,
            uid: "builtin-mic",
            name: "Built-in Mic",
            transport: .builtIn,
            hasInput: true,
            hasOutput: false,
            isDefaultInput: true,
        )
        let airPods = AudioHardwareDeviceDescriptor(
            deviceID: 303,
            uid: "bt-airpods",
            name: "AirPods Pro",
            transport: .bluetoothA2DP,
            hasInput: true,
            hasOutput: true,
        )
        let usbMic = AudioHardwareDeviceDescriptor(
            deviceID: 304,
            uid: "usb-mic",
            name: "Studio USB Mic",
            transport: .usb,
            hasInput: true,
            hasOutput: false,
        )

        let speakerPlan = SplitAudioRoutePlanner.resolve(devices: [speakers, builtInMic])
        #expect(!speakerPlan.isSplitBluetoothRoute)
        #expect(speakerPlan.echoProcessingMode == .singleLayerNativeVPIOOnly)
        #expect(speakerPlan.shouldEnableNativeVPIO)
        #expect(!speakerPlan.shouldEnableSingleStageDenoiser)
        #expect(!speakerPlan.allowsSecondarySoftwareAEC)

        let probe = MockAudioHardwareProbe(devices: [speakers, builtInMic, airPods, usbMic])
        let applier = MockAudioEngineRouteApplier()
        let controller = SplitAudioRouteController(probe: probe, applier: applier)

        let initial = try await controller.refreshRoute()
        #expect(initial.outputDevice == speakers)
        #expect(initial.inputDevice == builtInMic)

        // Explicit user override: AirPods output + explicit USB mic input
        let overridePref = SplitAudioRoutePreference(
            preferBluetoothOutputWithBuiltInMic: true,
            explicitOutputDeviceUID: airPods.uid,
            explicitInputDeviceUID: usbMic.uid,
            enableSingleStageDenoiser: true,
        )
        let overridden = try await controller.updatePreference(overridePref)
        #expect(overridden.outputDevice == airPods)
        #expect(overridden.inputDevice == usbMic)
        #expect(overridden.isSplitBluetoothRoute)
        #expect(await controller.currentPlan() == overridden)

        // Explicit user override forcing Bluetooth mic -> respects override with single-layer VPIO
        let forceBTMicPref = SplitAudioRoutePreference(
            preferBluetoothOutputWithBuiltInMic: true,
            explicitOutputDeviceUID: airPods.uid,
            explicitInputDeviceUID: airPods.uid,
        )
        let forcedBT = try await controller.updatePreference(forceBTMicPref)
        #expect(forcedBT.inputDevice == airPods)
        #expect(!forcedBT.isSplitBluetoothRoute)
        #expect(forcedBT.echoProcessingMode == .singleLayerNativeVPIOOnly)
        #expect(await applier.appliedPlans().count == 3)

        // Missing input device -> bypassed cleanly
        let bypassed = SplitAudioRoutePlanner.resolve(devices: [speakers])
        #expect(bypassed.echoProcessingMode == .bypassed)
        #expect(!bypassed.shouldEnableNativeVPIO)
    }

    @Test
    func `SplitAudioRoutePlan rejects tampered allowsSecondarySoftwareAEC == true during JSON decoding`() throws {
        let valid = SplitAudioRoutePlan(
            outputDevice: nil,
            inputDevice: nil,
            isSplitBluetoothRoute: false,
            echoProcessingMode: .bypassed,
            shouldEnableNativeVPIO: false,
            shouldEnableSingleStageDenoiser: false,
            routeSummary: "音频设备未就绪",
        )
        let encoded = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(SplitAudioRoutePlan.self, from: encoded)
        #expect(decoded == valid)
        #expect(!decoded.allowsSecondarySoftwareAEC)

        let tamperedJSON = Data(
            """
            {
              "isSplitBluetoothRoute": false,
              "echoProcessingMode": "single_layer_native_vpio_only",
              "shouldEnableNativeVPIO": true,
              "shouldEnableSingleStageDenoiser": false,
              "allowsSecondarySoftwareAEC": true,
              "routeSummary": "tampered"
            }
            """.utf8,
        )
        do {
            _ = try JSONDecoder().decode(SplitAudioRoutePlan.self, from: tamperedJSON)
            Issue.record("Expected tampered allowsSecondarySoftwareAEC == true to be rejected")
        } catch let error as KithDomainError {
            #expect(error.code == .invalidContractFormat)
        }
    }
}

private struct MockAudioHardwareProbe: AudioHardwareProbe, Sendable {
    let devices: [AudioHardwareDeviceDescriptor]
    func enumerateDevices() throws -> [AudioHardwareDeviceDescriptor] { devices }
}

private actor MockAudioEngineRouteApplier: AudioEngineRouteApplier {
    private var history: [SplitAudioRoutePlan] = []
    func applyRoutePlan(_ plan: SplitAudioRoutePlan) async throws { history.append(plan) }
    func appliedPlans() -> [SplitAudioRoutePlan] { history }
}
