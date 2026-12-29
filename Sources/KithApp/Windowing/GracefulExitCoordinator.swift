// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts
import Observation
import SwiftUI

/// High-level lifecycle termination intent guarded by active-lease inspection.
public enum GracefulTerminationIntent: String, Sendable, Equatable {
    case quitApplication
    case restartDaemon

    public var confirmationTitleKey: L10nKey {
        switch self {
        case .quitApplication: .exitConfirmQuitTitle
        case .restartDaemon: .exitConfirmRestartTitle
        }
    }
}

/// User selection when active in-flight leases exist at quit or restart time.
public enum GracefulExitDecision: String, Sendable, Equatable {
    case waitForCompletionThenProceed
    case abortActiveAndProceed
    case cancel
}

/// Result returned by `GracefulExitCoordinator.requestTermination(_:)`.
public enum GracefulExitRequestOutcome: Sendable, Equatable {
    case proceededImmediately
    case awaitingConfirmation(ActiveLeaseSummary)
    case ignoredAlreadyInFlight
    case failed(String)
}

/// Observable state machine phase for single-flight termination confirmation.
public enum GracefulExitPhase: Sendable, Equatable {
    case idle
    case checkingLeases(GracefulTerminationIntent)
    case awaitingUserConfirmation(GracefulTerminationIntent, ActiveLeaseSummary)
    case executing(GracefulTerminationIntent, GracefulExitDecision)
    case completed(GracefulTerminationIntent)
    case failed(String)
}

/// Single-flight coordinator checking active `KithDaemon` leases before quitting or restarting.
@Observable
@MainActor
public final class GracefulExitCoordinator {
    public private(set) var phase: GracefulExitPhase = .idle

    private let fetchActiveLeases: @Sendable () async throws -> ActiveLeaseSummary
    private let waitForLeases: @Sendable (ActiveLeaseSummary) async throws -> Void
    private let abortInterruptibleLeases: @Sendable (ActiveLeaseSummary) async throws -> Void
    private let performTermination: @Sendable (GracefulTerminationIntent) async throws -> Void

    public init(
        fetchActiveLeases: @escaping @Sendable () async throws -> ActiveLeaseSummary,
        waitForLeases: @escaping @Sendable (ActiveLeaseSummary) async throws -> Void = { _ in },
        abortInterruptibleLeases: @escaping @Sendable (ActiveLeaseSummary) async throws -> Void = { _ in },
        performTermination: @escaping @Sendable (GracefulTerminationIntent) async throws -> Void,
    ) {
        self.fetchActiveLeases = fetchActiveLeases
        self.waitForLeases = waitForLeases
        self.abortInterruptibleLeases = abortInterruptibleLeases
        self.performTermination = performTermination
    }

    /// Requests quit or daemon restart with strict single-flight protection against double-clicks.
    @discardableResult
    public func requestTermination(_ intent: GracefulTerminationIntent) async -> GracefulExitRequestOutcome {
        guard phase == .idle else {
            return .ignoredAlreadyInFlight
        }
        phase = .checkingLeases(intent)
        do {
            let summary = try await fetchActiveLeases()
            if !summary.hasActiveLeases {
                phase = .executing(intent, .waitForCompletionThenProceed)
                try await performTermination(intent)
                phase = .completed(intent)
                return .proceededImmediately
            }
            phase = .awaitingUserConfirmation(intent, summary)
            return .awaitingConfirmation(summary)
        } catch {
            let message = error.localizedDescription
            phase = .failed(message)
            return .failed(message)
        }
    }

    /// Resolves a pending active-lease confirmation modal.
    @discardableResult
    public func confirm(_ decision: GracefulExitDecision) async -> Bool {
        guard case let .awaitingUserConfirmation(intent, summary) = phase else {
            return false
        }
        if decision == .cancel {
            phase = .idle
            return false
        }
        phase = .executing(intent, decision)
        do {
            switch decision {
            case .waitForCompletionThenProceed:
                try await waitForLeases(summary)
            case .abortActiveAndProceed:
                try await abortInterruptibleLeases(summary)
            case .cancel:
                break
            }
            try await performTermination(intent)
            phase = .completed(intent)
            return true
        } catch {
            phase = .failed(error.localizedDescription)
            return false
        }
    }

    public func resetAfterError() {
        if case .failed = phase {
            phase = .idle
        }
    }
}

/// Thin Liquid Glass confirmation dialog listing active in-flight leases before quit/restart.
public struct GracefulExitConfirmationView: View {
    private let coordinator: GracefulExitCoordinator
    private let intent: GracefulTerminationIntent
    private let summary: ActiveLeaseSummary
    private let palette: ResolvedThemePalette

    public init(
        coordinator: GracefulExitCoordinator,
        intent: GracefulTerminationIntent,
        summary: ActiveLeaseSummary,
        palette: ResolvedThemePalette,
    ) {
        self.coordinator = coordinator
        self.intent = intent
        self.summary = summary
        self.palette = palette
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text(intent.confirmationTitleKey))
                .font(.headline)
                .foregroundStyle(palette.primaryText.swiftUIColor)

            Text(L10n.text(.exitConfirmSubtitle))
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText.swiftUIColor)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(summary.items) { item in
                    HStack(spacing: 10) {
                        Image(systemName: Self.symbolName(for: item.kind))
                            .foregroundStyle(palette.accent.swiftUIColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.text(Self.labelKey(for: item.kind)))
                                .font(.callout.weight(.medium))
                                .foregroundStyle(palette.primaryText.swiftUIColor)
                            if !item.detail.isEmpty {
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText.swiftUIColor)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { _ = await coordinator.confirm(.cancel) }
                } label: {
                    Text(L10n.text(.commonCancel))
                }
                Spacer()
                Button {
                    Task { _ = await coordinator.confirm(.abortActiveAndProceed) }
                } label: {
                    Text(L10n.text(.exitActionAbortAndProceed))
                }
                Button {
                    Task { _ = await coordinator.confirm(.waitForCompletionThenProceed) }
                } label: {
                    Text(L10n.text(.exitActionWaitAndProceed))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 400)
        .kithGlassSurface(palette: palette, role: .popover, cornerRadius: 18)
    }

    static func labelKey(for kind: ActiveLeaseKind) -> L10nKey {
        switch kind {
        case .voiceCall: .leaseKindVoiceCall
        case .mediaSubprocess: .leaseKindMediaSubprocess
        case .imDelivery: .leaseKindIMDelivery
        case .backupOrMigration: .leaseKindBackupOrMigration
        }
    }

    static func symbolName(for kind: ActiveLeaseKind) -> String {
        switch kind {
        case .voiceCall: "waveform.circle.fill"
        case .mediaSubprocess: "sparkles.rectangle.stack"
        case .imDelivery: "paperplane.circle.fill"
        case .backupOrMigration: "lock.doc.fill"
        }
    }
}
