// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithAI
import KithContracts
import KithCore
import os
import Testing

@Suite("Phase 7 Step 38a — Dual RoFormer, SoulX-Singer / YingMusic-SVC A/B, Cache Invalidation & Cleanup")
struct ZeroShotCoverPipelineTests {
    private func makeSandbox() throws -> (URL, KithPaths, URL, URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-step38a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let paths = KithPaths(rootURL: base.appendingPathComponent("kith-root", isDirectory: true))
        try paths.ensureCoreDirectories()

        let songURL = paths.cacheDir.appendingPathComponent("user_song.wav")
        let dryVocalURL = paths.cacheDir.appendingPathComponent("char_dry_vocal.wav")
        try Data("RIFF-source-song".utf8).write(to: songURL)
        try Data("RIFF-dry-vocal".utf8).write(to: dryVocalURL)
        return (base, paths, songURL, dryVocalURL)
    }

    private func cleanup(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch {
            Issue.record("Failed to clean up temporary directory: \(error)")
        }
    }

    private func makeStubRunner(
        failDereverb: Bool = false,
        failSVC: Bool = false,
        recordedCalls: OSAllocatedUnfairLock<[(UVSubVenvKind, [String])]>,
    ) -> CoverSubVenvRunner {
        { kind, args, _ in
            recordedCalls.withLock { $0.append((kind, args)) }

            if kind == .audioSeparator {
                let model = Self.flagValue("--model_name", in: args) ?? ""
                let outDir = URL(fileURLWithPath: Self.flagValue("--output_dir", in: args) ?? "")
                if model == DualRoFormerStemSeparator.karaokeModelName {
                    try Data("vocals-stage1".utf8).write(to: outDir.appendingPathComponent("vocals.wav"))
                    try Data("inst-stage1".utf8).write(to: outDir.appendingPathComponent("instrumental.wav"))
                    return UVCommandOutcome(
                        exitCode: 0, terminatingSignal: nil, wasTimedOut: false,
                        wasCancelled: false, stdoutTail: "stage1 ok", stderrTail: "",
                    )
                }
                if failDereverb {
                    return UVCommandOutcome(
                        exitCode: 1, terminatingSignal: nil, wasTimedOut: false,
                        wasCancelled: false, stdoutTail: "", stderrTail: "dereverb OOM",
                    )
                }
                try Data("dereverb-vocals".utf8).write(to: outDir.appendingPathComponent("dereverb_vocals.wav"))
                return UVCommandOutcome(
                    exitCode: 0, terminatingSignal: nil, wasTimedOut: false,
                    wasCancelled: false, stdoutTail: "stage2 ok", stderrTail: "",
                )
            }

            if failSVC {
                throw KithDomainError(
                    code: .subprocessFailed,
                    userFacingSummaryKey: "error.gentle.title",
                    diagnosticDetail: "Simulated SVC inference failure",
                )
            }

            let outDir = URL(fileURLWithPath: Self.flagValue("--output-dir", in: args) ?? "")
            let cacheHit = Self.flagValue("--cache-hit", in: args) == "1"
            let engine = Self.flagValue("--engine", in: args) ?? "unknown"
            let outWav = outDir.appendingPathComponent("svc_\(engine).wav")
            try Data("converted-by-\(engine)".utf8).write(to: outWav)

            // Emit realistic noisy PyTorch/tqdm stdout followed by a single-line JSON receipt on the last line.
            let noisyStdout = """
            UserWarning: Torch MPS fallback enabled for op aten::stft
            100%|██████████| 32/32 [00:02<00:00, 14.1it/s]
            {"status":"ok","output_path":"\(outWav.path)","cache_hit":\(cacheHit ? "true" : "false")}
            """
            return UVCommandOutcome(
                exitCode: 0, terminatingSignal: nil, wasTimedOut: false,
                wasCancelled: false, stdoutTail: noisyStdout, stderrTail: "",
            )
        }
    }

    private static func flagValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    // MARK: - 1. Dual RoFormer + SoulX-Singer / YingMusic-SVC A/B + Offline Manifest + 0600 + Cleanup

