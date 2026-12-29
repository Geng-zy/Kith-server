// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation

/// 60-second 2-step cold-start onboarding stage.
public enum OnboardingStage: String, Sendable, Equatable, Codable {
    case step1QuickChat
    case step2OptionalSetup
    case restoringBackup
    case completed
}

/// Primary LLM provider choices exposed in Step 1 quick-chat onboarding.
public enum OnboardingModelProvider: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case deepseek
    case openaiCompatible
    case gemini
    case ollama

    public var id: String { rawValue }
    public var requiresAPIKey: Bool { self != .ollama }

    /// Clean product display name (never exposes raw camelCase identifiers in UI controls).
    public var displayName: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .openaiCompatible: "OpenAI"
        case .gemini: "Gemini"
        case .ollama: "Ollama"
        }
    }
}

/// Optional network/mirror preset selectable in Step 2.
public enum OnboardingMirrorPreset: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case official
    case chinaDefault
    case custom

    public var id: String { rawValue }

    public var titleKey: L10nKey {
        switch self {
        case .official: .onboardingMirrorOfficial
        case .chinaDefault: .onboardingMirrorChinaDefault
        case .custom: .onboardingMirrorCustom
        }
    }
}

/// macOS TCC permission kinds requested strictly on demand (never bulk-prompted at launch).
public enum OnboardingTCCPermission: String, CaseIterable, Sendable, Equatable, Identifiable {
    case microphone
    case screenRecording

    public var id: String { rawValue }
}

/// Authorization state of an individual macOS TCC permission.
public enum OnboardingPermissionStatus: String, Sendable, Equatable {
    case notRequested
    case granted
    case denied
}

/// Headless-testable ViewModel for the 60-second 2-step cold-start onboarding flow.
@Observable
@MainActor
public final class ColdStartOnboardingViewModel {
    public private(set) var stage: OnboardingStage = .step1QuickChat
    public private(set) var isDesktopChatUnlocked = false
    public var selectedProvider: OnboardingModelProvider = .deepseek
    public var apiKeyInput = ""
    public var customEndpointInput = ""

    public var selectedIMPlatform: ChannelBadgeKind = .telegram
    public var botAccountIDInput = ""
    public var ownerAccountIDInput = ""
    public var hasExistingIMConnection: Bool
    public var selectedMirrorPreset: OnboardingMirrorPreset = .official
    public private(set) var permissionStatuses: [OnboardingTCCPermission: OnboardingPermissionStatus]
    public private(set) var currentConfigRevision: UInt64
    public private(set) var lastErrorKey: L10nKey?
    public private(set) var lastErrorDetail: String?

    private let onRestoreFromBackup: @Sendable () async throws -> Bool
    private let onProbeProvider: @Sendable (OnboardingModelProvider, String, String?) async throws -> Bool
    private let onApplyHotConfig: @Sendable (RuntimeConfigPatch) async throws -> RuntimeConfigAppliedSnapshot
    private let onBindIMAccount: @Sendable (ChannelBadgeKind, String, String) async throws -> Void
    private let onRequestTCCPermission: @Sendable (OnboardingTCCPermission) async -> OnboardingPermissionStatus

    public init(
        hasExistingIMConnection: Bool = false,
        initialConfigRevision: UInt64 = 0,
        onRestoreFromBackup: @escaping @Sendable () async throws -> Bool = { true },
        onProbeProvider: @escaping @Sendable (OnboardingModelProvider, String, String?) async throws
            -> Bool = { _, _, _ in true },
        onApplyHotConfig: (@Sendable (RuntimeConfigPatch) async throws -> RuntimeConfigAppliedSnapshot)? = nil,
        onBindIMAccount: @escaping @Sendable (ChannelBadgeKind, String, String) async throws -> Void = { _, _, _ in },
        onRequestTCCPermission: @escaping @Sendable (OnboardingTCCPermission) async
            -> OnboardingPermissionStatus = { _ in
                .granted
            },
    ) {
        self.hasExistingIMConnection = hasExistingIMConnection
        currentConfigRevision = initialConfigRevision
        permissionStatuses = Dictionary(
            uniqueKeysWithValues: OnboardingTCCPermission.allCases.map { ($0, .notRequested) },
        )
        self.onRestoreFromBackup = onRestoreFromBackup
        self.onProbeProvider = onProbeProvider
        self.onApplyHotConfig = onApplyHotConfig ?? Self.defaultHotConfigApplier
        self.onBindIMAccount = onBindIMAccount
        self.onRequestTCCPermission = onRequestTCCPermission
    }

