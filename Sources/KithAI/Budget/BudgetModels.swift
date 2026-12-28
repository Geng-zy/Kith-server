// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation
import KithContracts

/// Fixed-point micro-USD (`1 USD = 1_000_000 microUSD`) helpers avoiding IEEE-754 cumulative drift.
public enum BudgetCurrency: Sendable {
    public static let microUSDPerUSD: Int64 = 1_000_000
    private static let maxSafeUSD: Double = 9_000_000_000.0

    public static func usdToMicroUSD(_ usd: Double) -> Int64 {
        guard usd.isFinite, usd > 0 else { return 0 }
        return Int64((min(usd, maxSafeUSD) * Double(microUSDPerUSD)).rounded())
    }

    public static func microUSDToUSD(_ microUSD: Int64) -> Double { Double(microUSD) / Double(microUSDPerUSD) }
    public static func formatUSD(_ microUSD: Int64) -> String { String(format: "%.4f", microUSDToUSD(microUSD)) }
}

/// Logical module bucket tracked independently in daily budget reports.
public enum BudgetModule: String, Sendable, Hashable, Codable, CaseIterable, CodingKeyRepresentable {
    case mainChat, memoryExtraction, compactionSummary, personaEvolution, reminderSpeech, vision

    /// Persona evolution draws exclusively from its isolated reserve pool.
    public var usesEvolutionReserve: Bool { self == .personaEvolution }
}

/// Per-million-token pricing table with Prompt Cache hit rate and optional off-peak discount.
public struct ModelPricingRate: Sendable, Equatable, Codable {
    public let inputPerMillionUSD: Double
    public let cachedInputPerMillionUSD: Double
    public let outputPerMillionUSD: Double
    public let offPeakDiscountMultiplier: Double

    public init(
        inputPerMillionUSD: Double, cachedInputPerMillionUSD: Double,
        outputPerMillionUSD: Double, offPeakDiscountMultiplier: Double = 1.0,
    ) {
        self.inputPerMillionUSD = max(0, inputPerMillionUSD)
        self.cachedInputPerMillionUSD = max(0, cachedInputPerMillionUSD)
        self.outputPerMillionUSD = max(0, outputPerMillionUSD)
        self.offPeakDiscountMultiplier = max(0, offPeakDiscountMultiplier)
    }

    /// Deterministically computes integer micro-USD cost (`1 token * rateUSDPerMillion == rate microUSD`).
    public func calculateMicroUSD(usage: LLMTokenUsage, isOffPeak: Bool) -> Int64 {
        let prompt = max(0, usage.promptTokens)
        let cached = min(prompt, max(0, usage.cachedPromptTokens))
        let uncached = prompt - cached
        let raw = Double(uncached) * inputPerMillionUSD
            + Double(cached) * cachedInputPerMillionUSD
            + Double(max(0, usage.completionTokens)) * outputPerMillionUSD
        let total = raw * (isOffPeak ? offPeakDiscountMultiplier : 1.0)
        guard total.isFinite, total > 0 else { return 0 }
        return Int64(total.rounded())
    }
}

/// Daily budget limits and timezone reset configuration for `BudgetGuard`.
public struct BudgetGuardConfig: Sendable, Equatable, Codable {
    public let dailyMainLimitUSD: Double
    public let dailyEvolutionReserveUSD: Double
    public let dayResetTimeZoneID: String
    public let warningThresholdRatio: Double

    public init(
        dailyMainLimitUSD: Double, dailyEvolutionReserveUSD: Double,
        dayResetTimeZoneID: String = "UTC", warningThresholdRatio: Double = 0.80,
    ) {
        self.dailyMainLimitUSD = max(0, dailyMainLimitUSD)
        self.dailyEvolutionReserveUSD = max(0, dailyEvolutionReserveUSD)
        self.dayResetTimeZoneID = dayResetTimeZoneID
        self.warningThresholdRatio = min(1.0, max(0.05, warningThresholdRatio))
    }

    public var dailyMainLimitMicroUSD: Int64 { BudgetCurrency.usdToMicroUSD(dailyMainLimitUSD) }
    public var dailyEvolutionReserveMicroUSD: Int64 { BudgetCurrency.usdToMicroUSD(dailyEvolutionReserveUSD) }
    public var resolvedTimeZone: TimeZone { TimeZone(identifier: dayResetTimeZoneID) ?? .gmt }
}

/// In-flight budget reservation token released on failure or settled on completion.
public struct BudgetReservation: Sendable, Equatable {
    public let reservationID: UUID
    public let dayKey: String
    public let module: BudgetModule
    public let reservedMicroUSD: Int64

    public init(reservationID: UUID = UUID(), dayKey: String, module: BudgetModule, reservedMicroUSD: Int64) {
        self.reservationID = reservationID
        self.dayKey = dayKey
        self.module = module
        self.reservedMicroUSD = max(0, reservedMicroUSD)
    }
}

/// Aggregated token usage and micro-USD expenditure for a module or model.
public struct BudgetUsageTotals: Sendable, Equatable, Codable {
    public let promptTokens: Int
    public let cachedPromptTokens: Int
    public let completionTokens: Int
    public let spentMicroUSD: Int64

    public init(
        promptTokens: Int = 0,
        cachedPromptTokens: Int = 0,
        completionTokens: Int = 0,
        spentMicroUSD: Int64 = 0,
    ) {
        self.promptTokens = promptTokens
        self.cachedPromptTokens = cachedPromptTokens
        self.completionTokens = completionTokens
        self.spentMicroUSD = spentMicroUSD
    }

    public var spentUSD: Double { BudgetCurrency.microUSDToUSD(spentMicroUSD) }
    public var formattedUSD: String { BudgetCurrency.formatUSD(spentMicroUSD) }
}

/// Point-in-time snapshot of daily budget usage, reservations, limits, and trip status.
public struct BudgetDailySnapshot: Sendable, Equatable, Codable {
    public let dayKey: String
    public let mainSpentMicroUSD: Int64
    public let mainReservedMicroUSD: Int64
    public let effectiveMainLimitMicroUSD: Int64
    public let evolutionSpentMicroUSD: Int64
    public let evolutionReservedMicroUSD: Int64
    public let evolutionReserveLimitMicroUSD: Int64
    public let isMainTripped: Bool
    public let unlockedAt: Date?
    public let moduleTotals: [BudgetModule: BudgetUsageTotals]
    public let modelTotals: [String: BudgetUsageTotals]
}

/// Result returned by `BudgetGuard.reserve(...)` gating outbound metered inference.
public enum BudgetAuthorizationDecision: Sendable, Equatable {
    case allowed(BudgetReservation)
    case tripped(requiresManualUnlock: Bool, spentUSD: Double, limitUSD: Double)
    case evolutionReserveExhausted(spentUSD: Double, reserveUSD: Double)
}
