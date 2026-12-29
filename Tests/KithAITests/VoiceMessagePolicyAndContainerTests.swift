// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import Testing

@Suite("VoiceMessagePolicyEngine, Container Inspector & Transcoder Guard Tests")
struct VoiceMessagePolicyAndContainerTests {
    @Test
    func `4-tier voice reply policy, negation-first intent, structure gating, and Emoji stripping`() {
        // 1. Negation-first intent blocks voice even when "语音" appears in the message
        #expect(VoiceMessagePolicyEngine.classifyVoiceIntent(in: "今天别发语音，打字就行") == .explicitlyDenied)
        #expect(VoiceMessagePolicyEngine.classifyVoiceIntent(in: "不要语音回复，不方便听") == .explicitlyDenied)
        #expect(VoiceMessagePolicyEngine.classifyVoiceIntent(in: "发条语音给我听听") == .explicitlyRequested)
        #expect(VoiceMessagePolicyEngine.classifyVoiceIntent(in: "今天午饭吃什么") == .neutral)

        let denied = VoiceMessagePolicyEngine.evaluate(
            userMessage: "今天别发语音，打字就行",
            replyText: "好呀，那我打字陪你聊。",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        #expect(denied == .sendText(reason: "user_denied_voice"))

        // 2. 4-tier policy behavior + Emoji stripping preserving Chinese/English text cleanly
        let neverDecision = VoiceMessagePolicyEngine.evaluate(
            userMessage: "发条语音",
            replyText: "早安呀😀",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .never),
        )
        #expect(neverDecision == .sendText(reason: "policy_never"))

        let onlyWhenReqNeutral = VoiceMessagePolicyEngine.evaluate(
            userMessage: "你好",
            replyText: "早安呀😀今天开心吗✨",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .onlyWhenRequested),
        )
        #expect(onlyWhenReqNeutral == .sendText(reason: "policy_only_when_requested"))

