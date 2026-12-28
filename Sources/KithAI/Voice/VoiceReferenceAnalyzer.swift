// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Pure-math reference vocal inspector for 3–15s zero-shot voice cloning samples.
public enum VoiceReferenceAnalyzer: Sendable {
    private static let minimumDurationSeconds = 3.0
    private static let maximumDurationSeconds = 15.0
    private static let minimumRMSDBFS = -38.0
    private static let floorDBFS = -120.0
    private static let clippingAmplitudeThreshold: Float = 0.99
    private static let maximumClippingRatio = 0.02
    private static let frameSilenceRMSThreshold = 0.005
    private static let maximumSilenceRatio = 0.60

    public static func analyze(pcm: PCMFloatChunk) -> VoiceReferenceHealthReport {
        guard !pcm.samples.isEmpty else {
            return VoiceReferenceHealthReport(
                durationSeconds: 0,
                rmsDBFS: floorDBFS,
                clippingRatio: 0,
                silenceRatio: 1,
                isUsable: false,
                issues: ["参考干声为空"],
            )
        }
        guard pcm.hasOnlyFiniteSamples else {
            return VoiceReferenceHealthReport(
                durationSeconds: pcm.durationSeconds,
                rmsDBFS: floorDBFS,
                clippingRatio: 1,
                silenceRatio: 1,
                isUsable: false,
                issues: ["参考干声包含无效浮点样本（NaN/Inf）"],
            )
        }

        let duration = pcm.durationSeconds
        let rms = Double(pcm.rmsAmplitude)
        let rmsDBFS = rms > 1e-6 ? 20.0 * log10(rms) : floorDBFS
        let clippedCount = pcm.samples.reduce(into: 0) { count, sample in
            if abs(sample) >= clippingAmplitudeThreshold { count += 1 }
        }
        let clippingRatio = Double(clippedCount) / Double(pcm.samples.count)
        let silenceRatio = computeFrameSilenceRatio(pcm: pcm)

        var issues: [String] = []
        if duration < minimumDurationSeconds {
            issues.append("参考干声时长过短（需 3–15 秒）")
        } else if duration > maximumDurationSeconds {
            issues.append("参考干声时长过长（需 3–15 秒）")
        }
        if rmsDBFS < minimumRMSDBFS {
            issues.append("参考干声响度过低（低于 -38 dBFS）")
        }
        if clippingRatio > maximumClippingRatio {
            issues.append("参考干声存在明显削波失真（削波比例超过 2%）")
        }
        if silenceRatio >= maximumSilenceRatio {
            issues.append("参考干声静音比例过高（>= 60%）")
        }

        return VoiceReferenceHealthReport(
            durationSeconds: duration,
            rmsDBFS: rmsDBFS,
            clippingRatio: clippingRatio,
            silenceRatio: silenceRatio,
            isUsable: issues.isEmpty,
            issues: issues,
        )
    }

    private static func computeFrameSilenceRatio(pcm: PCMFloatChunk) -> Double {
        let frameSampleCount = max(1, (pcm.sampleRate / 50) * pcm.channels)
        var totalFrames = 0
        var silentFrames = 0
        var offset = 0
        while offset < pcm.samples.count {
            let end = min(offset + frameSampleCount, pcm.samples.count)
            var sumSquares = 0.0
            for index in offset ..< end {
                let value = Double(pcm.samples[index])
                sumSquares += value * value
            }
            if sqrt(sumSquares / Double(end - offset)) < frameSilenceRMSThreshold {
                silentFrames += 1
            }
            totalFrames += 1
            offset = end
        }
        return totalFrames > 0 ? Double(silentFrames) / Double(totalFrames) : 1.0
    }
}
