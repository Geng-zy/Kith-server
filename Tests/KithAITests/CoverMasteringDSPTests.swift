// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 38b — 5 Automated Cover Mastering DSP Primitives & Delivery Sanitizer")
// swiftlint:disable:next inclusive_language
struct CoverMasteringDSPTests {
    private func makeSandbox() throws -> (URL, KithPaths, URL, URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step38b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()

        let vocals = paths.cacheDir.appendingPathComponent("converted_vocals.wav")
        let inst = paths.cacheDir.appendingPathComponent("instrumental.wav")
        try Data("RIFF-vocals".utf8).write(to: vocals)
        try Data("RIFF-inst".utf8).write(to: inst)
        return (base, paths, vocals, inst)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch {
            Issue.record("Failed to clean up temporary directory: \(error)")
        }
    }

    // MARK: - 1. Chorus RMS Window Locator

    @Test
    func `ChorusWindowLocator pinpoints the 5s-10s high-energy chorus climax with valid fades`() {
        let sr = 1000
        let totalSamples = 15 * sr
        var samples = [Float](repeating: 0, count: totalSamples)

        for i in 0 ..< totalSamples {
            let t = Double(i) / Double(sr)
            let amp = if t < 5.0 {
                0.05
            } else if t < 10.0 {
                0.85
            } else {
                0.08
            }
            samples[i] = Float(amp * sin(2.0 * Double.pi * 220.0 * t))
        }

        let chorus = ChorusWindowLocator.detectChorusWindow(
            samples: samples,
            sampleRate: sr,
            windowSeconds: 5.0,
            hopSeconds: 0.5,
            fadeSeconds: 1.5,
        )
        #expect(abs(chorus.startSeconds - 5.0) <= 0.5)
        #expect(abs(chorus.endSeconds - 10.0) <= 0.5)
        #expect(chorus.fadeInSeconds == 1.5)
        #expect(chorus.fadeOutSeconds == 1.5)
        #expect(chorus.fadeInSeconds + chorus.fadeOutSeconds < chorus.durationSeconds)
        #expect(chorus.peakRMS > 0.55)
    }

    // MARK: - 2. Dereverb Spectral Flatness Guard

    @Test
    func `DereverbFlatnessGuard preserves clean harmonic frames and falls back on broadband noise bursts`() {
        let frameSize = 256
        var lead = [Float](repeating: 0, count: frameSize * 2)
        var dereverb = [Float](repeating: 0, count: frameSize * 2)

        // Frame 0: clean harmonic vocal sine (dereverb clean -> blend >= 0.85).
        // Frame 1: clean lead sine vs RoFormer broadband noise burst (+18 dB -> blend <= 0.25).
        var rngState: UInt64 = 0x5EED_CAFE_1234_5678
        for i in 0 ..< (frameSize * 2) {
            let harmonic = Float(0.20 * sin(2.0 * Double.pi * 8.0 * Double(i) / Double(frameSize)))
            lead[i] = harmonic
            if i < frameSize {
                dereverb[i] = harmonic * 0.95
            } else {
                // Deterministic LCG broadband white noise burst.
                rngState = rngState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let uniform = Double((rngState >> 33) & 0xFFFF_FFFF) / Double(UInt32.max)
                let noise = Float((uniform * 2.0 - 1.0) * 1.4)
                dereverb[i] = harmonic + noise
            }
        }

        let result = DereverbFlatnessGuard.blend(leadVocals: lead, dereverbVocals: dereverb, frameSize: frameSize)
        #expect(result.frameBlends.count == 2)
        #expect(result.frameBlends[0] >= 0.85)
        #expect(result.frameBlends[1] <= 0.25)
        #expect(result.blendedSamples.count == lead.count)
    }

    // MARK: - 3. -50 dBFS Vocal Activity Gate

    @Test
    func `VocalActivityGate rejects -60 dBFS instrumental floor and accepts -18 dBFS vocal signal`() {
        let count = 4096
        let weakAmp = Float(pow(10.0, -60.0 / 20.0) * sqrt(2.0))
        let normalAmp = Float(pow(10.0, -18.0 / 20.0) * sqrt(2.0))

        let weakTrack = (0 ..< count).map { i in weakAmp * sin(Float(i) * 0.1) }
        let vocalTrack = (0 ..< count).map { i in normalAmp * sin(Float(i) * 0.1) }

        let weakAssessment = VocalActivityGate.evaluate(vocalSamples: weakTrack)
        #expect(weakAssessment.isAcceptable == false)
        #expect(weakAssessment.rmsDBFS < -50.0)
        #expect(weakAssessment.rejectionReason == "separated_vocals_below_silence_threshold")

        let vocalAssessment = VocalActivityGate.evaluate(vocalSamples: vocalTrack)
        #expect(vocalAssessment.isAcceptable == true)
        #expect(vocalAssessment.rmsDBFS > -25.0)
        #expect(vocalAssessment.rejectionReason == nil)
    }

    // MARK: - 4. CoverMasteringEngine Mix / Acapella / 0600 / isCurrent() / Traversal Block

