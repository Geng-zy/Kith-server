// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreVideo
import Foundation
import GRDB
import KithAI
import KithContracts
import KithCore
@testable import KithDaemon
import KithMemory
import os
import Testing

private struct BenchFixedMemoryProbe: HardwareMemoryProbe, Sendable {
    let gigabytes: UInt64
    func sample() -> HardwareMemoryProbeResult {
        let bytes = gigabytes * 1024 * 1024 * 1024
        return HardwareMemoryProbeResult(physicalMemoryBytes: bytes, recommendedMaxWorkingSetBytes: bytes / 2)
    }
}

private struct BenchLocalEmbedder64D: EmbeddingProvider, Sendable {
    let providerID = "bench-local-64d"
    let endpoint = "local://mlx-bench"
    let modelName = "bench-embed-64d"
    let isLocal = true

    func embed(texts: [String]) async throws -> [[Float]] { texts.map { Self.vector(for: $0) } }

    static func vector(for text: String) -> [Float] {
        var vec = [Float](repeating: 0.05, count: 64)
        var bucket = 0
        for byte in text.utf8 {
            bucket = (bucket &* 31 &+ Int(byte)) & 63
            vec[bucket] += 1.0
        }
        return vec
    }
}

private final class BenchRemoteGuardEmbedder: EmbeddingProvider, Sendable {
    let providerID = "bench-remote-blocked"
    let endpoint = "https://embed.example.com/v1"
    let modelName = "remote-blocked"
    let isLocal = false
    private let calls = OSAllocatedUnfairLock(initialState: 0)

    func embed(texts _: [String]) async throws -> [[Float]] {
        calls.withLock { $0 += 1 }
        return [[Float](repeating: 0.1, count: 64)]
    }

    func callCount() -> Int { calls.withLock { $0 } }
}

private enum BenchStats {
    static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
    }

    static func percentile(_ samples: [Double], p: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        return sorted[min(sorted.count - 1, max(0, Int(ceil(p * Double(sorted.count))) - 1))]
    }

    static func fmt(_ value: Double) -> String { String(format: "%.3f", value) }

    static func findDefaultMetallibSizeBytes() -> Int64? {
        let fm = FileManager.default
        for bundle in Bundle.allBundles {
            guard let resURL = bundle.resourceURL else { continue }
            for rel in ["mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib", "default.metallib"] {
                let candidate = resURL.appendingPathComponent(rel)
                if rel == "default.metallib", bundle.bundleURL.lastPathComponent != "mlx-swift_Cmlx.bundle" { continue }
                guard fm.fileExists(atPath: candidate.path) else { continue }
                do {
                    if let size = try (fm.attributesOfItem(atPath: candidate.path)[.size] as? NSNumber)?.int64Value {
                        return size
                    }
                } catch { continue }
            }
        }
        return nil
    }

    static func makeMaskBuffer(width: Int, height: Int, seed: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let rc = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_OneComponent8, nil, &buffer)
        guard rc == kCVReturnSuccess, let pb = buffer else {
            throw KithDomainError(
                code: .subprocessFailed,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "CVPixelBufferCreate failed (rc=\(rc)).",
            )
        }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let stride = CVPixelBufferGetBytesPerRow(pb)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0 ..< height {
                let row = ptr.advanced(by: y * stride)
                for x in 0 ..< width {
                    row[x] = UInt8((x &+ y &+ Int(seed)) & 0xFF)
                }
            }
        }
        return pb
    }
}

