// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Supported native audio container formats inspected without invoking external ffmpeg.
public enum VoiceAudioContainerFormat: String, Sendable, Equatable, Codable {
    case wav
    case oggOpus = "ogg_opus"
    case mp3
    case m4a
}

/// Verified header metadata extracted purely from raw container bytes.
public struct InspectedAudioContainer: Sendable, Equatable, Codable {
    public let format: VoiceAudioContainerFormat
    public let durationSeconds: Double
    public let byteCount: Int
    public let sampleRate: Int?

    public init(
        format: VoiceAudioContainerFormat,
        durationSeconds: Double,
        byteCount: Int,
        sampleRate: Int?,
    ) {
        self.format = format
        self.durationSeconds = durationSeconds
        self.byteCount = byteCount
        self.sampleRate = sampleRate
    }
}

/// Zero-ffmpeg pure-byte audio container inspector, anti-spoof firewall (HTML / 4096B all-zero WAV),
/// and safe RIFF/WAVE PCM16 wrapper.
public enum VoiceAudioContainerInspector: Sendable {
    private static let mpeg1Layer3BitratesKbps = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
    private static let mpeg2Layer3BitratesKbps = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]
    private static let mpeg1SampleRates = [44100, 48000, 32000]
    private static let mpeg2SampleRates = [22050, 24000, 16000]
    private static let mpeg25SampleRates = [11025, 12000, 8000]

    /// Reads raw bytes from `url` and validates container headers, non-silence, and duration.
    public static func inspectFile(at url: URL) throws -> InspectedAudioContainer {
        let data = try Data(contentsOf: url)
        return try inspect(data)
    }

    /// Inspects raw audio bytes, rejecting empty payloads, disguised HTTP 200 HTML, and all-zero silent WAVs.
    public static func inspect(_ data: Data, contentType: String? = nil) throws -> InspectedAudioContainer {
        guard !data.isEmpty else {
            throw invalidContainerError("Audio container payload is empty.")
        }
        try VoiceAudioPayloadDecoder.assertNotDisguisedHTML(data: data, contentType: contentType)

        if data.count >= 12,
           asciiSlice(data, 0 ..< 4) == "RIFF",
           asciiSlice(data, 8 ..< 12) == "WAVE" {
            return try inspectWAV(data)
        }
        if data.count >= 28, asciiSlice(data, 0 ..< 4) == "OggS" {
            return try inspectOggOpus(data)
        }
        if data.count >= 12, asciiSlice(data, 4 ..< 8) == "ftyp" {
            return try inspectM4A(data)
        }
        if let mp3 = try inspectMP3IfValid(data) {
            return mp3
        }
        throw invalidContainerError("Unrecognized or malformed audio container header.")
    }

    /// Wraps raw 16-bit signed Little-Endian PCM bytes in a valid 44-byte RIFF/WAVE header,
    /// hard-rejecting all-zero silent payloads.
    public static func wrapPCM16AsWAV(
        pcm16LE: Data,
        sampleRate: Int,
        channels: Int = 1,
    ) throws -> Data {
        guard sampleRate > 0, channels > 0 else {
            throw invalidContainerError("WAV sampleRate and channels must be positive.")
        }
        let bytesPerFrame = channels * 2
        guard !pcm16LE.isEmpty, pcm16LE.count.isMultiple(of: bytesPerFrame) else {
            throw invalidContainerError("Raw PCM16 byte length is empty or misaligned.")
        }
        guard pcm16LE.contains(where: { $0 != 0 }) else {
            throw silentPayloadError("Refusing to wrap all-zero silent PCM16 payload (\(pcm16LE.count) bytes).")
        }

        let dataSize = UInt32(pcm16LE.count)
        let byteRate = UInt32(sampleRate * bytesPerFrame)
        var wav = Data(capacity: 44 + pcm16LE.count)
        wav.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&wav, 36 + dataSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&wav, 16)
        appendUInt16LE(&wav, 1) // PCM
        appendUInt16LE(&wav, UInt16(channels))
        appendUInt32LE(&wav, UInt32(sampleRate))
        appendUInt32LE(&wav, byteRate)
        appendUInt16LE(&wav, UInt16(bytesPerFrame))
        appendUInt16LE(&wav, 16)
        wav.append(contentsOf: "data".utf8)
        appendUInt32LE(&wav, dataSize)
        wav.append(pcm16LE)
        return wav
    }

    /// Converts finite Float32 PCM samples to Int16 LE and wraps them in a validated RIFF/WAVE container.
    public static func encodePCMFloatAsWAV(_ pcm: PCMFloatChunk) throws -> Data {
        guard !pcm.samples.isEmpty, pcm.hasOnlyFiniteSamples else {
            throw invalidContainerError("PCMFloatChunk is empty or contains non-finite samples.")
        }
        var pcmBytes = Data(capacity: pcm.samples.count * 2)
        for sample in pcm.samples {
            let clamped = max(-1.0, min(1.0, sample))
            let int16Value = Int16(clamping: Int((Double(clamped) * 32767.0).rounded()))
            appendUInt16LE(&pcmBytes, UInt16(bitPattern: int16Value))
        }
        return try wrapPCM16AsWAV(pcm16LE: pcmBytes, sampleRate: pcm.sampleRate, channels: pcm.channels)
    }

    // MARK: - Container Parsers

    private static func inspectWAV(_ data: Data) throws -> InspectedAudioContainer {
        var offset = 12
        var sampleRate: Int?
        var byteRate: Int?
        var pcmData: Data?

        while offset + 8 <= data.count {
            let chunkID = asciiSlice(data, offset ..< offset + 4) ?? ""
            let chunkSize = Int(readUInt32LE(data, at: offset + 4))
            let bodyStart = offset + 8
            let bodyEnd = bodyStart + chunkSize
            guard bodyEnd <= data.count else {
                throw invalidContainerError("Truncated WAV chunk '\(chunkID)'.")
            }
            if chunkID == "fmt ", chunkSize >= 16 {
                sampleRate = Int(readUInt32LE(data, at: bodyStart + 4))
                byteRate = Int(readUInt32LE(data, at: bodyStart + 8))
            } else if chunkID == "data" {
                pcmData = data.subdata(in: bodyStart ..< bodyEnd)
            }
            offset = bodyEnd + (chunkSize.isMultiple(of: 2) ? 0 : 1)
        }

        guard let rate = sampleRate, rate > 0,
              let bytesPerSecond = byteRate, bytesPerSecond > 0,
              let payload = pcmData, !payload.isEmpty
        else {
            throw invalidContainerError("WAV header missing valid fmt or data chunk.")
        }
        guard payload.contains(where: { $0 != 0 }) else {
            throw silentPayloadError("Rejected all-zero silent WAV payload (\(data.count) bytes).")
        }
        return InspectedAudioContainer(
            format: .wav,
            durationSeconds: Double(payload.count) / Double(bytesPerSecond),
            byteCount: data.count,
            sampleRate: rate,
        )
    }

    private static func inspectOggOpus(_ data: Data) throws -> InspectedAudioContainer {
        guard data.count >= 28 else { throw invalidContainerError("Truncated OGG page header.") }
        let segmentCount = Int(data[26])
        let payloadStart = 27 + segmentCount
        guard payloadStart + 16 <= data.count,
              asciiSlice(data, payloadStart ..< payloadStart + 8) == "OpusHead"
        else {
            throw invalidContainerError("OGG container missing RFC 7845 OpusHead header.")
        }
        let preSkip = Int64(readUInt16LE(data, at: payloadStart + 10))

        // Locate last valid OggS page with a non-negative 64-bit granule_position (48kHz Opus clock).
        var cursor = data.count - 14
        var finalGranule: Int64?
        while cursor >= 0 {
            if data[cursor] == 0x4F, data[cursor + 1] == 0x67,
               data[cursor + 2] == 0x67, data[cursor + 3] == 0x53 {
                let granule = Int64(bitPattern: readUInt64LE(data, at: cursor + 6))
                if granule >= 0 {
                    finalGranule = granule
                    break
                }
            }
            cursor -= 1
        }
        guard let granule = finalGranule, granule > preSkip else {
            throw invalidContainerError("OGG Opus stream missing valid terminal granule position.")
        }
        return InspectedAudioContainer(
            format: .oggOpus,
            durationSeconds: Double(granule - preSkip) / 48000.0,
            byteCount: data.count,
            sampleRate: 48000,
        )
    }

    private static func inspectM4A(_ data: Data) throws -> InspectedAudioContainer {
        guard let (timescale, duration) = findMvhdDuration(in: data, range: 0 ..< data.count, depth: 0) else {
            throw invalidContainerError("M4A/MP4 container missing valid moov/mvhd duration box.")
        }
        return InspectedAudioContainer(
            format: .m4a,
            durationSeconds: Double(duration) / Double(timescale),
            byteCount: data.count,
            sampleRate: Int(timescale),
        )
    }

    private static func findMvhdDuration(
        in data: Data,
        range: Range<Int>,
        depth: Int,
    ) -> (UInt32, UInt64)? {
        guard depth <= 4 else { return nil }
        var offset = range.lowerBound
        var boxCount = 0
        while offset + 8 <= range.upperBound, boxCount < 128 {
            boxCount += 1
            let rawSize = Int(readUInt32BE(data, at: offset))
            let boxType = asciiSlice(data, offset + 4 ..< offset + 8) ?? ""
            let headerSize: Int
            let boxSize: Int
            if rawSize == 1, offset + 16 <= range.upperBound {
                headerSize = 16
                boxSize = Int(clamping: readUInt64BE(data, at: offset + 8))
            } else if rawSize == 0 {
                headerSize = 8
                boxSize = range.upperBound - offset
            } else {
                headerSize = 8
                boxSize = rawSize
            }
            guard boxSize >= headerSize, offset + boxSize <= range.upperBound else { break }
            let bodyStart = offset + headerSize
            let bodyEnd = offset + boxSize

            if boxType == "mvhd" {
                return parseMvhdBody(data, start: bodyStart, end: bodyEnd)
            }
            if boxType == "moov", let found = findMvhdDuration(
                in: data,
                range: bodyStart ..< bodyEnd,
                depth: depth + 1,
            ) {
                return found
            }
            offset = bodyEnd
        }
        return nil
    }

    private static func parseMvhdBody(_ data: Data, start: Int, end: Int) -> (UInt32, UInt64)? {
        guard start + 4 <= end else { return nil }
        let version = data[start]
        if version == 0, start + 20 <= end {
            let timescale = readUInt32BE(data, at: start + 12)
            let duration = UInt64(readUInt32BE(data, at: start + 16))
            return timescale > 0 && duration > 0 ? (timescale, duration) : nil
        }
        if version == 1, start + 32 <= end {
            let timescale = readUInt32BE(data, at: start + 20)
            let duration = readUInt64BE(data, at: start + 24)
            return timescale > 0 && duration > 0 ? (timescale, duration) : nil
        }
        return nil
    }

    private static func inspectMP3IfValid(_ data: Data) throws -> InspectedAudioContainer? {
        var offset = 0
        if data.count >= 10, asciiSlice(data, 0 ..< 3) == "ID3" {
            let flags = data[5]
            let tagSize = (Int(data[6] & 0x7F) << 21)
                | (Int(data[7] & 0x7F) << 14)
                | (Int(data[8] & 0x7F) << 7)
                | Int(data[9] & 0x7F)
            offset = 10 + tagSize + ((flags & 0x10) != 0 ? 10 : 0)
        }
        let scanLimit = min(data.count - 4, offset + 4096)
        guard offset <= scanLimit else { return nil }

        for pos in offset ... scanLimit {
            guard data[pos] == 0xFF, (data[pos + 1] & 0xE0) == 0xE0 else { continue }
            let versionBits = (data[pos + 1] >> 3) & 0x03
            let layerBits = (data[pos + 1] >> 1) & 0x03
            let bitrateIdx = Int((data[pos + 2] >> 4) & 0x0F)
            let rateIdx = Int((data[pos + 2] >> 2) & 0x03)
            guard versionBits != 1, layerBits == 1, (1 ... 14).contains(bitrateIdx), (0 ... 2).contains(rateIdx)
            else { continue }

            let bitrateKbps = versionBits == 3 ? mpeg1Layer3BitratesKbps[bitrateIdx] :
                mpeg2Layer3BitratesKbps[bitrateIdx]
            let sampleRate: Int = switch versionBits {
            case 3: mpeg1SampleRates[rateIdx]
            case 2: mpeg2SampleRates[rateIdx]
            default: mpeg25SampleRates[rateIdx]
            }
            var audioBytes = data.count - pos
            if audioBytes > 128, asciiSlice(data, (data.count - 128) ..< (data.count - 125)) == "TAG" {
                audioBytes -= 128
            }
            guard bitrateKbps > 0, audioBytes > 0 else { continue }
            let duration = Double(audioBytes * 8) / Double(bitrateKbps * 1000)
            return InspectedAudioContainer(
                format: .mp3,
                durationSeconds: duration,
                byteCount: data.count,
                sampleRate: sampleRate,
            )
        }
        return nil
    }

    // MARK: - Byte Helpers

    private static func asciiSlice(_ data: Data, _ range: Range<Int>) -> String? {
        guard range.lowerBound >= 0, range.upperBound <= data.count else { return nil }
        return String(bytes: data[range], encoding: .ascii)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for idx in 0 ..< 8 {
            result |= UInt64(data[offset + idx]) << UInt64(idx * 8)
        }
        return result
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24) | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8) | UInt32(data[offset + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        var result: UInt64 = 0
        for idx in 0 ..< 8 {
            result = (result << 8) | UInt64(data[offset + idx])
        }
        return result
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func invalidContainerError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.audio.invalid_container",
            diagnosticDetail: detail,
        )
    }

    private static func silentPayloadError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.audio.silent_payload",
            diagnosticDetail: detail,
        )
    }
}
