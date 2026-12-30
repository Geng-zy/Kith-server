// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore

/// Dual-layer privacy and secret detector preventing sensitive prompts from ever leaving the local device.
public enum MediaPrivacyClassifier: Sendable {
    private static let explicitPrivacyTokens: [String] = [
        "[private]",
        "[confidential]",
        "[secret]",
        "[隐私]",
        "[私密]",
        "-----begin ",
        "身份证号",
        "银行卡号",
        "病历号",
        "体检报告",
        "诊断证明",
        "护照号",
        "家庭住址",
        "medical record",
        "diagnosis report",
        "passport number",
        "social security",
        "home address",
    ]

    private static let emailRegex: NSRegularExpression = makeRegex(
        #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
    )

    private static let ssnRegex: NSRegularExpression = makeRegex(
        #"(?<![0-9])\d{3}-\d{2}-\d{4}(?![0-9])"#,
    )

    /// Returns `true` if `text` triggers `LogRedactor` credential/ID/card/phone scrubbing
    /// or contains explicit privacy markers, emails, SSNs, or personal medical/identity disclosures.
    public static func containsProtectedSensitiveContent(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }

        let normalized = normalizeForInspection(text)
        if LogRedactor.redact(text) != text || LogRedactor.redact(normalized) != normalized {
            return true
        }

        let lowered = normalized.lowercased()
        if explicitPrivacyTokens.contains(where: { lowered.contains($0) }) {
            return true
        }

        let nsRange = NSRange(normalized.startIndex ..< normalized.endIndex, in: normalized)
        if emailRegex.firstMatch(in: normalized, options: [], range: nsRange) != nil {
            return true
        }
        if ssnRegex.firstMatch(in: normalized, options: [], range: nsRange) != nil {
            return true
        }
        return false
    }

    private static func normalizeForInspection(_ text: String) -> String {
        let compat = text.precomposedStringWithCompatibilityMapping
        var cleaned = String()
        cleaned.reserveCapacity(compat.count)
        for scalar in compat.unicodeScalars {
            // Strip Unicode Format (Cf) zero-width characters to prevent obfuscation.
            if scalar.properties.generalCategory == .format {
                continue
            }
            cleaned.unicodeScalars.append(scalar)
        }
        return cleaned
    }

    private static func makeRegex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            preconditionFailure("Invalid static MediaPrivacyClassifier regex: \(pattern) (\(error))")
        }
    }
}

/// Deterministic three-track image router enforcing three-tier hardware memory budgets,
/// privacy-to-cloud hard blocks, multi-speaker group L2 gating, and dimension alignment.
public enum MediaRoutingEngine: Sendable {
    public static let blindVisionGuardNote =
        "Current chat model has no visual review capability for generated images; do not fabricate unseen visual details."

    /// Three-tier Apple Silicon `mflux` Metal cache limit (`≤16GB`: 4 GB, `24–36GB`: 8 GB, `≥48GB`: 16 GB).
    public static func mfluxCacheLimitGB(for tier: HardwareMemoryTier) -> Int {
        HardwareMemoryBudget.defaultBudget(for: tier).mfluxCacheLimitGB
    }

    /// Clamps dimension to `[minDimension, maxDimension]` and snaps to the nearest multiple of 32.
    public static func alignDimensionTo32(
        _ value: Int,
        minDimension: Int = 256,
        maxDimension: Int = 2048,
    ) -> Int {
        let safeMin = max(32, ((minDimension + 31) / 32) * 32)
        let safeMax = max(safeMin, (maxDimension / 32) * 32)
        let clamped = min(safeMax, max(safeMin, value))
        let rounded = ((clamped + 16) / 32) * 32
        return min(safeMax, max(safeMin, rounded))
    }