@Suite("Phase 8 Step 41a — 6-KPI Offline Apple Silicon & Metal Performance Benchmark Suite", .serialized)
struct PerformanceBenchmarkTests {
    @Test
    func `KPI 1-3: Baseline phys_footprint, 3-tier governor/MLX cacheLimit reclaim, and real Metal GPU tensor round-trip`(
    ) async throws {
        let memSnap = try ProcessMemoryMetrics.captureCurrentProcess()
        let footprintMiB = Double(memSnap.physFootprintBytes) / (1024.0 * 1024.0)
        let residentMiB = Double(memSnap.residentBytes) / (1024.0 * 1024.0)
        #expect(memSnap.physFootprintBytes > 0 && memSnap.residentBytes > 0)
        #expect(memSnap.physFootprintBytes < 4 * 1024 * 1024 * 1024)
        print(
            "[KITH-BENCHMARK] KPI1_MEMORY phys_footprint_mib=\(BenchStats.fmt(footprintMiB)) "
                +
                "resident_mib=\(BenchStats.fmt(residentMiB)) tier=\(memSnap.hardwareTier.rawValue) arch=\(memSnap.architecture)",
        )

        let b16 = HardwareMemoryBudget.defaultBudget(for: .compact16GB)
        let b32 = HardwareMemoryBudget.defaultBudget(for: .balanced24To36GB)
        let b48 = HardwareMemoryBudget.defaultBudget(for: .abundant48GBPlus)
        #expect(b16.mfluxCacheLimitGB == 4 && b32.mfluxCacheLimitGB == 8 && b48.mfluxCacheLimitGB == 16)

        let governor = HardwareMemoryGovernor(probe: BenchFixedMemoryProbe(gigabytes: 16))
        await governor.registerReclaimHandler(id: "mlx-cache-limit") { _ in
            _ = KithAIModule.applyAndClearMLXCacheLimit(bytes: Int(b16.mlxGPUCacheLimitBytes))
        }
        await governor.registerReclaimHandler(id: "voice-asr") { _ in }
        await governor.registerReclaimHandler(id: "aux-lm") { _ in }

        let clock = ContinuousClock()
        var reclaimMs: [Double] = []
        for idx in 0 ..< 15 {
            let elapsed = await clock.measure {
                let report = await governor.reclaimAllModels(reason: "bench-\(idx)")
                #expect(report.succeededHandlerIDs.count == 3 && report.failedHandlerIDs.isEmpty)
            }
            reclaimMs.append(BenchStats.ms(elapsed))
        }
        let rP50 = BenchStats.percentile(reclaimMs, p: 0.50)
        let rP95 = BenchStats.percentile(reclaimMs, p: 0.95)
        #expect(rP95 < 500.0)
        print(
            "[KITH-BENCHMARK] KPI2_GOVERNOR_RECLAIM p50_ms=\(BenchStats.fmt(rP50)) p95_ms=\(BenchStats.fmt(rP95)) tiers_mflux_gb=4/8/16",
        )

        let metallibBytes = try #require(BenchStats.findDefaultMetallibSizeBytes())
        #expect(metallibBytes > 1_000_000)
        let warmup = KithAIModule.runMetalTensorProbe()
        #expect(warmup.gpuAvailable && warmup.values == [4.0, 6.0, 8.0, 10.0])

        var metalMs: [Double] = []
        for _ in 0 ..< 20 {
            let elapsed = clock.measure {
                let res = KithAIModule.runMetalTensorProbe()
                #expect(res.gpuAvailable && res.values == [4.0, 6.0, 8.0, 10.0])
            }
            metalMs.append(BenchStats.ms(elapsed))
        }
        let mP50 = BenchStats.percentile(metalMs, p: 0.50)
        let mP95 = BenchStats.percentile(metalMs, p: 0.95)
        #expect(mP95 < 250.0)
        print(
            "[KITH-BENCHMARK] KPI3_MLX_METAL metallib_bytes=\(metallibBytes) p50_ms=\(BenchStats.fmt(mP50)) p95_ms=\(BenchStats.fmt(mP95))",
        )
    }

    @Test
    func `KPI 4-5: 1,000-fact 4-channel hybrid retrieval, zero-network voice prefetch, and singing cover DSP hot paths`(
    ) async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer {
            do {
                if FileManager.default
                    .fileExists(atPath: rootDir.path) { try FileManager.default.removeItem(at: rootDir) }
            } catch { /* Best-effort temp cleanup. */ }
        }

        let paths = KithPaths(rootURL: rootDir)
        try paths.ensureCoreDirectories()
        let charID = "char-bench"
        let store = try await CharacterDatabaseStore.open(characterID: charID, paths: paths)
        defer { do { try store.close() } catch { /* Best-effort DB close. */ } }

        let localEmbedder = BenchLocalEmbedder64D()
        let vectorBackend = SQLiteVecVectorBackend()
        let spaceHash = try VectorSpaceFingerprint.make(
            endpoint: localEmbedder.endpoint,
            model: localEmbedder.modelName,
        )
        let fixedNow = Date(timeIntervalSince1970: 1_767_600_000)
        let baseEpoch = Int64(fixedNow.timeIntervalSince1970)
        let topics = [
            "手冲拿铁 coffee morning", "湖边骑行 cycling weekend", "洋甘菊茶 chamomile sleep",
            "古典吉他 guitar melody", "海边日落 sunset travel", "日语学习 study notes",
            "烘焙面包 sourdough kitchen", "雨夜阅读 reading novel", "露营星空 camping mountain",
            "猫咪零食 kitten play",
        ]