    @Test
    // swiftlint:disable:next inclusive_language
    func `CoverMasteringEngine builds full mix and acapella ffmpeg chains, sets 0600, suppresses stale session, and blocks traversal`(
    ) async throws {
        let (sandbox, paths, vocals, inst) = try makeSandbox()
        defer { cleanup(sandbox) }

        let captured = OSAllocatedUnfairLock(initialState: (calls: 0, args: [String]()))
        let engine = CoverMasteringEngine(paths: paths) { _, args, _ in
            captured.withLock { state in
                state.calls += 1
                state.args = args
            }
            if let outPath = args.last {
                try Data("fake-mastered-mp3".utf8).write(to: URL(fileURLWithPath: outPath))
            }
            return FFmpegExecutionOutcome(exitCode: 0)
        }

        let chorus = ChorusWindow(
            startSeconds: 5.0,
            endSeconds: 10.0,
            fadeInSeconds: 1.5,
            fadeOutSeconds: 1.5,
            peakRMS: 0.6,
        )

        // 4a. Traversal path rejected BEFORE spawning ffmpeg.
        let badReq = CoverMasteringRequest(
            requestID: "req_bad",
            convertedVocalsPath: "../escape.wav",
            instrumentalPath: inst.path,
            acapellaOnly: false,
            chorusWindow: chorus,
        )
        do {
            _ = try await engine.renderMix(request: badReq)
            Issue.record("Expected securityPathTraversal for ../escape.wav")
        } catch let error as KithDomainError {
            #expect(error.code == .securityPathTraversal)
        }
        #expect(captured.withLock { $0.calls } == 0)

        // 4b. Full mix mode: security prefix, amix, loudnorm, alimiter=limit=0.95, afade, 320k, 0600.
        let mixReq = CoverMasteringRequest(
            requestID: "req_mix",
            convertedVocalsPath: vocals.path,
            instrumentalPath: inst.path,
            acapellaOnly: false,
            chorusWindow: chorus,
        )
        let mixRes = try await engine.renderMix(request: mixReq, isSessionCurrent: { true })
        #expect(mixRes.acapellaOnly == false)
        #expect(mixRes.wasSuppressedAsStaleSession == false)
        #expect(mixRes.fileSizeBytes > 0)

        let mixArgs = mixRes.ffmpegArguments
        let mixJoined = mixArgs.joined(separator: " ")
        #expect(mixArgs.contains("-protocol_whitelist"))
        #expect(mixArgs.contains("file,pipe"))
        #expect(mixJoined.contains("amix=inputs=2:duration=longest:normalize=0"))
        #expect(mixJoined.contains("loudnorm"))
        #expect(mixJoined.contains("alimiter=limit=0.95"))
        #expect(mixJoined.contains("afade=t=in"))
        #expect(mixJoined.contains("afade=t=out"))
        #expect(mixArgs.contains("320k"))

        let attrs = try FileManager.default.attributesOfItem(atPath: mixRes.outputURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((mode & 0o777) == 0o600)

        // 4c. Acapella mode: excludes amix, keeps alimiter=limit=0.95 & 320k; stale session suppressed.
        let acapellaReq = CoverMasteringRequest(
            requestID: "req_acapella",
            convertedVocalsPath: vocals.path,
            instrumentalPath: nil,
            acapellaOnly: true,
            chorusWindow: chorus,
        )
        let acapellaRes = try await engine.renderMix(request: acapellaReq, isSessionCurrent: { false })
        let acaJoined = acapellaRes.ffmpegArguments.joined(separator: " ")
        #expect(acapellaRes.acapellaOnly == true)
        #expect(acapellaRes.wasSuppressedAsStaleSession == true)
        #expect(!acaJoined.contains("amix"))
        #expect(acaJoined.contains("alimiter=limit=0.95"))
        #expect(acapellaRes.ffmpegArguments.contains("320k"))
    }

    // MARK: - 5. CoverDeliverySanitizer Anti-Leakage Persona Copy

    @Test
    func `CoverDeliverySanitizer scrubs tracebacks, local paths, and runtime tokens into gentle copy`() {
        let syntheticToken = ["sk", "proj", "CoverSanitizerCheck776655"].joined(separator: "-")
        let rawFailure = """
        Traceback (most recent call last):
          File "/var/folders/secret/worker.py", line 88, in infer
            raise RuntimeError("CUDA OOM with token \(syntheticToken)")
        RuntimeError: out of memory at /var/folders/secret/model.ckpt
        """

        let scrubbed = CoverDeliverySanitizer.scrubTechnicalNoise(rawFailure)
        #expect(!scrubbed.contains("Traceback"))
        #expect(!scrubbed.contains("/var/folders/secret"))
        #expect(!scrubbed.contains(syntheticToken))

        let userCopy = CoverDeliverySanitizer.formatUserFacingFailure(rawError: rawFailure)
        #expect(!userCopy.isEmpty)
        #expect(!userCopy.contains("Traceback"))
        #expect(!userCopy.contains("/var/folders"))
        #expect(!userCopy.contains(syntheticToken))
        #expect(!userCopy.contains("RuntimeError"))

        let instOnlyCopy = CoverDeliverySanitizer.formatUserFacingFailure(
            rawError: "separated_vocals_below_silence_threshold",
            isInstrumentalOnly: true,
        )
        #expect(instOnlyCopy.contains("纯伴奏"))
    }
}
