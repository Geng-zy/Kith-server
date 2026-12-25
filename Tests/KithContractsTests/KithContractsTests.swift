// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import Testing

private struct SecretConfigPatchPayload: Sendable, Equatable, Codable {
    @SecretPatchField var apiKey: SecretPatchValue = .unchanged
    @SecretPatchField var webhookSecret: SecretPatchValue = .unchanged
}

@Suite("KithContracts Invariants")
struct KithContractsTests {
    @Test("Exports stable module identity and protocol version")
    func moduleIdentity() {
        #expect(KithContractsModule.moduleName == "KithContracts")
        #expect(KithContractsModule.protocolVersion == "1.0.0")
        #expect(AvatarSlot.allCases.count == 5)
    }

    @Test("ChannelEntityID parses valid canonical strings and round-trips through JSON")
    func channelEntityIDValidRoundTrip() throws {
        let parsed = try ChannelEntityID.parse("telegram:dm:100200300")
        #expect(parsed.platform == "telegram")
        #expect(parsed.kind == .direct)
        #expect(parsed.rawID == "100200300")
        #expect(parsed.canonicalString == "telegram:dm:100200300")

        let group = try ChannelEntityID(platform: "onebot", kind: .group, rawID: "987654")
        let encoded = try JSONEncoder().encode(group)
        let decoded = try JSONDecoder().decode(ChannelEntityID.self, from: encoded)
        #expect(decoded == group)
        #expect(String(data: encoded, encoding: .utf8) == "\"onebot:group:987654\"")
    }

    @Test("ChannelEntityID rejects empty segments, extra colons, invalid kinds, and control characters")
    func channelEntityIDRejectsMalformedInputs() {
        let malformed = [
            "",
            ":dm:123",
            "telegram::123",
            "telegram:dm:",
            "telegram:unknown:123",
            "tele:gram:dm:123",
            "telegram:dm:123:456",
            "tele gram:dm:123",
            "telegram:dm:123\n456",
            "telegram:dm:123\r\n",
            "telegram:dm:123\u{0000}",
            "telegram:dm:123\u{007F}",
            "telegram\u{0009}:dm:123",
        ]

        for candidate in malformed {
            #expect(throws: KithDomainError.self) {
                _ = try ChannelEntityID.parse(candidate)
            }
        }

