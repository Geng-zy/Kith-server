// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Darwin
import Foundation
import KithContracts

/// Persistent daily budget guard enforcing hard circuit-breaking on main spend,
/// manual unlock semantics, and an isolated reserve pool for persona evolution.
public actor BudgetGuard {
    private struct PersistedLedgerState: Codable, Sendable {
        var dayKey: String
        var mainSpentMicroUSD, effectiveMainLimitMicroUSD, evolutionSpentMicroUSD: Int64
        var isMainTripped: Bool
        var unlockedAt: Date?
        var moduleTotals: [BudgetModule: BudgetUsageTotals]
        var modelTotals: [String: BudgetUsageTotals]
    }

    private let config: BudgetGuardConfig
    private let ledgerFileURL: URL?
    private var state: PersistedLedgerState
    private var activeReservations: [UUID: BudgetReservation] = [:]

    public init(config: BudgetGuardConfig, ledgerFileURL: URL? = nil, now: Date = Date()) throws {
        self.config = config
        self.ledgerFileURL = ledgerFileURL?.standardizedFileURL
        let todayKey = Self.dayKey(for: now, timeZone: config.resolvedTimeZone)

        if let url = self.ledgerFileURL, FileManager.default.fileExists(atPath: url.path) {
            let loaded = try Self.loadLedger(from: url)
            state = loaded.dayKey == todayKey ? loaded : Self.freshState(dayKey: todayKey, config: config)
            if loaded.dayKey != todayKey { try Self.persistLedger(state, to: url) }
        } else {
            state = Self.freshState(dayKey: todayKey, config: config)
        }
    }

    /// Returns the current daily snapshot, rolling over automatically if `now` entered a new day.
    public func snapshot(now: Date = Date())
        -> BudgetDailySnapshot { _ = rolloverIfNeeded(now: now); return makeSnapshot() }

    /// Reserves estimated spend before an outbound request. Main-pool overflow immediately trips
    /// the hard breaker and persists the tripped state; `.personaEvolution` uses its isolated pool.
    public func reserve(
        module: BudgetModule, estimatedMicroUSD: Int64, now: Date = Date(),
    ) throws -> BudgetAuthorizationDecision {
        let rolled = rolloverIfNeeded(now: now)
        let estimate = max(0, estimatedMicroUSD)

        if module.usesEvolutionReserve {
            let evoLimit = config.dailyEvolutionReserveMicroUSD
            let projected = satAdd(satAdd(state.evolutionSpentMicroUSD, reservedTotal(forEvolution: true)), estimate)
            guard projected <= evoLimit else {
                if rolled { try persistIfConfigured() }
                return .evolutionReserveExhausted(
                    spentUSD: BudgetCurrency.microUSDToUSD(state.evolutionSpentMicroUSD),
                    reserveUSD: BudgetCurrency.microUSDToUSD(evoLimit),
                )
            }
            return try recordReservation(module: module, estimate: estimate, rolled: rolled)
        }

        if state.isMainTripped { return trippedDecision() }
        let projected = satAdd(satAdd(state.mainSpentMicroUSD, reservedTotal(forEvolution: false)), estimate)
        if projected > state.effectiveMainLimitMicroUSD {
            state.isMainTripped = true
            try persistIfConfigured()
            return trippedDecision()
        }
        return try recordReservation(module: module, estimate: estimate, rolled: rolled)
    }

    /// Settles an active reservation with exact token usage, persists atomically, and trips main if exceeded.
    public func commit(
        reservation: BudgetReservation, usage: LLMTokenUsage, modelID: String,
        rate: ModelPricingRate, isOffPeak: Bool, now: Date = Date(),
    ) throws -> BudgetDailySnapshot {
        _ = rolloverIfNeeded(now: now)
        activeReservations.removeValue(forKey: reservation.reservationID)

        let actual = rate.calculateMicroUSD(usage: usage, isOffPeak: isOffPeak)
        let prompt = max(0, usage.promptTokens)
        let cached = min(prompt, max(0, usage.cachedPromptTokens))
        let completion = max(0, usage.completionTokens)
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelKey = trimmed.isEmpty ? "unknown" : trimmed

        state.moduleTotals[reservation.module] = addTotals(
            state.moduleTotals[reservation.module], prompt: prompt, cached: cached, completion: completion,
            spent: actual,
        )
        state.modelTotals[modelKey] = addTotals(
            state.modelTotals[modelKey], prompt: prompt, cached: cached, completion: completion, spent: actual,
        )

        if reservation.module.usesEvolutionReserve {
            state.evolutionSpentMicroUSD = satAdd(state.evolutionSpentMicroUSD, actual)
        } else {
            state.mainSpentMicroUSD = satAdd(state.mainSpentMicroUSD, actual)
            if state.mainSpentMicroUSD > state.effectiveMainLimitMicroUSD
                || (actual > 0 && state.mainSpentMicroUSD >= state.effectiveMainLimitMicroUSD) {
                state.isMainTripped = true
            }
        }
        try persistIfConfigured()
        return makeSnapshot()
    }

    /// Idempotently releases an in-flight reservation after a cancelled or failed request.
    public func release(reservation: BudgetReservation, now: Date = Date()) {
        _ = rolloverIfNeeded(now: now)
        activeReservations.removeValue(forKey: reservation.reservationID)
    }

    /// Explicitly unlocks today's tripped main breaker without resetting already-spent totals.
    public func unlockForToday(additionalLimitUSD: Double = 0, now: Date = Date()) throws -> BudgetDailySnapshot {
        _ = rolloverIfNeeded(now: now)
        state.isMainTripped = false
        state.unlockedAt = now
        let add = BudgetCurrency.usdToMicroUSD(additionalLimitUSD)
        if add > 0 { state.effectiveMainLimitMicroUSD = satAdd(state.effectiveMainLimitMicroUSD, add) }
        try persistIfConfigured()
        return makeSnapshot()
    }

    /// Non-throwing bridge query for `KithMemory.EvolutionBudgetChecker` (zero reverse dependency).
    public func canSpendEvolutionBudget(minimumEstimatedMicroUSD: Int64 = 1, now: Date = Date()) -> Bool {
        _ = rolloverIfNeeded(now: now)
        let projected = satAdd(
            satAdd(state.evolutionSpentMicroUSD, reservedTotal(forEvolution: true)),
            max(0, minimumEstimatedMicroUSD),
        )
        return projected <= config.dailyEvolutionReserveMicroUSD
    }

    // MARK: - Internal State & Atomic 0600 Persistence

    private func recordReservation(
        module: BudgetModule,
        estimate: Int64,
        rolled: Bool,
    ) throws -> BudgetAuthorizationDecision {
        let reservation = BudgetReservation(dayKey: state.dayKey, module: module, reservedMicroUSD: estimate)
        activeReservations[reservation.reservationID] = reservation
        if rolled { try persistIfConfigured() }
        return .allowed(reservation)
    }

    private func trippedDecision() -> BudgetAuthorizationDecision {
        .tripped(
            requiresManualUnlock: true,
            spentUSD: BudgetCurrency.microUSDToUSD(state.mainSpentMicroUSD),
            limitUSD: BudgetCurrency.microUSDToUSD(state.effectiveMainLimitMicroUSD),
        )
    }

    @discardableResult
    private func rolloverIfNeeded(now: Date) -> Bool {
        let todayKey = Self.dayKey(for: now, timeZone: config.resolvedTimeZone)
        guard state.dayKey != todayKey else { return false }
        state = Self.freshState(dayKey: todayKey, config: config)
        activeReservations.removeAll()
        return true
    }

    private func reservedTotal(forEvolution: Bool) -> Int64 {
        activeReservations.values.filter { $0.module.usesEvolutionReserve == forEvolution }.reduce(0) { satAdd(
            $0,
            $1.reservedMicroUSD,
        ) }
    }

    private func addTotals(
        _ prev: BudgetUsageTotals?,
        prompt: Int,
        cached: Int,
        completion: Int,
        spent: Int64,
    ) -> BudgetUsageTotals {
        let b = prev ?? BudgetUsageTotals()
        return BudgetUsageTotals(
            promptTokens: b.promptTokens + prompt,
            cachedPromptTokens: b.cachedPromptTokens + cached,
            completionTokens: b.completionTokens + completion,
            spentMicroUSD: satAdd(b.spentMicroUSD, spent),
        )
    }

    private func satAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int64.max : sum
    }

    private func makeSnapshot() -> BudgetDailySnapshot {
        BudgetDailySnapshot(
            dayKey: state.dayKey, mainSpentMicroUSD: state.mainSpentMicroUSD,
            mainReservedMicroUSD: reservedTotal(forEvolution: false),
            effectiveMainLimitMicroUSD: state.effectiveMainLimitMicroUSD,
            evolutionSpentMicroUSD: state.evolutionSpentMicroUSD,
            evolutionReservedMicroUSD: reservedTotal(forEvolution: true),
            evolutionReserveLimitMicroUSD: config.dailyEvolutionReserveMicroUSD,
            isMainTripped: state.isMainTripped, unlockedAt: state.unlockedAt, moduleTotals: state.moduleTotals,
            modelTotals: state.modelTotals,
        )
    }

    private func persistIfConfigured() throws { if let url = ledgerFileURL { try Self.persistLedger(state, to: url) } }

    private static func freshState(dayKey: String, config: BudgetGuardConfig) -> PersistedLedgerState {
        PersistedLedgerState(
            dayKey: dayKey, mainSpentMicroUSD: 0, effectiveMainLimitMicroUSD: config.dailyMainLimitMicroUSD,
            evolutionSpentMicroUSD: 0, isMainTripped: false, unlockedAt: nil, moduleTotals: [:], modelTotals: [:],
        )
    }

    private static func dayKey(for date: Date, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    private static func loadLedger(from url: URL) throws -> PersistedLedgerState {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ioError("Failed to read budget ledger.") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(PersistedLedgerState.self, from: data) } catch {
            throw ioError("Budget ledger JSON is corrupted or invalid.")
        }
    }

    private static func persistLedger(_ state: PersistedLedgerState, to dest: URL) throws {
        let dir = dest.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)

        let tmp = dir.appendingPathComponent(".budget.tmp.\(UUID().uuidString)", isDirectory: false)
        let fd = Darwin.open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw ioError("open temp ledger failed (errno=\(errno)).") }
        var renamed = false
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !renamed { _ = Darwin.unlink(tmp.path) }
        }
        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else { throw ioError("fchmod 0600 failed (errno=\(errno)).") }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n } else if n == -1, errno == EINTR { continue } else {
                    throw ioError("write ledger failed (errno=\(errno)).")
                }
            }
        }
        guard Darwin.fsync(fd) == 0 else { throw ioError("fsync ledger failed (errno=\(errno)).") }
        guard Darwin.close(fd) == 0 else { closed = true; throw ioError("close ledger failed (errno=\(errno)).") }
        closed = true
        guard Darwin.rename(tmp.path, dest.path) == 0 else { throw ioError("rename ledger failed (errno=\(errno)).") }
        renamed = true
    }

    private static func ioError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .storagePersistenceFailure,
            userFacingSummaryKey: "error.storage.persistence_failure",
            diagnosticDetail: detail,
        )
    }
}