    @Test
    func `ZeroShotCoverPipeline supports SoulX-Singer and YingMusic-SVC A/B switching with isolated dirs, offline manifest, 0600 outputs, and clean tmpDir`(
    ) async throws {
        let (sandbox, paths, songURL, dryVocalURL) = try makeSandbox()
        defer { cleanup(sandbox) }

        let calls = OSAllocatedUnfairLock(initialState: [(UVSubVenvKind, [String])]())
        let pipeline = ZeroShotCoverPipeline(paths: paths, runner: makeStubRunner(recordedCalls: calls))

        for engine in ZeroShotSVCEngineKind.allCases {
            let req = SingingCoverRequest(
                requestID: "req_\(engine.rawValue)",
                characterID: "char_kith",
                sourceAudioPath: songURL.path,
                referenceVoice: SingingCoverReferenceVoice(
                    characterID: "char_kith",
                    dryVocalPath: dryVocalURL.path,
                    contentSHA256: "sha_voice_v1",
                    durationSeconds: 18.5,
                ),
                preferredEngine: engine,
            )
            let result = try await pipeline.run(request: req)
            #expect(result.engineUsed == engine)
            #expect(result.wasDereverbFallbackUsed == false)
            #expect(result.wasStagingDirectoryCleaned == true)
            #expect(result.referenceVoiceSHA256 == "sha_voice_v1")

            let vocalAttrs = try FileManager.default.attributesOfItem(atPath: result.convertedVocalsURL.path)
            let instAttrs = try FileManager.default.attributesOfItem(atPath: result.instrumentalURL.path)
            #expect(((vocalAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o600)
            #expect(((instAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o600)
        }

        // Offline download_checks.json must exist and Stage 1/2 must have used distinct subdirectories.
        let checksFile = paths.cacheDir
            .appendingPathComponent("audio-separator-models/download_checks.json")
        #expect(FileManager.default.fileExists(atPath: checksFile.path) == true)

        let recorded = calls.withLock { $0 }
        let stage1Dirs = recorded.filter { $0.1.contains(DualRoFormerStemSeparator.karaokeModelName) }
            .compactMap { Self.flagValue("--output_dir", in: $0.1) }
        let stage2Dirs = recorded.filter { $0.1.contains(DualRoFormerStemSeparator.dereverbModelName) }
            .compactMap { Self.flagValue("--output_dir", in: $0.1) }
        #expect(!stage1Dirs.isEmpty && !stage2Dirs.isEmpty)
        #expect(Set(stage1Dirs).isDisjoint(with: Set(stage2Dirs)))

        // Zero leftover cover-job-* directories in tmpDir.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: paths.tmpDir.path)
            .filter { $0.hasPrefix("cover-job-") }
        #expect(leftovers.isEmpty)
    }

    // MARK: - 2. Reference Dry-Vocal Feature Cache Hit & Auto-Invalidation on SHA Change

    @Test
    func `Reference feature cache hits on identical SHA and automatically purges stale cache on SHA change`(
    ) async throws {
        let (sandbox, paths, songURL, dryVocalURL) = try makeSandbox()
        defer { cleanup(sandbox) }

        let calls = OSAllocatedUnfairLock(initialState: [(UVSubVenvKind, [String])]())
        let pipeline = ZeroShotCoverPipeline(paths: paths, runner: makeStubRunner(recordedCalls: calls))

        func runWithSHA(_ sha: String, reqID: String) async throws -> ZeroShotCoverRawResult {
            let req = SingingCoverRequest(
                requestID: reqID,
                characterID: "char_kith",
                sourceAudioPath: songURL.path,
                referenceVoice: SingingCoverReferenceVoice(
                    characterID: "char_kith",
                    dryVocalPath: dryVocalURL.path,
                    contentSHA256: sha,
                    durationSeconds: 15.0,
                ),
                preferredEngine: .soulXSinger,
            )
            return try await pipeline.run(request: req)
        }

        let featureDir = paths.cacheDir
            .appendingPathComponent("svc-features/char_kith/soulx_singer", isDirectory: true)

        // 1st run with sha_a -> miss and persist sha_a.feat
        let r1 = try await runWithSHA("sha_a", reqID: "req_1")
        #expect(r1.referenceFeatureCacheHit == false)
        #expect(FileManager.default.fileExists(atPath: featureDir.appendingPathComponent("sha_a.feat").path))

        // 2nd run with same sha_a -> cache hit
        let r2 = try await runWithSHA("sha_a", reqID: "req_2")
        #expect(r2.referenceFeatureCacheHit == true)

        // 3rd run with new sha_b -> stale sha_a.feat purged, sha_b.feat created, cacheHit == false
        let r3 = try await runWithSHA("sha_b", reqID: "req_3")
        #expect(r3.referenceFeatureCacheHit == false)
        #expect(FileManager.default.fileExists(atPath: featureDir.appendingPathComponent("sha_a.feat").path) == false)
        #expect(FileManager.default.fileExists(atPath: featureDir.appendingPathComponent("sha_b.feat").path) == true)
    }

