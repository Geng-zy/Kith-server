// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import KithCore
import MLX
import MLXLLM
import MLXLMCommon

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Supported on-device zero-cost auxiliary text inference backends.
public enum LocalAuxiliaryBackendKind: String, Sendable, Equatable, Codable {
    case appleFoundationModels
    case mlxSwiftLM
}

/// Availability status reported by a local inference backend prior to dispatch.
public enum LocalBackendAvailability: Sendable, Equatable {
    case available
    case unavailable(reason: String)
}

/// Structured output returned by `DualLocalAuxiliaryBrain.generate(...)`.
public struct LocalAuxiliaryResult: Sendable, Equatable {
    public let text: String
    public let backendUsed: LocalAuxiliaryBackendKind
    public let didFallback: Bool
    public let fallbackReason: String?

    public init(text: String, backendUsed: LocalAuxiliaryBackendKind, didFallback: Bool, fallbackReason: String?) {
        self.text = text
        self.backendUsed = backendUsed
        self.didFallback = didFallback
        self.fallbackReason = fallbackReason
    }
}

/// Pure `Sendable` abstraction for on-device text inference backends.
public protocol LocalTextInferenceBackend: Sendable {
    var backendKind: LocalAuxiliaryBackendKind { get }
    func checkAvailability() async -> LocalBackendAvailability
    func generate(prompt: String, systemPrompt: String?, maxTokens: Int) async throws -> String
    func unloadWeights(reason: String) async
}

/// Priority-1 zero-extra-VRAM backend powered by Apple FoundationModels on macOS 26+.
/// Compiles and degrades gracefully under `.macOS(.v15)` package deployment targets.
public struct AppleFoundationModelsBackend: LocalTextInferenceBackend {
    public let backendKind: LocalAuxiliaryBackendKind = .appleFoundationModels

    public init() {}

    public func checkAvailability() async -> LocalBackendAvailability {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                switch SystemLanguageModel.default.availability {
                case .available:
                    return .available
                case let .unavailable(reason):
                    return .unavailable(reason: String(describing: reason))
                }
            }
        #endif
        return .unavailable(reason: "foundation_models_unavailable")
    }

    public func generate(prompt: String, systemPrompt: String?, maxTokens: Int) async throws -> String {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                guard case .available = SystemLanguageModel.default.availability else {
                    throw KithDomainError(
                        code: .providerUnavailable,
                        userFacingSummaryKey: "ai.error.local_brain_unavailable",
                        diagnosticDetail: "Apple FoundationModels is unavailable on this host.",
                    )
                }
                let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: systemPrompt)
                let options = GenerationOptions(maximumResponseTokens: max(1, maxTokens))
                let response = try await session.respond(to: prompt, options: options)
                return response.content
            }
        #endif
        throw KithDomainError(
            code: .providerUnavailable,
            userFacingSummaryKey: "ai.error.local_brain_unavailable",
            diagnosticDetail: "Apple FoundationModels requires macOS 26.0 or newer.",
        )
    }

    public func unloadWeights(reason _: String) async {
        // System-managed FoundationModels holds zero app-owned weight buffers.
    }
}

/// Priority-2 pure-Swift `mlx-swift-lm` fallback backend governed by `HardwareMemoryGovernor`.
public actor MLXLocalAuxiliaryBackend: LocalTextInferenceBackend {
    public nonisolated let backendKind: LocalAuxiliaryBackendKind = .mlxSwiftLM

    private let modelDirectoryURL: URL?
    private let containerLoader: (@Sendable (URL) async throws -> ModelContainer)?
    private let memoryGovernor: HardwareMemoryGovernor?
    private var loadedContainer: ModelContainer?
    private var lastUnloadReason: String?

    public init(
        modelDirectoryURL: URL? = nil,
        tokenizerLoader: (any TokenizerLoader)? = nil,
        containerLoader: (@Sendable (URL) async throws -> ModelContainer)? = nil,
        memoryGovernor: HardwareMemoryGovernor? = nil,
    ) {
        self.modelDirectoryURL = modelDirectoryURL?.standardizedFileURL
        self.memoryGovernor = memoryGovernor
        if let containerLoader {
            self.containerLoader = containerLoader
        } else if let tokenizerLoader {
            self.containerLoader = { dir in
                try await LLMModelFactory.shared.loadContainer(from: dir, using: tokenizerLoader)
            }
        } else {
            self.containerLoader = nil
        }
    }

    public func checkAvailability() async -> LocalBackendAvailability {
        guard let dir = modelDirectoryURL, containerLoader != nil else {
            return .unavailable(reason: "mlx_model_not_configured")
        }
        guard FileManager.default.fileExists(atPath: dir.path) else {
            return .unavailable(reason: "mlx_model_directory_missing")
        }
        return .available
    }

    public func generate(prompt: String, systemPrompt: String?, maxTokens: Int) async throws -> String {
        guard let dir = modelDirectoryURL, let loader = containerLoader,
              FileManager.default.fileExists(atPath: dir.path)
        else {
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "ai.error.local_brain_unavailable",
                diagnosticDetail: "MLX local auxiliary model directory or loader is unavailable.",
            )
        }

        let work: @Sendable () async throws -> String = {
            let container = try await self.loadOrReuseContainer(at: dir, loader: loader)
            return try await Self.runChatSession(
                container: container, prompt: prompt, systemPrompt: systemPrompt, maxTokens: maxTokens,
            )
        }

        if let governor = memoryGovernor {
            return try await governor.withHeavyComputeSlot(taskID: "mlx-local-auxiliary", operation: work)
        }
        return try await work()
    }

    public func unloadWeights(reason: String) async {
        loadedContainer = nil
        lastUnloadReason = reason
        MLX.Memory.clearCache()
    }

    public func diagnosticLastUnloadReason() -> String? {
        lastUnloadReason
    }

    private func loadOrReuseContainer(
        at dir: URL,
        loader: @Sendable (URL) async throws -> ModelContainer,
    ) async throws -> ModelContainer {
        if let existing = loadedContainer { return existing }
        let loaded = try await loader(dir)
        loadedContainer = loaded
        return loaded
    }

    private static func runChatSession(
        container: ModelContainer,
        prompt: String,
        systemPrompt: String?,
        maxTokens: Int,
    ) async throws -> String {
        let params = GenerateParameters(maxTokens: max(1, maxTokens))
        let session = ChatSession(container, instructions: systemPrompt, generateParameters: params)
        return try await session.respond(to: prompt)
    }
}