    /// Top-level shortcut restoring from an encrypted migration archive and skipping fresh setup.
    @discardableResult
    public func startRestoreFromBackup() async -> Bool {
        let previous = stage
        stage = .restoringBackup
        clearErrors()
        do {
            let restored = try await onRestoreFromBackup()
            if restored {
                isDesktopChatUnlocked = true
                stage = .completed
                return true
            }
            stage = previous
            return false
        } catch {
            stage = previous
            lastErrorKey = .errorGentleTitle
            lastErrorDetail = error.localizedDescription
            return false
        }
    }

    /// Step 1: probes connectivity and hot-applies explicit three-state `RuntimeConfigPatch` (`requiredRestart ==
    /// false`).
    @discardableResult
    public func completeStep1AndUnlockChat() async -> Bool {
        clearErrors()
        let trimmedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if selectedProvider.requiresAPIKey, trimmedKey.isEmpty {
            lastErrorKey = .onboardingStep1APIKeyRequired
            return false
        }
        let trimmedEndpoint = customEndpointInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointOrNil = trimmedEndpoint.isEmpty ? nil : trimmedEndpoint

        do {
            let reachable = try await onProbeProvider(selectedProvider, trimmedKey, endpointOrNil)
            guard reachable else {
                lastErrorKey = .errorGentleTitle
                return false
            }
            let secretPatch: SecretPatchState = trimmedKey.isEmpty ? .clear : .replace(trimmedKey)
            let credPatch = ProviderCredentialPatch(
                providerID: selectedProvider.rawValue,
                endpointURL: endpointOrNil,
                endpointDidChange: endpointOrNil != nil,
                secretPatch: secretPatch,
            )
            let patch = RuntimeConfigPatch(
                expectedRevision: currentConfigRevision,
                providerCredentialPatch: credPatch,
            )
            try patch.validate()
            let applied = try await onApplyHotConfig(patch)
            currentConfigRevision = applied.revision
            isDesktopChatUnlocked = true
            stage = .step2OptionalSetup
            return true
        } catch {
            lastErrorKey = .errorGentleTitle
            lastErrorDetail = error.localizedDescription
            return false
        }
    }

    /// Hard pre-check forbidding identical Bot and Owner IDs (case/whitespace normalized).
    public static func validateBotAndOwnerNotEqual(botID: String, ownerID: String) -> Bool {
        let normBot = botID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normOwner = ownerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normBot.isEmpty, !normOwner.isEmpty else { return false }
        return normBot != normOwner
    }

    @discardableResult
    public func bindIMInStep2() async -> Bool {
        clearErrors()
        guard Self.validateBotAndOwnerNotEqual(botID: botAccountIDInput, ownerID: ownerAccountIDInput) else {
            lastErrorKey = .onboardingBotEqualsOwnerError
            return false
        }
        let normBot = botAccountIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let normOwner = ownerAccountIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await onBindIMAccount(selectedIMPlatform, normBot, normOwner)
            hasExistingIMConnection = true
            return true
        } catch {
            lastErrorKey = .errorGentleTitle
            lastErrorDetail = error.localizedDescription
            return false
        }
    }

    /// Requests a single macOS TCC permission strictly when explicitly clicked by the user.
    @discardableResult
    public func requestPermission(_ permission: OnboardingTCCPermission) async -> OnboardingPermissionStatus {
        let status = await onRequestTCCPermission(permission)
        permissionStatuses[permission] = status
        return status
    }

    public func skipStep2AndFinish() {
        clearErrors()
        stage = .completed
    }

    private func clearErrors() {
        lastErrorKey = nil
        lastErrorDetail = nil
    }

    private nonisolated static func defaultHotConfigApplier(
        patch: RuntimeConfigPatch,
    ) async throws -> RuntimeConfigAppliedSnapshot {
        RuntimeConfigAppliedSnapshot(
            revision: patch.expectedRevision + 1,
            appliedAt: Date(),
            requiredRestart: false,
            changedFields: patch.changedFieldNames,
        )
    }
}
