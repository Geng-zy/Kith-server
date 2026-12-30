// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// High-energy chorus segment located by `ChorusWindowLocator` with safe fade boundaries.
public struct ChorusWindow: Sendable, Equatable, Codable {
    public let startSeconds: Double
    public let endSeconds: Double
    public let fadeInSeconds: Double
    public let fadeOutSeconds: Double
    public let peakRMS: Double

    public var durationSeconds: Double {
        max(0.0, endSeconds - startSeconds)
    }

    public init(
        startSeconds: Double,
        endSeconds: Double,
        fadeInSeconds: Double,
        fadeOutSeconds: Double,
        peakRMS: Double,
    ) {
        let safeStart = (startSeconds.isFinite && startSeconds >= 0) ? startSeconds : 0
        let safeEnd = (endSeconds.isFinite && endSeconds >= safeStart) ? endSeconds : safeStart
        let duration = safeEnd - safeStart
        let maxFade = duration * 0.45
        self.startSeconds = safeStart
        self.endSeconds = safeEnd
        fadeInSeconds.isFinite
            ? (self.fadeInSeconds = min(maxFade, max(0.0, fadeInSeconds)))
            : (self.fadeInSeconds = 0)
        fadeOutSeconds.isFinite
            ? (self.fadeOutSeconds = min(maxFade, max(0.0, fadeOutSeconds)))
            : (self.fadeOutSeconds = 0)
        self.peakRMS = (peakRMS.isFinite && peakRMS >= 0) ? peakRMS : 0
    }
}

/// Primitive 1: O(N) squared-prefix-sum sliding RMS energy window locating the vocal/song chorus climax.
public enum ChorusWindowLocator: Sendable {
    public static func detectChorusWindow(
        samples: [Float],
        sampleRate: Int,
        windowSeconds: Double = 20.0,
        hopSeconds: Double = 0.5,
        fadeSeconds: Double = 1.5,
    ) -> ChorusWindow {
        guard sampleRate > 0, !samples.isEmpty else {
            return ChorusWindow(startSeconds: 0, endSeconds: 0, fadeInSeconds: 0, fadeOutSeconds: 0, peakRMS: 0)
        }

        let sr = Double(sampleRate)
        let safeWindow = (windowSeconds.isFinite && windowSeconds > 0) ? windowSeconds : 20.0
        let safeHop = (hopSeconds.isFinite && hopSeconds > 0) ? hopSeconds : 0.5
        let safeFade = (fadeSeconds.isFinite && fadeSeconds >= 0) ? fadeSeconds : 1.5

        let windowSamples = min(samples.count, max(1, Int((safeWindow * sr).rounded())))
        let hopSamples = max(1, Int((safeHop * sr).rounded()))

        // O(N) cumulative sum of squares prevents O(N*W) rescanning and handles NaN/Inf safely.
        var prefixSq = [Double](repeating: 0.0, count: samples.count + 1)
        var runningSum = 0.0
        for i in 0 ..< samples.count {
            let s = samples[i]
            if s.isFinite {
                let d = Double(s)
                runningSum += d * d
            }
            prefixSq[i + 1] = runningSum
        }

        let maxStart = samples.count - windowSamples
        var bestStart = 0
        var bestRMS = -1.0

        var start = 0
        while start <= maxStart {
            let sumSq = max(0.0, prefixSq[start + windowSamples] - prefixSq[start])
            let rms = (sumSq / Double(windowSamples)).squareRoot()
            if rms > bestRMS {
                bestRMS = rms
                bestStart = start
            }
            start += hopSamples
        }

        if maxStart > 0, (maxStart % hopSamples) != 0 {
            let sumSq = max(0.0, prefixSq[samples.count] - prefixSq[maxStart])
            let rms = (sumSq / Double(windowSamples)).squareRoot()
            if rms > bestRMS {
                bestRMS = rms
                bestStart = maxStart
            }
        }

        let startSec = Double(bestStart) / sr
        let endSec = Double(bestStart + windowSamples) / sr
        return ChorusWindow(
            startSeconds: startSec,
            endSeconds: endSec,
            fadeInSeconds: safeFade,
            fadeOutSeconds: safeFade,
            peakRMS: max(0.0, bestRMS),
        )
    }
}

/// Output of `DereverbFlatnessGuard.blend`, preserving per-frame blend weights for deterministic auditing.
public struct DereverbBlendResult: Sendable, Equatable {
    public let blendedSamples: [Float]
    public let averageDereverbBlend: Double
    public let frameBlends: [Double]