    /// Deterministically evaluates the routing decision for an image generation request.
    public static func decideRoute(
        request: ImageGenerationRequest,
        config: MediaRoutingPolicyConfig,
    ) -> MediaRouteOutcome {
        // 1. Multi-speaker group chat bursts must not auto-trigger metered L2 media generation.
        if request.isGroupChat, request.groupUniqueSpeakerCount > 1 {
            return .blocked(
                .groupMultiSpeakerRequiresL2Blocked,
                diagnosticDetail: "Blocked metered image generation in multi-speaker group batch (speakers=\(request.groupUniqueSpeakerCount)).",
            )
        }

        // 2. Hard privacy boundary: protected prompts must never leave the local machine.
        let isPrivate = request.containsProtectedPrivateContext
            || MediaPrivacyClassifier.containsProtectedSensitiveContent(request.prompt)
            || MediaPrivacyClassifier.containsProtectedSensitiveContent(request.negativePrompt ?? "")

        let candidates = buildCandidateOrder(preferred: request.preferredTrack, priority: config.trackPriority)
        let alignedW = alignDimensionTo32(request.width)
        let alignedH = alignDimensionTo32(request.height)
        let visionNote = request.hasVisionReviewCapability ? nil : blindVisionGuardNote

        if isPrivate {
            if config.isLocalMfluxInstalled, !config.externalStorageOffline {
                let reason: String? = (request.preferredTrack != nil && request.preferredTrack != .localMflux)
                    ? "privacy_restricted_to_local_mflux"
                    : nil
                return .routed(
                    makeLocalDecision(
                        request: request,
                        config: config,
                        alignedWidth: alignedW,
                        alignedHeight: alignedH,
                        visionNote: visionNote,
                        fallbackReason: reason,
                    ),
                )
            }
            let detail = config.externalStorageOffline
                ? "External model storage is offline; private prompt cannot fall back to cloud or Colab."
                : "Local mflux is not installed; private prompt cannot be sent to cloud or Colab."
            return .blocked(.privacyProtectedFromCloud, diagnosticDetail: detail)
        }

        // 3. Evaluate candidate tracks in deterministic priority order.
        var skippedReasons: [String] = []
        for track in candidates {
            switch track {
            case .localMflux:
                if config.isLocalMfluxInstalled, !config.externalStorageOffline {
                    return .routed(
                        makeLocalDecision(
                            request: request,
                            config: config,
                            alignedWidth: alignedW,
                            alignedHeight: alignedH,
                            visionNote: visionNote,
                            fallbackReason: skippedReasons.isEmpty ? nil : skippedReasons.joined(separator: "; "),
                        ),
                    )
                }
                if config.externalStorageOffline {
                    skippedReasons.append("local_mflux_skipped:external_storage_offline")
                } else {
                    skippedReasons.append("local_mflux_skipped:not_installed")
                }

            case .cloudAPI:
                if config.isCloudConfigured {
                    return .routed(
                        MediaRouteDecision(
                            selectedTrack: .cloudAPI,
                            localModelPreset: nil,
                            localMfluxCacheLimitGB: nil,
                            alignedWidth: alignedW,
                            alignedHeight: alignedH,
                            requiresLowRAMFlag: false,
                            shouldDegradeReferenceImageToTextOnly: false,
                            blindVisionHallucinationGuardNote: visionNote,
                            fallbackReason: skippedReasons.isEmpty ? nil : skippedReasons.joined(separator: "; "),
                        ),
                    )
                }
                skippedReasons.append("cloud_api_skipped:not_configured")

            case .googleColab:
                if config.isColabConfigured {
                    return .routed(
                        MediaRouteDecision(
                            selectedTrack: .googleColab,
                            localModelPreset: nil,
                            localMfluxCacheLimitGB: nil,
                            alignedWidth: alignedW,
                            alignedHeight: alignedH,
                            requiresLowRAMFlag: false,
                            shouldDegradeReferenceImageToTextOnly: false,
                            blindVisionHallucinationGuardNote: visionNote,
                            fallbackReason: skippedReasons.isEmpty ? nil : skippedReasons.joined(separator: "; "),
                        ),
                    )
                }
                skippedReasons.append("google_colab_skipped:not_configured")
            }
        }

        let summary = skippedReasons.isEmpty ? "No image generation track configured." : skippedReasons
            .joined(separator: "; ")
        return .blocked(.noAvailableTrack, diagnosticDetail: summary)
    }

    private static func buildCandidateOrder(
        preferred: ImageGenerationTrack?,
        priority: [ImageGenerationTrack],
    ) -> [ImageGenerationTrack] {
        var ordered: [ImageGenerationTrack] = []
        var seen: Set<ImageGenerationTrack> = []
        if let preferred, seen.insert(preferred).inserted {
            ordered.append(preferred)
        }
        for track in priority where seen.insert(track).inserted {
            ordered.append(track)
        }
        return ordered.isEmpty ? MediaRoutingPolicyConfig.defaultTrackPriority : ordered
    }