/// Dual-insurance zero-cost on-device auxiliary brain: tries Apple FoundationModels first,
/// transparently falls back to `mlx-swift-lm`, and unloads weights on memory pressure.
public actor DualLocalAuxiliaryBrain {
    private let primaryBackend: any LocalTextInferenceBackend
    private let fallbackBackend: any LocalTextInferenceBackend
    private var memoryGovernor: HardwareMemoryGovernor?
    private let reclaimHandlerID: String

    public init(
        primaryBackend: any LocalTextInferenceBackend = AppleFoundationModelsBackend(),
        fallbackBackend: any LocalTextInferenceBackend = MLXLocalAuxiliaryBackend(),
        memoryGovernor: HardwareMemoryGovernor? = nil,
        reclaimHandlerID: String = "kith.ai.dual_local_auxiliary_brain",
    ) {
        self.primaryBackend = primaryBackend
        self.fallbackBackend = fallbackBackend
        self.memoryGovernor = memoryGovernor
        self.reclaimHandlerID = reclaimHandlerID
    }

    /// Registers a memory-pressure eviction callback on `governor` that unloads local weights immediately.
    public func attachMemoryReclaim(to governor: HardwareMemoryGovernor) async {
        memoryGovernor = governor
        await governor.registerReclaimHandler(id: reclaimHandlerID) { [weak self] reason in
            await self?.unloadAll(reason: reason)
        }
    }

    /// Explicitly evicts cached weights from both local backends.
    public func unloadAll(reason: String) async {
        await primaryBackend.unloadWeights(reason: reason)
        await fallbackBackend.unloadWeights(reason: reason)
    }

    /// Generates text using the primary on-device backend, falling back seamlessly on unavailability
    /// or non-cancellation runtime failures.
    public func generate(
        prompt: String,
        systemPrompt: String? = nil,
        maxTokens: Int = 512,
    ) async throws -> LocalAuxiliaryResult {
        if Task.isCancelled { throw CancellationError() }

        let fallbackReason: String
        switch await primaryBackend.checkAvailability() {
        case .available:
            do {
                let text = try await primaryBackend.generate(
                    prompt: prompt, systemPrompt: systemPrompt, maxTokens: maxTokens,
                )
                return LocalAuxiliaryResult(
                    text: text, backendUsed: primaryBackend.backendKind, didFallback: false, fallbackReason: nil,
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                fallbackReason = "primary_failed:\(error.localizedDescription)"
            }
        case let .unavailable(reason):
            fallbackReason = "primary_unavailable:\(reason)"
        }

        if Task.isCancelled { throw CancellationError() }

        switch await fallbackBackend.checkAvailability() {
        case .available:
            do {
                let text = try await fallbackBackend.generate(
                    prompt: prompt, systemPrompt: systemPrompt, maxTokens: maxTokens,
                )
                return LocalAuxiliaryResult(
                    text: text, backendUsed: fallbackBackend.backendKind,
                    didFallback: true, fallbackReason: fallbackReason,
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw KithDomainError(
                    code: .providerUnavailable,
                    userFacingSummaryKey: "ai.error.local_brain_unavailable",
                    diagnosticDetail: "Local auxiliary fallback failed (\(fallbackReason); \(error.localizedDescription)).",
                )
            }
        case let .unavailable(reason):
            throw KithDomainError(
                code: .providerUnavailable,
                userFacingSummaryKey: "ai.error.local_brain_unavailable",
                diagnosticDetail: "All local auxiliary backends unavailable (\(fallbackReason); fallback:\(reason)).",
            )
        }
    }
}