    public init(blendedSamples: [Float], averageDereverbBlend: Double, frameBlends: [Double]) {
        self.blendedSamples = blendedSamples
        self.averageDereverbBlend = averageDereverbBlend
        self.frameBlends = frameBlends
    }
}

/// Primitive 2: Per-frame Wiener spectral flatness & energy-spike fallback guard suppressing
/// Mel-Band RoFormer dereverb noise bursts (`+15–20 dB`) by blending cleanly back to dry `leadVocals`.
public enum DereverbFlatnessGuard: Sendable {
    public static func blend(
        leadVocals: [Float],
        dereverbVocals: [Float],
        frameSize: Int = 256,
    ) -> DereverbBlendResult {
        let count = min(leadVocals.count, dereverbVocals.count)
        guard count > 0 else {
            return DereverbBlendResult(blendedSamples: [], averageDereverbBlend: 1.0, frameBlends: [])
        }

        let fftSize = nearestPowerOfTwo(clamped: frameSize, minSize: 64, maxSize: 2048)
        let window = hannWindow(length: fftSize)

        var output = [Float](repeating: 0.0, count: count)
        var blends: [Double] = []
        blends.reserveCapacity((count + fftSize - 1) / fftSize)

        var offset = 0
        while offset < count {
            let chunkLen = min(fftSize, count - offset)
            var leadFrame = [Double](repeating: 0.0, count: fftSize)
            var derevFrame = [Double](repeating: 0.0, count: fftSize)

            var leadSqSum = 0.0
            var derevSqSum = 0.0
            for i in 0 ..< chunkLen {
                let l = leadVocals[offset + i].isFinite ? Double(leadVocals[offset + i]) : 0.0
                let d = dereverbVocals[offset + i].isFinite ? Double(dereverbVocals[offset + i]) : 0.0
                leadSqSum += l * l
                derevSqSum += d * d
                leadFrame[i] = l * window[i]
                derevFrame[i] = d * window[i]
            }

            let leadFlatness = spectralFlatness(windowedFrame: leadFrame)
            let derevFlatness = spectralFlatness(windowedFrame: derevFrame)
            let flatnessDelta = max(0.0, derevFlatness - leadFlatness)

            let leadRMS = (leadSqSum / Double(chunkLen)).squareRoot()
            let derevRMS = (derevSqSum / Double(chunkLen)).squareRoot()
            let gainDB = 20.0 * log10(max(derevRMS, 1e-9) / max(leadRMS, 1e-9))

            var flatnessPenalty = 0.0
            if derevFlatness > 0.35, flatnessDelta > 0.15 {
                flatnessPenalty = min(1.0, (flatnessDelta - 0.15) / 0.30)
            }
            var gainPenalty = 0.0
            if gainDB > 6.0 {
                gainPenalty = min(1.0, (gainDB - 6.0) / 8.0)
            }

            let frameBlend = max(0.0, min(1.0, 1.0 - max(flatnessPenalty, gainPenalty)))
            blends.append(frameBlend)

            let wDerev = Float(frameBlend)
            let wLead = Float(1.0 - frameBlend)
            for i in 0 ..< chunkLen {
                let l = leadVocals[offset + i].isFinite ? leadVocals[offset + i] : 0.0
                let d = dereverbVocals[offset + i].isFinite ? dereverbVocals[offset + i] : 0.0
                output[offset + i] = wDerev * d + wLead * l
            }
            offset += fftSize
        }

        let avgBlend = blends.isEmpty ? 1.0 : blends.reduce(0.0, +) / Double(blends.count)
        return DereverbBlendResult(blendedSamples: output, averageDereverbBlend: avgBlend, frameBlends: blends)
    }

    /// Computes Wiener spectral flatness (geometric mean / arithmetic mean of positive-frequency FFT magnitudes).
    static func spectralFlatness(windowedFrame: [Double]) -> Double {
        let n = windowedFrame.count
        guard n >= 4 else { return 0.0 }
        var real = windowedFrame
        var imag = [Double](repeating: 0.0, count: n)
        radix2FFT(real: &real, imag: &imag)

        let half = n / 2
        var sumMag = 0.0
        var sumLogMag = 0.0
        let binCount = Double(half - 1)
        guard binCount > 0 else { return 0.0 }

        for k in 1 ..< half {
            let mag = (real[k] * real[k] + imag[k] * imag[k]).squareRoot()
            sumMag += mag
            sumLogMag += log(max(mag, 1e-12))
        }
        let arithMean = sumMag / binCount
        guard arithMean > 1e-9 else { return 0.0 }
        let geoMean = exp(sumLogMag / binCount)
        return min(1.0, max(0.0, geoMean / arithMean))
    }