        #expect(throws: KithDomainError.self) {
            _ = try ChannelEntityID(platform: "bad:platform", kind: .direct, rawID: "42")
        }
    }

    @Test("SecretPatchValue decodes absent as unchanged, null as clear, and string as set")
    func secretPatchThreeStateJSON() throws {
        let json = Data(#"{"apiKey": null, "webhookSecret": "new-secret-value"}"#.utf8)
        let decoded = try JSONDecoder().decode(SecretConfigPatchPayload.self, from: json)
        #expect(decoded.apiKey == .clear)
        #expect(decoded.webhookSecret == .set("new-secret-value"))

        let emptyJSON = Data("{}".utf8)
        let unchangedDecoded = try JSONDecoder().decode(SecretConfigPatchPayload.self, from: emptyJSON)
        #expect(unchangedDecoded.apiKey == .unchanged)
        #expect(unchangedDecoded.webhookSecret == .unchanged)

        let partial = SecretConfigPatchPayload(apiKey: .unchanged, webhookSecret: .clear)
        let reencoded = try JSONEncoder().encode(partial)
        let jsonObject = try JSONSerialization.jsonObject(with: reencoded) as? [String: Any]
        #expect(jsonObject?.keys.contains("apiKey") == false)
        #expect(jsonObject?["webhookSecret"] is NSNull)
    }

    @Test("DeliveryOutcome round-trips all four states and forbids auto-retry on uncertain")
    func deliveryOutcomeFourStatesAndRetryInvariant() throws {
        let samples: [DeliveryOutcome] = [
            .sent(remoteMessageID: "msg-001"),
            .failed(retryable: true, reasonCode: "rate_limited"),
            .failed(retryable: false, reasonCode: "forbidden"),
            .uncertain(reasonCode: "socket_timeout_after_write"),
            .cancelled,
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for sample in samples {
            let data = try encoder.encode(sample)
            let roundTripped = try decoder.decode(DeliveryOutcome.self, from: data)
            #expect(roundTripped == sample)
        }

        #expect(DeliveryOutcome.sent(remoteMessageID: "1").canAutoRetry == false)
        #expect(DeliveryOutcome.failed(retryable: true, reasonCode: "timeout").canAutoRetry == true)
        #expect(DeliveryOutcome.failed(retryable: false, reasonCode: "invalid").canAutoRetry == false)
        #expect(DeliveryOutcome.uncertain(reasonCode: "ambiguous_ack").canAutoRetry == false)
        #expect(DeliveryOutcome.cancelled.canAutoRetry == false)
    }

    @Test("ToolSecurityTier strictly hides L3 system actions from all LLMs")
    func toolSecurityTierBoundaries() {
        #expect(ToolSecurityTier.l0ReadOnly.isExposedToLLM == true)
        #expect(ToolSecurityTier.l1LocalWriteOrParse.isExposedToLLM == true)
        #expect(ToolSecurityTier.l2MeteredCompute.isExposedToLLM == true)
        #expect(ToolSecurityTier.l2MeteredCompute.requiresExplicitConfirmation == true)
        #expect(ToolSecurityTier.l3ForbiddenSystem.isExposedToLLM == false)
        #expect(ToolSecurityTier.l3ForbiddenSystem.requiresExplicitConfirmation == false)
    }

    @Test("HardwareMemoryTier classifies unified memory and produces strictly monotonic budgets")
    func hardwareMemoryTierMonotonicBudgets() {
        let gib: UInt64 = 1024 * 1024 * 1024
        #expect(HardwareMemoryTier.classify(physicalMemoryBytes: 16 * gib) == .compact16GB)
        #expect(HardwareMemoryTier.classify(physicalMemoryBytes: 24 * gib) == .balanced24To36GB)
        #expect(HardwareMemoryTier.classify(physicalMemoryBytes: 36 * gib) == .balanced24To36GB)
        #expect(HardwareMemoryTier.classify(physicalMemoryBytes: 48 * gib) == .abundant48GBPlus)
        #expect(HardwareMemoryTier.classify(physicalMemoryBytes: 128 * gib) == .abundant48GBPlus)

        let compact = HardwareMemoryBudget.defaultBudget(for: .compact16GB)
        let balanced = HardwareMemoryBudget.defaultBudget(for: .balanced24To36GB)
        let abundant = HardwareMemoryBudget.defaultBudget(for: .abundant48GBPlus)

        #expect(compact.tier < balanced.tier)
        #expect(balanced.tier < abundant.tier)
        #expect(compact.mlxGPUCacheLimitBytes < balanced.mlxGPUCacheLimitBytes)
        #expect(balanced.mlxGPUCacheLimitBytes < abundant.mlxGPUCacheLimitBytes)
        #expect(compact.mfluxCacheLimitGB < balanced.mfluxCacheLimitGB)
        #expect(balanced.mfluxCacheLimitGB < abundant.mfluxCacheLimitGB)
        #expect(compact.idleUnloadSeconds < balanced.idleUnloadSeconds)
        #expect(balanced.idleUnloadSeconds < abundant.idleUnloadSeconds)
        #expect(compact.allowConcurrentVoiceAndHelperLM == false)
        #expect(balanced.allowConcurrentVoiceAndHelperLM == true)
        #expect(abundant.maxConcurrentHeavySubprocesses > compact.maxConcurrentHeavySubprocesses)
    }

    @Test("DaemonIPCFrame and KithDomainError round-trip through JSON with protocol metadata intact")
    func daemonIPCFrameAndErrorRoundTrip() throws {
        let channelID = try ChannelEntityID(platform: "telegram", kind: .direct, rawID: "778899")
        let domainError = KithDomainError(
            code: .storageExternalVolumeOffline,
            userFacingSummaryKey: "error.storage.external_volume_offline",
            diagnosticDetail: "Sentinel mismatch on mounted volume.",
            isRetryable: false
        )

        let fixedDate = Date(timeIntervalSince1970: 1_798_000_000)
        let frames: [DaemonIPCFrame] = [
            .request(
                DaemonRequest(
                    id: "req-1",
                    payload: .sendMessage(
                        channelID: channelID,
                        text: "hello",
                        attachmentRelativePaths: ["cache/img.png"]
                    )
                )
            ),
            .response(
                DaemonResponse(
                    requestID: "req-1",
                    result: .error(domainError)
                )
            ),
            .event(
                .taskProgress(
                    BackgroundTaskProgress(
                        id: "task-42",
                        kind: "mflux",
                        titleKey: "task.image_gen.running",
                        fractionCompleted: 0.65,
                        phase: .running,
                        detail: "step 13/20"
                    )
                )
            ),
            .event(
                .storageAndMemoryChanged(
                    memoryTier: .balanced24To36GB,
                    volumeStatus: .offlineReadOnly(expectedVolumeID: "vol-uuid-1234")
                )
            ),
            .event(
                .heartbeat(
                    timestamp: fixedDate,
                    uptimeSeconds: 3600,
                    memoryTier: .abundant48GBPlus
                )
            ),
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for frame in frames {
            let encoded = try encoder.encode(frame)
            let decoded = try decoder.decode(DaemonIPCFrame.self, from: encoded)
            #expect(decoded == frame)
        }

        #expect(domainError.code == .storageExternalVolumeOffline)
        #expect(domainError.userFacingSummaryKey == "error.storage.external_volume_offline")
        #expect(domainError.diagnosticDetail == "Sentinel mismatch on mounted volume.")
        #expect(domainError.isRetryable == false)
    }

    @Test("WebRTCAudioTrackSignal round-trips SDP/ICE/hangup, ignores unknown future JSON fields, and embeds in DaemonIPCFrame")
    func webRTCSignalingRoundTripAndForwardCompatibility() throws {
        let offer = WebRTCAudioTrackSignal(
            sessionID: "call-001",
            payload: .offer(
                WebRTCSessionDescription(
                    type: .offer,
                    sdp: "v=0\r\no=- 123 2 IN IP4 127.0.0.1\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n",
                    preferredAudioCodecs: ["opus", "pcm"]
                )
            )
        )
        let answer = WebRTCAudioTrackSignal(
            sessionID: "call-001",
            payload: .answer(
                WebRTCSessionDescription(
                    type: .answer,
                    sdp: "v=0\r\no=- 456 2 IN IP4 127.0.0.1\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
                )
            )
        )
        let ice = WebRTCAudioTrackSignal(
            sessionID: "call-001",
            payload: .iceCandidate(
                WebRTCICECandidate(
                    candidate: "candidate:1 1 UDP 2122252543 192.0.2.1 54321 typ host",
                    sdpMid: "audio0",
                    sdpMLineIndex: 0
                )
            )
        )
        let hangup = WebRTCAudioTrackSignal(
            sessionID: "call-001",
            payload: .hangup(reason: "user_ended")
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for signal in [offer, answer, ice, hangup] {
            let encoded = try encoder.encode(signal)
            let decoded = try decoder.decode(WebRTCAudioTrackSignal.self, from: encoded)
            #expect(decoded == signal)
            #expect(decoded.schemaVersion == .v1)
        }

        // Forward compatibility: JSON containing future unknown optional fields decodes cleanly.
        let futureOfferJSON = Data(
            """
            {
              "sessionID": "call-future-9",
              "schemaVersion": 1,
              "futureExperimentalFlag": true,
              "futureTelemetry": { "rttMs": 18 },
              "payload": {
                "offer": {
                  "_0": {
                    "type": "offer",
                    "sdp": "v=0\\r\\nm=audio 9 UDP/TLS/RTP/SAVPF 111\\r\\n",
                    "unknownCodecHint": "aac-eld"
                  }
                }
              }
            }
            """.utf8
        )
        let decodedFuture = try decoder.decode(WebRTCAudioTrackSignal.self, from: futureOfferJSON)
        #expect(decodedFuture.sessionID == "call-future-9")
        #expect(decodedFuture.schemaVersion == .v1)
        if case .offer(let desc) = decodedFuture.payload {
            #expect(desc.type == .offer)
            #expect(desc.preferredAudioCodecs == ["opus"])
        } else {
            Issue.record("Expected .offer payload when decoding forward-compatible JSON.")
        }

        // Unsupported future schemaVersion must fail explicitly rather than silently mis-decoding.
        let unsupportedVersionJSON = Data(
            """
            {
              "sessionID": "call-bad",
              "schemaVersion": 99,
              "payload": { "hangup": { "reason": null } }
            }
            """.utf8
        )
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(WebRTCAudioTrackSignal.self, from: unsupportedVersionJSON)
        }

        // Round-trip through DaemonRequest & DaemonEventPayload / DaemonServerEvent frames.
        let reqFrame = DaemonIPCFrame.request(
            DaemonRequest(id: "rtc-req-1", payload: .sendWebRTCSignal(offer))
        )
        let eventPayload: DaemonEventPayload = .webRTCSignal(ice)
        let evtFrame = DaemonIPCFrame.event(eventPayload)

        let decodedReq = try decoder.decode(DaemonIPCFrame.self, from: try encoder.encode(reqFrame))
        let decodedEvt = try decoder.decode(DaemonIPCFrame.self, from: try encoder.encode(evtFrame))
        #expect(decodedReq == reqFrame)
        #expect(decodedEvt == evtFrame)
        #expect(DaemonRequestPayload.sendWebRTCSignal(offer).methodName == "sendWebRTCSignal")
    }
}