        try await store.write { db in
            for idx in 0 ..< topics.count {
                try db.execute(
                    sql: """
                    INSERT INTO memory_entities (id, character_id, canonical_name, entity_type, aliases_text, updated_at)
                    VALUES (?, ?, ?, 'topic', ?, ?)
                    """,
                    arguments: ["ent-\(idx)", charID, "topic_\(idx)", topics[idx], baseEpoch],
                )
            }
            for i in 0 ..< 1000 {
                let tIdx = i % topics.count
                let factID = "bench-fact-\(i)"
                let gist = "记录第\(i)条：主人喜欢\(topics[tIdx])，周末心情很放松"
                let seg = NLTokenizerSegmenter.segment(gist)
                let blob = try VectorEncoding.encodeFloat32LE(BenchLocalEmbedder64D.vector(for: gist), normalize: true)
                let ts = baseEpoch - Int64((i % 30) * 86400)
                try db.execute(
                    sql: """
                    INSERT INTO memory_facts (
                        id, character_id, layer, subject_kind, audience_scope, gist, public_summary,
                        segmented_text, source_message_id, valid_from, valid_until, importance,
                        evidence_days, embedding, embedding_space_hash, embedding_dim, updated_at
                    ) VALUES (?, ?, 'semantic', 'owner', 'private_owner', ?, NULL, ?, NULL, ?, NULL, 0.75, 2, ?, ?, 64, ?)
                    """,
                    arguments: [factID, charID, gist, seg, ts, blob, spaceHash, ts],
                )
                try db.execute(
                    sql: "INSERT INTO memory_facts_fts (fact_id, character_id, segmented_text) VALUES (?, ?, ?)",
                    arguments: [factID, charID, seg],
                )
                if i < 100 {
                    try db.execute(
                        sql: """
                        INSERT INTO memory_edges (
                            id, character_id, from_entity_id, to_entity_id, relation,
                            fact_id, source_message_id, audience_scope, weight
                        ) VALUES (?, ?, ?, ?, 'related', ?, NULL, 'private_owner', 1.0)
                        """,
                        arguments: ["edge-\(i)", charID, "ent-\(tIdx)", "ent-\((tIdx + 1) % topics.count)", factID],
                    )
                }
            }
        }

        let retriever = HybridRetriever(vectorBackend: vectorBackend, embeddingProvider: localEmbedder)
        let clock = ContinuousClock()
        var hybridMs: [Double] = []
        for q in 0 ..< 30 {
            let elapsed = try await clock.measure {
                let res = try await retriever.retrieve(
                    from: store,
                    query: RetrievalQuery(
                        characterID: charID,
                        queryText: "最近七天 \(topics[q % topics.count])",
                        now: fixedNow,
                        limit: 10,
                    ),
                )
                #expect(!res.facts.isEmpty)
            }
            hybridMs.append(BenchStats.ms(elapsed))
        }
        let hP50 = BenchStats.percentile(hybridMs, p: 0.50)
        let hP95 = BenchStats.percentile(hybridMs, p: 0.95)
        #expect(hP95 < 500.0)
        print(
            "[KITH-BENCHMARK] KPI4_HYBRID_RETRIEVAL_1000 facts=1000 dim=64 queries=30 p50_ms=\(BenchStats.fmt(hP50)) p95_ms=\(BenchStats.fmt(hP95))",
        )

        let prefetcher = VoicePrefetcher()
        _ = try await prefetcher.warmCache(characterID: charID, from: store)
        let remoteBlocked = BenchRemoteGuardEmbedder()
        var prefetchMs: [Double] = []
        for q in 0 ..< 20 {
            let elapsed = try await clock.measure {
                let res = try await prefetcher.prefetchForVoiceTurn(
                    characterID: charID,
                    queryText: topics[q % topics.count],
                    from: store,
                    vectorBackend: vectorBackend,
                    embeddingProvider: remoteBlocked,
                    now: fixedNow,
                )
                #expect(res.blockedRemoteProviders && !res.facts.isEmpty)
            }
            prefetchMs.append(BenchStats.ms(elapsed))
        }
        #expect(remoteBlocked.callCount() == 0)
        let pP50 = BenchStats.percentile(prefetchMs, p: 0.50)
        let pP95 = BenchStats.percentile(prefetchMs, p: 0.95)
        #expect(pP95 < 250.0)