    // MARK: - 3. Dereverb Fallback, Exception Cleanup, URL/Traversal Block & Zero-RVC Contract

    @Test
    func `Pipeline degrades cleanly on dereverb failure, cleans tmpDir on SVC error, blocks remote URLs/traversal, and has zero RVC`(
    ) async throws {
        // Zero-RVC contract assertion
        #expect(ZeroShotSVCEngineKind.allCases == [.soulXSinger, .yingMusicSVC])

        let (sandbox, paths, songURL, dryVocalURL) = try makeSandbox()
        defer { cleanup(sandbox) }

        let refVoice = SingingCoverReferenceVoice(
            characterID: "char_kith",
            dryVocalPath: dryVocalURL.path,
            contentSHA256: "sha_clean",
            durationSeconds: 12.0,
        )

        // 3a. Dereverb failure degrades smoothly without failing cover generation.
        let dereverbCalls = OSAllocatedUnfairLock(initialState: [(UVSubVenvKind, [String])]())
        let dereverbFallbackPipeline = ZeroShotCoverPipeline(
            paths: paths,
            runner: makeStubRunner(failDereverb: true, recordedCalls: dereverbCalls),
        )
        let fallbackResult = try await dereverbFallbackPipeline.run(
            request: SingingCoverRequest(
                requestID: "req_dereverb_fb",
                characterID: "char_kith",
                sourceAudioPath: songURL.path,
                referenceVoice: refVoice,
                preferredEngine: .yingMusicSVC,
            ),
        )
        #expect(fallbackResult.wasDereverbFallbackUsed == true)
        #expect(fallbackResult.wasStagingDirectoryCleaned == true)

        // 3b. SVC failure propagates error AND unconditionally deletes cover-job-* staging dir.
        let errorCalls = OSAllocatedUnfairLock(initialState: [(UVSubVenvKind, [String])]())
        let failingPipeline = ZeroShotCoverPipeline(
            paths: paths,
            runner: makeStubRunner(failSVC: true, recordedCalls: errorCalls),
        )
        do {
            _ = try await failingPipeline.run(
                request: SingingCoverRequest(
                    requestID: "req_svc_fail",
                    characterID: "char_kith",
                    sourceAudioPath: songURL.path,
                    referenceVoice: refVoice,
                ),
            )
            Issue.record("Expected subprocessFailed from failing SVC worker")
        } catch let error as KithDomainError {
            #expect(error.code == .subprocessFailed)
        }
        let leftoversAfterError = try FileManager.default.contentsOfDirectory(atPath: paths.tmpDir.path)
            .filter { $0.hasPrefix("cover-job-") }
        #expect(leftoversAfterError.isEmpty)

        // 3c. Remote URLs, traversal paths, and host files are rejected with ZERO subprocess invocations.
        let blockedCalls = OSAllocatedUnfairLock(initialState: [(UVSubVenvKind, [String])]())
        let guardPipeline = ZeroShotCoverPipeline(paths: paths, runner: makeStubRunner(recordedCalls: blockedCalls))
        for badInput in ["https://example.com/song.mp3", "../escape.wav", "/etc/passwd"] {
            let badReq = SingingCoverRequest(
                requestID: "req_bad",
                characterID: "char_kith",
                sourceAudioPath: badInput,
                referenceVoice: refVoice,
            )
            do {
                _ = try await guardPipeline.run(request: badReq)
                Issue.record("Expected securityPathTraversal for '\(badInput)'")
            } catch let error as KithDomainError {
                #expect(error.code == .securityPathTraversal)
            }
        }
        #expect(blockedCalls.withLock { $0.isEmpty } == true)
    }
}