        let onlyWhenReqPositive = VoiceMessagePolicyEngine.evaluate(
            userMessage: "发条语音给我听",
            replyText: "早安呀😀今天开心吗✨",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .onlyWhenRequested),
        )
        #expect(onlyWhenReqPositive == .sendVoice(sanitizedSpeechText: "早安呀今天开心吗", reason: "explicitly_requested"))

        let smartHit = VoiceMessagePolicyEngine.evaluate(
            userMessage: "嗨",
            replyText: "我在呢！",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(
                policy: .smartShortVoice,
                smartShortMaxChars: 50,
                smartShortProbability: 0.5,
            ),
            randomRoll: 0.2,
        )
        #expect(smartHit == .sendVoice(sanitizedSpeechText: "我在呢！", reason: "smart_short_voice"))

        let smartLong = VoiceMessagePolicyEngine.evaluate(
            userMessage: "嗨",
            replyText: String(repeating: "这是一段比较长的回复", count: 10),
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(
                policy: .smartShortVoice,
                smartShortMaxChars: 30,
                smartShortProbability: 1.0,
            ),
            randomRoll: 0.0,
        )
        #expect(smartLong == .sendText(reason: "reply_too_long_for_smart_short"))

        let alwaysDecision = VoiceMessagePolicyEngine.evaluate(
            userMessage: "晚安",
            replyText: "晚安好梦 123 ✨",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        #expect(alwaysDecision == .sendVoice(sanitizedSpeechText: "晚安好梦 123", reason: "policy_always_voice"))

        // 3. Code block, URL, >= 4 list items, and pure Emoji all fall back cleanly to text
        let codeReply = VoiceMessagePolicyEngine.evaluate(
            userMessage: "发条语音",
            replyText: "看这里：\n```swift\nprint(1)\n```",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        #expect(codeReply == .sendText(reason: "non_speakable_structure"))

        let urlReply = VoiceMessagePolicyEngine.evaluate(
            userMessage: "发条语音",
            replyText: "文档在 https://example.com/guide",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        #expect(urlReply == .sendText(reason: "non_speakable_structure"))

        let listReply = VoiceMessagePolicyEngine.evaluate(
            userMessage: "发条语音",
            replyText: "- 第一项\n- 第二项\n- 第三项\n- 第四项",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        #expect(listReply == .sendText(reason: "non_speakable_structure"))

        let pureEmoji = VoiceMessagePolicyEngine.evaluate(
            userMessage: "发条语音",
            replyText: "😀🎉✨",
            channelSupportsVoice: true,
            config: VoiceReplyPolicyConfig(policy: .alwaysVoice),
        )
        #expect(pureEmoji == .sendText(reason: "empty_after_emoji_strip"))
    }

    @Test
    func `Zero-ffmpeg container inspector parses WAV/OGG/MP3/M4A durations and blocks 4096B silent WAV and HTML`(
    ) throws {
        // 1. Valid WAV (1.5s @ 16kHz mono PCM16 = 48000 data bytes)
        var nonZeroPCM = Data(repeating: 0, count: 48000)
        nonZeroPCM[0] = 0x10
        nonZeroPCM[1] = 0x20
        let validWAV = try VoiceAudioContainerInspector.wrapPCM16AsWAV(pcm16LE: nonZeroPCM, sampleRate: 16000)
        let inspectedWAV = try VoiceAudioContainerInspector.inspect(validWAV)
        #expect(inspectedWAV.format == .wav)
        #expect(abs(inspectedWAV.durationSeconds - 1.5) < 1e-6)
        #expect(inspectedWAV.sampleRate == 16000)

        // 2. Classic 4096B all-zero silent WAV hard rejection + wrapPCM16AsWAV all-zero rejection
        let silent4096WAV = Self.makeRawWAVWithZeroPayload(totalBytes: 4096, sampleRate: 16000)
        #expect(silent4096WAV.count == 4096)
        do {
            _ = try VoiceAudioContainerInspector.inspect(silent4096WAV)
            Issue.record("Expected 4096B all-zero silent WAV to be rejected")
        } catch let error as KithDomainError {
            #expect(error.code == .providerUnavailable)
            #expect(error.userFacingSummaryKey == "voice.audio.silent_payload")
        }
        #expect(throws: KithDomainError.self) {
            _ = try VoiceAudioContainerInspector.wrapPCM16AsWAV(
                pcm16LE: Data(repeating: 0, count: 4052),
                sampleRate: 16000,
            )
        }

        // 3. Disguised HTTP 200 HTML rejection
        #expect(throws: KithDomainError.self) {
            _ = try VoiceAudioContainerInspector.inspect(Data("<html><body>502 Bad Gateway</body></html>".utf8))
        }

        // 4. OGG Opus (OpusHead preSkip = 312, terminal granule = 96312 -> exact 2.0s @ 48kHz)
        let oggOpus = Self.makeSyntheticOggOpus(preSkip: 312, finalGranule: 96312)
        let inspectedOgg = try VoiceAudioContainerInspector.inspect(oggOpus)
        #expect(inspectedOgg.format == .oggOpus)
        #expect(abs(inspectedOgg.durationSeconds - 2.0) < 1e-6)
        #expect(inspectedOgg.sampleRate == 48000)

        // 5. MP3 with ID3v2 header + MPEG1 Layer III 128kbps 44.1kHz -> 32000 audio bytes = exact 2.0s
        let mp3Data = Self.makeSyntheticMP3(id3PayloadLength: 20, audioPayloadBytes: 32000)
        let inspectedMP3 = try VoiceAudioContainerInspector.inspect(mp3Data)
        #expect(inspectedMP3.format == .mp3)
        #expect(abs(inspectedMP3.durationSeconds - 2.0) < 1e-6)
        #expect(inspectedMP3.sampleRate == 44100)

        // 6. M4A ftyp + moov/mvhd (timescale = 24000, duration = 72000 -> exact 3.0s)
        let m4aData = Self.makeSyntheticM4A(timescale: 24000, duration: 72000)
        let inspectedM4A = try VoiceAudioContainerInspector.inspect(m4aData)
        #expect(inspectedM4A.format == .m4a)
        #expect(abs(inspectedM4A.durationSeconds - 3.0) < 1e-6)
        #expect(inspectedM4A.sampleRate == 24000)
    }

    @Test
    func `VoiceOutboundTranscoder builds protocol-allowlisted ffmpeg arguments and blocks cache escape`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-transcode-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) } // try?-ok: test temp cleanup
        let paths = KithPaths(rootURL: root)
        try paths.ensureCoreDirectories()

        let outboundDir = paths.cacheDir.appendingPathComponent("voice-outbound", isDirectory: true)
        try FileManager.default.createDirectory(at: outboundDir, withIntermediateDirectories: true)
        let inputWAV = outboundDir.appendingPathComponent("src.wav", isDirectory: false)
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: inputWAV)
        let outputOgg = outboundDir.appendingPathComponent("out.ogg", isDirectory: false)
        let outputM4A = outboundDir.appendingPathComponent("out.m4a", isDirectory: false)

        let opusArgs = try VoiceOutboundTranscoder.buildTranscodeArguments(
            inputWAVURL: inputWAV,
            outputURL: outputOgg,
            targetFormat: .oggOpus,
            paths: paths,
        )
        #expect(Array(opusArgs.prefix(4)) == ManagedFFmpeg.requiredSecurityPrefix)
        #expect(opusArgs.contains("libopus"))
        #expect(opusArgs.contains("48000"))

        let aacArgs = try VoiceOutboundTranscoder.buildTranscodeArguments(
            inputWAVURL: inputWAV,
            outputURL: outputM4A,
            targetFormat: .m4aAAC,
            paths: paths,
        )
        #expect(Array(aacArgs.prefix(4)) == ManagedFFmpeg.requiredSecurityPrefix)
        #expect(aacArgs.contains("aac"))

        let escapedOutput = paths.cacheDir.appendingPathComponent("../escape.ogg", isDirectory: false)
        do {
            _ = try VoiceOutboundTranscoder.buildTranscodeArguments(
                inputWAVURL: inputWAV,
                outputURL: escapedOutput,
                targetFormat: .oggOpus,
                paths: paths,
            )
            Issue.record("Expected ../escape.ogg outside cacheDir to be blocked by PathGuard")
        } catch let error as KithDomainError {
            #expect(error.code == .securityPathTraversal)
        }
    }

    // MARK: - Synthetic Container Builders

    private static func makeRawWAVWithZeroPayload(totalBytes: Int, sampleRate: Int) -> Data {
        let dataSize = UInt32(totalBytes - 44)
        var wav = Data(capacity: totalBytes)
        wav.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&wav, 36 + dataSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&wav, 16)
        appendUInt16LE(&wav, 1)
        appendUInt16LE(&wav, 1)
        appendUInt32LE(&wav, UInt32(sampleRate))
        appendUInt32LE(&wav, UInt32(sampleRate * 2))
        appendUInt16LE(&wav, 2)
        appendUInt16LE(&wav, 16)
        wav.append(contentsOf: "data".utf8)
        appendUInt32LE(&wav, dataSize)
        wav.append(Data(repeating: 0, count: Int(dataSize)))
        return wav
    }

    private static func makeSyntheticOggOpus(preSkip: UInt16, finalGranule: Int64) -> Data {
        var data = Data()
        // Page 0: OpusHead
        data.append(contentsOf: "OggS".utf8)
        data.append(contentsOf: [0x00, 0x02]) // version 0, BOS
        appendUInt64LE(&data, 0) // granule = 0
        appendUInt32LE(&data, 1) // serial
        appendUInt32LE(&data, 0) // page seq
        appendUInt32LE(&data, 0) // checksum
        data.append(1) // 1 segment
        data.append(19) // OpusHead length
        data.append(contentsOf: "OpusHead".utf8)
        data.append(contentsOf: [1, 1]) // version 1, 1 channel
        appendUInt16LE(&data, preSkip)
        appendUInt32LE(&data, 48000)
        appendUInt16LE(&data, 0)
        data.append(0)
        // Terminal Page: EOS with finalGranule
        data.append(contentsOf: "OggS".utf8)
        data.append(contentsOf: [0x00, 0x04]) // EOS
        appendUInt64LE(&data, UInt64(bitPattern: finalGranule))
        appendUInt32LE(&data, 1)
        appendUInt32LE(&data, 1)
        appendUInt32LE(&data, 0)
        data.append(1)
        data.append(4)
        data.append(contentsOf: [0xF8, 0xFF, 0xFE, 0x01])
        return data
    }

    private static func makeSyntheticMP3(id3PayloadLength: Int, audioPayloadBytes: Int) -> Data {
        var data = Data()
        // ID3v2.3 header (10 bytes + id3PayloadLength)
        data.append(contentsOf: "ID3".utf8)
        data.append(contentsOf: [0x03, 0x00, 0x00])
        data.append(UInt8((id3PayloadLength >> 21) & 0x7F))
        data.append(UInt8((id3PayloadLength >> 14) & 0x7F))
        data.append(UInt8((id3PayloadLength >> 7) & 0x7F))
        data.append(UInt8(id3PayloadLength & 0x7F))
        data.append(Data(repeating: 0, count: id3PayloadLength))
        // MPEG1 (bits 11) Layer III (bits 01), 128kbps (idx 9), 44.1kHz (idx 0) -> 0xFF 0xFB 0x90 0x00
        data.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        data.append(Data(repeating: 0x11, count: audioPayloadBytes - 4))
        return data
    }

    private static func makeSyntheticM4A(timescale: UInt32, duration: UInt32) -> Data {
        var data = Data()
        // ftyp box (16 bytes)
        appendUInt32BE(&data, 16)
        data.append(contentsOf: "ftyp".utf8)
        data.append(contentsOf: "M4A ".utf8)
        appendUInt32BE(&data, 0)
        // mvhd version 0 body (20 bytes used -> 28-byte box)
        var mvhd = Data()
        appendUInt32BE(&mvhd, 28)
        mvhd.append(contentsOf: "mvhd".utf8)
        mvhd.append(Data(repeating: 0, count: 12)) // version/flags/creation/modification
        appendUInt32BE(&mvhd, timescale)
        appendUInt32BE(&mvhd, duration)
        // moov box wrapping mvhd
        appendUInt32BE(&data, UInt32(8 + mvhd.count))
        data.append(contentsOf: "moov".utf8)
        data.append(mvhd)
        return data
    }

    private static func appendUInt16LE(_ data: inout Data, _ v: UInt16) {
        data.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)])
    }

    private static func appendUInt32LE(_ data: inout Data, _ v: UInt32) {
        data.append(contentsOf: [
            UInt8(v & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 24) & 0xFF),
        ])
    }

    private static func appendUInt64LE(_ data: inout Data, _ v: UInt64) {
        for shift in stride(from: 0, to: 64, by: 8) { data.append(UInt8((v >> shift) & 0xFF)) }
    }

    private static func appendUInt32BE(_ data: inout Data, _ v: UInt32) {
        data.append(contentsOf: [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF),
        ])
    }
}