    private static func radix2FFT(real: inout [Double], imag: inout [Double]) {
        let n = real.count
        var j = 0
        for i in 1 ..< n {
            var bit = n >> 1
            while j & bit != 0 {
                j ^= bit
                bit >>= 1
            }
            j ^= bit
            if i < j {
                real.swapAt(i, j)
                imag.swapAt(i, j)
            }
        }

        var len = 2
        while len <= n {
            let halfLen = len >> 1
            let angleStep = -2.0 * Double.pi / Double(len)
            let wStepRe = cos(angleStep)
            let wStepIm = sin(angleStep)

            var start = 0
            while start < n {
                var wRe = 1.0
                var wIm = 0.0
                for k in 0 ..< halfLen {
                    let uRe = real[start + k]
                    let uIm = imag[start + k]
                    let vRe = real[start + k + halfLen] * wRe - imag[start + k + halfLen] * wIm
                    let vIm = real[start + k + halfLen] * wIm + imag[start + k + halfLen] * wRe
                    real[start + k] = uRe + vRe
                    imag[start + k] = uIm + vIm
                    real[start + k + halfLen] = uRe - vRe
                    imag[start + k + halfLen] = uIm - vIm
                    let nextRe = wRe * wStepRe - wIm * wStepIm
                    wIm = wRe * wStepIm + wIm * wStepRe
                    wRe = nextRe
                }
                start += len
            }
            len <<= 1
        }
    }

    private static func hannWindow(length: Int) -> [Double] {
        guard length > 1 else { return [1.0] }
        let denom = Double(length - 1)
        return (0 ..< length).map { i in 0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / denom)) }
    }

    private static func nearestPowerOfTwo(clamped value: Int, minSize: Int, maxSize: Int) -> Int {
        let clamped = min(maxSize, max(minSize, value))
        var power = minSize
        while power < clamped, power * 2 <= maxSize {
            power *= 2
        }
        return power
    }
}

/// Result of `-50 dBFS` vocal silence screening on separated lead vocals.
public struct VocalActivityAssessment: Sendable, Equatable, Codable {
    public let rmsDBFS: Double
    public let peakDBFS: Double
    public let isAcceptable: Bool
    public let rejectionReason: String?

    public init(rmsDBFS: Double, peakDBFS: Double, isAcceptable: Bool, rejectionReason: String?) {
        self.rmsDBFS = rmsDBFS
        self.peakDBFS = peakDBFS
        self.isAcceptable = isAcceptable
        self.rejectionReason = rejectionReason
    }
}

/// Primitive 3: Early `-50 dBFS` vocal silence gate rejecting pure-instrumental inputs before SVC compute.
public enum VocalActivityGate: Sendable {
    public static let defaultSilenceThresholdDBFS: Double = -50.0
    public static let minimumFloorDBFS: Double = -120.0

    public static func evaluate(
        vocalSamples: [Float],
        silenceThresholdDBFS: Double = VocalActivityGate.defaultSilenceThresholdDBFS,
    ) -> VocalActivityAssessment {
        let threshold = silenceThresholdDBFS.isFinite ? silenceThresholdDBFS : defaultSilenceThresholdDBFS
        guard !vocalSamples.isEmpty else {
            return VocalActivityAssessment(
                rmsDBFS: minimumFloorDBFS,
                peakDBFS: minimumFloorDBFS,
                isAcceptable: false,
                rejectionReason: "separated_vocals_empty",
            )
        }

        var sumSq = 0.0
        var peak = 0.0
        var validCount = 0
        for sample in vocalSamples where sample.isFinite {
            let d = Double(sample)
            sumSq += d * d
            peak = max(peak, abs(d))
            validCount += 1
        }
        guard validCount > 0 else {
            return VocalActivityAssessment(
                rmsDBFS: minimumFloorDBFS,
                peakDBFS: minimumFloorDBFS,
                isAcceptable: false,
                rejectionReason: "separated_vocals_non_finite",
            )
        }

        let rms = (sumSq / Double(validCount)).squareRoot()
        let rmsDB = rms > 1e-6 ? max(minimumFloorDBFS, 20.0 * log10(rms)) : minimumFloorDBFS
        let peakDB = peak > 1e-6 ? max(minimumFloorDBFS, 20.0 * log10(peak)) : minimumFloorDBFS
        let acceptable = rmsDB >= threshold
        return VocalActivityAssessment(
            rmsDBFS: rmsDB,
            peakDBFS: peakDB,
            isAcceptable: acceptable,
            rejectionReason: acceptable ? nil : "separated_vocals_below_silence_threshold",
        )
    }
}
