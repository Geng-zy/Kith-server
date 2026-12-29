// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Pure-Swift decoder for cloud TTS audio payloads (raw PCM16 LE & RIFF/WAVE PCM16)
/// with disguised HTTP-200 HTML error-page rejection.
enum VoiceAudioPayloadDecoder: Sendable {
    private static let htmlPrefixes = ["<!doctype", "<html", "<head", "<body", "<script", "<?xml"]

    static func assertNotDisguisedHTML(data: Data, contentType: String?) throws {
        if let mime = contentType?.lowercased(), mime.contains("text/html") {
            throw payloadError("Cloud TTS returned text/html Content-Type instead of audio.")
        }
        let head = data.prefix(512)
        if let prefixText = String(bytes: head, encoding: .utf8) {
            let trimmed = prefixText
                .replacingOccurrences(of: "\u{FEFF}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if htmlPrefixes.contains(where: { trimmed.hasPrefix($0) }) || trimmed.contains("<html") {
                throw payloadError("Cloud TTS returned disguised HTML payload instead of audio bytes.")
            }
        }
    }

    static func decodeToPCMChunks(
        data: Data,
        format: String,
        fallbackSampleRate: Int,
        sentenceIndex: Int,
        providerID: String,
        chunkFrameCount: Int,
    ) throws -> [TTSAudioChunk] {
        guard !data.isEmpty else {
            throw payloadError("Cloud TTS returned empty audio body.")
        }

        let normalizedFormat = format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pcm16Bytes: Data
        let sampleRate: Int
        let channels: Int

        if normalizedFormat == "wav" || isRIFFWave(data) {
            let parsed = try parseRIFFWavePCM16(data)
            pcm16Bytes = parsed.pcmBytes
            sampleRate = parsed.sampleRate
            channels = parsed.channels
        } else if normalizedFormat == "pcm" {
            pcm16Bytes = data
            sampleRate = max(8000, fallbackSampleRate)
            channels = 1
        } else {
            throw payloadError("Unsupported cloud streaming TTS format '\(format)'; expected pcm or wav.")
        }

        guard pcm16Bytes.count >= 2, pcm16Bytes.count.isMultiple(of: 2) else {
            throw payloadError("Invalid PCM16 byte length (\(pcm16Bytes.count)).")
        }

        let samples = decodeInt16LEToFloat(pcm16Bytes)
        guard !samples.isEmpty else {
            throw payloadError("Decoded PCM16 payload produced zero audio frames.")
        }

        let samplesPerChunk = max(channels, max(1, chunkFrameCount) * channels)
        var chunks: [TTSAudioChunk] = []
        var offset = 0
        var chunkIndex = 0
        while offset < samples.count {
            let end = min(offset + samplesPerChunk, samples.count)
            let slice = Array(samples[offset ..< end])
            let chunkPCM = PCMFloatChunk(
                samples: slice,
                sampleRate: sampleRate,
                channels: channels,
                timestampSeconds: Double(offset / channels) / Double(sampleRate),
            )
            guard chunkPCM.hasOnlyFiniteSamples else {
                throw payloadError("Decoded cloud TTS audio contained non-finite samples.")
            }
            chunks.append(
                TTSAudioChunk(
                    pcm: chunkPCM,
                    sentenceIndex: sentenceIndex,
                    chunkIndex: chunkIndex,
                    isFinalChunkOfSentence: end >= samples.count,
                    providerID: providerID,
                ),
            )
            offset = end
            chunkIndex += 1
        }
        return chunks
    }

    private static func isRIFFWave(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let riff = String(bytes: data[0 ..< 4], encoding: .ascii)
        let wave = String(bytes: data[8 ..< 12], encoding: .ascii)
        return riff == "RIFF" && wave == "WAVE"
    }

    private static func parseRIFFWavePCM16(
        _ data: Data,
    ) throws -> (pcmBytes: Data, sampleRate: Int, channels: Int) {
        guard isRIFFWave(data) else {
            throw payloadError("Invalid WAV header: missing RIFF/WAVE magic bytes.")
        }
        var offset = 12
        var channels: Int?
        var sampleRate: Int?
        var bitsPerSample: Int?
        var pcmData: Data?

        while offset + 8 <= data.count {
            let chunkID = String(bytes: data[offset ..< offset + 4], encoding: .ascii) ?? ""
            let chunkSize = Int(readUInt32LE(data, at: offset + 4))
            let bodyStart = offset + 8
            let bodyEnd = bodyStart + chunkSize
            guard bodyEnd <= data.count else {
                throw payloadError("Truncated WAV chunk '\(chunkID)'.")
            }
            if chunkID == "fmt ", chunkSize >= 16 {
                let audioFormat = readUInt16LE(data, at: bodyStart)
                guard audioFormat == 1 else {
                    throw payloadError("Unsupported WAV audio format \(audioFormat); expected PCM (1).")
                }
                channels = Int(readUInt16LE(data, at: bodyStart + 2))
                sampleRate = Int(readUInt32LE(data, at: bodyStart + 4))
                bitsPerSample = Int(readUInt16LE(data, at: bodyStart + 14))
            } else if chunkID == "data" {
                pcmData = data.subdata(in: bodyStart ..< bodyEnd)
            }
            offset = bodyEnd + (chunkSize.isMultiple(of: 2) ? 0 : 1)
        }

        guard let parsedChannels = channels, parsedChannels > 0,
              let parsedRate = sampleRate, parsedRate > 0,
              bitsPerSample == 16,
              let parsedPCM = pcmData, !parsedPCM.isEmpty
        else {
            throw payloadError("WAV container missing valid PCM16 fmt/data chunks.")
        }
        return (parsedPCM, parsedRate, parsedChannels)
    }

    private static func decodeInt16LEToFloat(_ bytes: Data) -> [Float] {
        let count = bytes.count / 2
        var samples = [Float]()
        samples.reserveCapacity(count)
        bytes.withUnsafeBytes { raw in
            for idx in 0 ..< count {
                let lo = UInt16(raw[idx * 2])
                let hi = UInt16(raw[idx * 2 + 1])
                let signed = Int16(bitPattern: lo | (hi << 8))
                samples.append(max(-1.0, min(1.0, Float(signed) / 32768.0)))
            }
        }
        return samples
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func payloadError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "voice.tts.invalid_audio_payload",
            diagnosticDetail: detail,
        )
    }
}
