// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Four independent auxiliary background task slots that default to zero-cost on-device inference.
public enum AuxiliaryTaskSlot: String, Sendable, Hashable, Codable, CaseIterable, CodingKeyRepresentable {
    case memoryExtraction
    case compactionSummary
    case personaEvolution
    case reminderSpeech
}

/// Target engine assigned to an auxiliary task slot.
public enum AuxiliarySlotTarget: Sendable, Equatable, Codable {
    case localZeroCost
    case cloudOrCustom(providerID: String, modelID: String)
}

/// Per-slot auxiliary routing map; unconfigured slots unconditionally default to `.localZeroCost`.
public struct AuxiliaryModelRouting: Sendable, Equatable, Codable {
    public let overrides: [AuxiliaryTaskSlot: AuxiliarySlotTarget]

    public static let allLocalZeroCost = AuxiliaryModelRouting(overrides: [:])

    public init(overrides: [AuxiliaryTaskSlot: AuxiliarySlotTarget] = [:]) {
        var cleaned: [AuxiliaryTaskSlot: AuxiliarySlotTarget] = [:]
        for (slot, target) in overrides where target != .localZeroCost {
            cleaned[slot] = target
        }
        self.overrides = cleaned
    }

    /// Resolves the active target for `slot`, defaulting to `.localZeroCost`.
    public func target(for slot: AuxiliaryTaskSlot) -> AuxiliarySlotTarget {
        overrides[slot] ?? .localZeroCost
    }

    /// Returns a copy overriding `slot` with `target` (setting `.localZeroCost` clears the override).
    public func withOverride(_ target: AuxiliarySlotTarget, for slot: AuxiliaryTaskSlot) -> AuxiliaryModelRouting {
        var next = overrides
        if target == .localZeroCost {
            next.removeValue(forKey: slot)
        } else {
            next[slot] = target
        }
        return AuxiliaryModelRouting(overrides: next)
    }

    /// Returns a copy reverting `slot` back to `.localZeroCost`.
    public func clearingOverride(for slot: AuxiliaryTaskSlot) -> AuxiliaryModelRouting {
        var next = overrides
        next.removeValue(forKey: slot)
        return AuxiliaryModelRouting(overrides: next)
    }
}

/// Structured result produced by `AuxiliaryTaskDispatcher.dispatch(...)`.
public struct AuxiliaryDispatchResult: Sendable, Equatable {
    public let slot: AuxiliaryTaskSlot
    public let targetUsed: AuxiliarySlotTarget
    public let text: String
    public let localResult: LocalAuxiliaryResult?

    public init(
        slot: AuxiliaryTaskSlot,
        targetUsed: AuxiliarySlotTarget,
        text: String,
        localResult: LocalAuxiliaryResult? = nil,
    ) {
        self.slot = slot
        self.targetUsed = targetUsed
        self.text = text
        self.localResult = localResult
    }
}

/// Decoupled dispatcher routing `.localZeroCost` slots to `DualLocalAuxiliaryBrain`
/// and `.cloudOrCustom` slots to an injected remote executor closure.
public struct AuxiliaryTaskDispatcher: Sendable {
    public typealias RemoteExecutor = @Sendable (
        _ providerID: String,
        _ modelID: String,
        _ prompt: String,
        _ systemPrompt: String?,
        _ maxTokens: Int,
    ) async throws -> String

    public let localBrain: DualLocalAuxiliaryBrain
    public let remoteExecutor: RemoteExecutor

    public init(localBrain: DualLocalAuxiliaryBrain, remoteExecutor: @escaping RemoteExecutor) {
        self.localBrain = localBrain
        self.remoteExecutor = remoteExecutor
    }

    public func dispatch(
        slot: AuxiliaryTaskSlot,
        routing: AuxiliaryModelRouting,
        prompt: String,
        systemPrompt: String? = nil,
        maxTokens: Int = 512,
    ) async throws -> AuxiliaryDispatchResult {
        let target = routing.target(for: slot)
        switch target {
        case .localZeroCost:
            let local = try await localBrain.generate(
                prompt: prompt, systemPrompt: systemPrompt, maxTokens: maxTokens,
            )
            return AuxiliaryDispatchResult(
                slot: slot, targetUsed: .localZeroCost, text: local.text, localResult: local,
            )
        case let .cloudOrCustom(providerID, modelID):
            let text = try await remoteExecutor(providerID, modelID, prompt, systemPrompt, maxTokens)
            return AuxiliaryDispatchResult(
                slot: slot, targetUsed: target, text: text, localResult: nil,
            )
        }
    }
}