        let sampleCount = 15 * 16000
        let lead = (0 ..< sampleCount).map { idx -> Float in
            let amp: Float = (idx >= 80000 && idx < 160_000) ? 0.65 : 0.15
            return amp * Float(sin(2.0 * Double.pi * 440.0 * Double(idx) / 16000.0))
        }
        let dereverb = lead.map { $0 * 0.95 }
        var chorusMs: [Double] = []
        var dereverbMs: [Double] = []
        for _ in 0 ..< 5 {
            chorusMs.append(BenchStats.ms(clock.measure {
                #expect(ChorusWindowLocator.detectChorusWindow(samples: lead, sampleRate: 16000, windowSeconds: 5.0)
                    .peakRMS > 0.1)
            }))
            dereverbMs.append(BenchStats.ms(clock.measure {
                #expect(DereverbFlatnessGuard.blend(leadVocals: lead, dereverbVocals: dereverb, frameSize: 256)
                    .blendedSamples.count == sampleCount)
            }))
        }
        let cP50 = BenchStats.percentile(chorusMs, p: 0.50)
        let dP50 = BenchStats.percentile(dereverbMs, p: 0.50)
        #expect(cP50 < 200.0 && dP50 < 1500.0)
        print(
            "[KITH-BENCHMARK] KPI5_VOICE_AND_DSP prefetch_p50_ms=\(BenchStats.fmt(pP50)) prefetch_p95_ms=\(BenchStats.fmt(pP95)) "
                + "chorus_p50_ms=\(BenchStats.fmt(cP50)) dereverb_p50_ms=\(BenchStats.fmt(dP50))",
        )
    }

    @Test
    func `KPI 6: Transparent avatar 256x256 EMA mask smoothing and 1,000-op overlay geometry policy latency`() throws {
        let maskA = try BenchStats.makeMaskBuffer(width: 256, height: 256, seed: 17)
        let maskB = try BenchStats.makeMaskBuffer(width: 256, height: 256, seed: 91)
        var smoother = AlphaMaskTemporalSmoother(smoothingFactor: 0.65)
        let clock = ContinuousClock()

        var emaMs: [Double] = []
        for frame in 0 ..< 30 {
            let input = (frame % 2 == 0) ? maskA : maskB
            let elapsed = try clock.measure {
                let out = try smoother.smoothPixelBuffer(input)
                #expect(CVPixelBufferGetWidth(out) == 256 && CVPixelBufferGetHeight(out) == 256)
            }
            emaMs.append(BenchStats.ms(elapsed))
        }
        let eP50 = BenchStats.percentile(emaMs, p: 0.50)
        let eP95 = BenchStats.percentile(emaMs, p: 0.95)
        #expect(eP95 < 300.0)

        let displays = [
            AvatarDisplayBounds(
                id: "primary",
                visibleFrame: AvatarRect(x: 0, y: 0, width: 1512, height: 982),
                isPrimary: true,
            ),
            AvatarDisplayBounds(
                id: "external",
                visibleFrame: AvatarRect(x: 1512, y: 0, width: 2560, height: 1440),
                isPrimary: false,
            ),
        ]
        let geoElapsed = clock.measure {
            for i in 0 ..< 1000 {
                let raw = AvatarRect(x: Double(i % 2000), y: Double((i * 7) % 1000), width: 220, height: 220)
                let snapped = AvatarOverlayGeometryPolicy.snapToEdges(frame: raw, within: displays[0].visibleFrame)
                let clamped = AvatarOverlayGeometryPolicy.clampToAvailableDisplays(
                    frame: snapped.frame,
                    displays: displays,
                )
                #expect(clamped.displayID != nil)
            }
        }
        let geoUsPerOp = BenchStats.ms(geoElapsed)
        #expect(geoUsPerOp < 500.0)
        print(
            "[KITH-BENCHMARK] KPI6_AVATAR_EMA_AND_GEO ema_256_p50_ms=\(BenchStats.fmt(eP50)) "
                + "ema_256_p95_ms=\(BenchStats.fmt(eP95)) geo_us_per_op=\(BenchStats.fmt(geoUsPerOp))",
        )
    }
}