    private static func makeLocalDecision(
        request: ImageGenerationRequest,
        config: MediaRoutingPolicyConfig,
        alignedWidth: Int,
        alignedHeight: Int,
        visionNote: String?,
        fallbackReason: String?,
    ) -> MediaRouteDecision {
        let degradeRef = request.referenceImagePath != nil && !config.defaultLocalModel.supportsReferenceImageEdit
        return MediaRouteDecision(
            selectedTrack: .localMflux,
            localModelPreset: config.defaultLocalModel,
            localMfluxCacheLimitGB: mfluxCacheLimitGB(for: config.hardwareMemoryTier),
            alignedWidth: alignedWidth,
            alignedHeight: alignedHeight,
            requiresLowRAMFlag: true,
            shouldDegradeReferenceImageToTextOnly: degradeRef,
            blindVisionHallucinationGuardNote: visionNote,
            fallbackReason: fallbackReason,
        )
    }
}

/// Strictly serial FIFO local image generation queue with hard in-flight capacity (`1...4`)
/// and immediate cancellation eviction for queued waiters.
public actor SerialLocalMediaQueue {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    public let maxCapacity: Int
    private let onQueueDepthChanged: (@Sendable (Int) -> Void)?

    private var isExecuting = false
    private var waiters: [Waiter] = []
    private var pendingRegistrationIDs: Set<UUID> = []
    private var preCancelledIDs: Set<UUID> = []

    public init(
        maxCapacity: Int = MediaRoutingPolicyConfig.maxQueueDepth,
        onQueueDepthChanged: (@Sendable (Int) -> Void)? = nil,
    ) {
        self.maxCapacity = min(
            MediaRoutingPolicyConfig.maxQueueDepth,
            max(MediaRoutingPolicyConfig.minQueueDepth, maxCapacity),
        )
        self.onQueueDepthChanged = onQueueDepthChanged
    }

    /// Current total in-flight operations (`1` executing + queued waiters).
    public func currentInFlightCount() -> Int {
        (isExecuting ? 1 : 0) + waiters.count
    }

    /// Enqueues `operation` for strictly serial (`concurrency <= 1`) FIFO execution.
    /// Rejects immediately with `KithErrorCode.rateLimited` when `maxCapacity` is already reached.
    public func enqueue<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T,
    ) async throws -> T {
        try Task.checkCancellation()
        try await acquireSlot()
        defer { releaseSlot() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquireSlot() async throws {
        if !isExecuting {
            isExecuting = true
            notifyDepth()
            return
        }
        guard 1 + waiters.count < maxCapacity else {
            throw KithDomainError(
                code: .rateLimited,
                userFacingSummaryKey: "error.gentle.title",
                diagnosticDetail: "Local media generation queue is full (max=\(maxCapacity)).",
                isRetryable: true,
            )
        }

        let waiterID = UUID()
        pendingRegistrationIDs.insert(waiterID)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                pendingRegistrationIDs.remove(waiterID)
                if preCancelledIDs.remove(waiterID) != nil || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !isExecuting {
                    isExecuting = true
                    notifyDepth()
                    continuation.resume()
                    return
                }
                guard 1 + waiters.count < maxCapacity else {
                    continuation.resume(
                        throwing: KithDomainError(
                            code: .rateLimited,
                            userFacingSummaryKey: "error.gentle.title",
                            diagnosticDetail: "Local media generation queue is full (max=\(maxCapacity)).",
                            isRetryable: true,
                        ),
                    )
                    return
                }
                waiters.append(Waiter(id: waiterID, continuation: continuation))
                notifyDepth()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let removed = waiters.remove(at: idx)
            notifyDepth()
            removed.continuation.resume(throwing: CancellationError())
        } else if pendingRegistrationIDs.contains(id) {
            preCancelledIDs.insert(id)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            notifyDepth()
            next.continuation.resume()
        } else {
            isExecuting = false
            notifyDepth()
        }
    }

    private func notifyDepth() {
        onQueueDepthChanged?(currentInFlightCount())
    }
}
