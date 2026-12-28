// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithAI
import KithContracts
import Testing

@Suite("BudgetGuard Persistent Circuit Breaker & OffPeakScheduler Suite")
struct BudgetAndOffPeakTests {
    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        return calendar.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    private func makeTempLedgerURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kith-budget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("budget-ledger.json", isDirectory: false)
    }

    private func removeTempDirectory(_ ledgerURL: URL) {
        let dir = ledgerURL.deletingLastPathComponent()
        do {
            try FileManager.default.removeItem(at: dir)
        } catch {
            // Test cleanup best-effort: temporary directory may already be removed.
            _ = error
        }
    }

    // MARK: - 1. Persistent Ledger, Cached + Off-Peak Pricing & Failed Reservation Release

    @Test
    func `Pricing accurately applies cache and off-peak discount, release restores reserve, and ledger persists with 0600`(
    ) async throws {
        let ledgerURL = try makeTempLedgerURL()
        defer { removeTempDirectory(ledgerURL) }

        // DeepSeek-like rate: $0.27/M uncached, $0.07/M cached, $1.10/M output, 50% off-peak.
        let rate = ModelPricingRate(
            inputPerMillionUSD: 0.27,
            cachedInputPerMillionUSD: 0.07,
            outputPerMillionUSD: 1.10,
            offPeakDiscountMultiplier: 0.5,
        )
        let usage = LLMTokenUsage(promptTokens: 1_000_000, cachedPromptTokens: 600_000, completionTokens: 200_000)
        // Peak: 400k*0.27 (108_000) + 600k*0.07 (42_000) + 200k*1.10 (220_000) = 370_000 microUSD ($0.3700)
        #expect(rate.calculateMicroUSD(usage: usage, isOffPeak: false) == 370_000)
        // Off-peak (0.5x): 185_000 microUSD ($0.1850)
        #expect(rate.calculateMicroUSD(usage: usage, isOffPeak: true) == 185_000)
        #expect(BudgetCurrency.formatUSD(185_000) == "0.1850")

        let now = utcDate(2026, 12, 28, 17, 0)
        let config = BudgetGuardConfig(dailyMainLimitUSD: 1.00, dailyEvolutionReserveUSD: 0.25)
        let guardActor = try BudgetGuard(config: config, ledgerFileURL: ledgerURL, now: now)

        // Reserve then release (simulating cancelled/failed call) -> zero leaked reserve.
        let canceledDecision = try await guardActor.reserve(module: .mainChat, estimatedMicroUSD: 400_000, now: now)
        guard case let .allowed(canceledReservation) = canceledDecision else {
            Issue.record("Expected initial reservation to be allowed.")
            return
        }
        #expect(await guardActor.snapshot(now: now).mainReservedMicroUSD == 400_000)
        await guardActor.release(reservation: canceledReservation, now: now)
        await guardActor.release(reservation: canceledReservation, now: now) // idempotent
        #expect(await guardActor.snapshot(now: now).mainReservedMicroUSD == 0)

        // Reserve then commit off-peak usage -> persisted with mode 0600.
        let activeDecision = try await guardActor.reserve(module: .mainChat, estimatedMicroUSD: 250_000, now: now)
        guard case let .allowed(activeReservation) = activeDecision else {
            Issue.record("Expected active reservation to be allowed.")
            return
        }
        let committed = try await guardActor.commit(
            reservation: activeReservation,
            usage: usage,
            modelID: "deepseek-chat",
            rate: rate,
            isOffPeak: true,
            now: now,
        )
        #expect(committed.mainSpentMicroUSD == 185_000)
        #expect(committed.mainReservedMicroUSD == 0)
        #expect(committed.moduleTotals[.mainChat]?.cachedPromptTokens == 600_000)
        #expect(committed.modelTotals["deepseek-chat"]?.spentMicroUSD == 185_000)

        let attrs = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        let posixPerms = try #require(attrs[.posixPermissions] as? Int)
        #expect((posixPerms & 0o777) == 0o600)

        // Restarting a fresh BudgetGuard from the same ledger file restores all totals identically.
        let reloaded = try BudgetGuard(config: config, ledgerFileURL: ledgerURL, now: now)
        let reloadedSnapshot = await reloaded.snapshot(now: now)
        #expect(reloadedSnapshot.mainSpentMicroUSD == 185_000)
        #expect(reloadedSnapshot.modelTotals["deepseek-chat"]?.completionTokens == 200_000)
    }

    // MARK: - 2. Daily Hard Circuit Breaker, Manual Unlock & Next-Day Rollover

    @Test
    func `Main pool trips hard on overflow, requires manual unlock keeping spent totals, and resets next day`(
    ) async throws {
        let ledgerURL = try makeTempLedgerURL()
        defer { removeTempDirectory(ledgerURL) }

        let day1 = utcDate(2026, 12, 28, 10, 0)
        let config = BudgetGuardConfig(dailyMainLimitUSD: 0.50, dailyEvolutionReserveUSD: 0.20)
        let guardActor = try BudgetGuard(config: config, ledgerFileURL: ledgerURL, now: day1)
        let flatRate = ModelPricingRate(
            inputPerMillionUSD: 1.0,
            cachedInputPerMillionUSD: 1.0,
            outputPerMillionUSD: 1.0,
        )

        // Spend $0.45 -> still under $0.50 limit.
        let r1 = try await guardActor.reserve(module: .mainChat, estimatedMicroUSD: 450_000, now: day1)
        guard case let .allowed(res1) = r1 else {
            Issue.record("Expected $0.45 reservation to succeed.")
            return
        }
        _ = try await guardActor.commit(
            reservation: res1,
            usage: LLMTokenUsage(promptTokens: 450_000, completionTokens: 0),
            modelID: "primary-model",
            rate: flatRate,
            isOffPeak: false,
            now: day1,
        )

        // Next $0.10 request exceeds $0.50 -> immediately trips and persists tripped state.
        let tripped = try await guardActor.reserve(module: .mainChat, estimatedMicroUSD: 100_000, now: day1)
        guard case let .tripped(requiresManualUnlock, spentUSD, limitUSD) = tripped else {
            Issue.record("Expected hard trip on main pool overflow, got \(tripped).")
            return
        }
        #expect(requiresManualUnlock == true)
        #expect(abs(spentUSD - 0.45) < 1e-6)
        #expect(abs(limitUSD - 0.50) < 1e-6)

        // Even a tiny $0.001 request stays blocked across restart until manually unlocked.
        let restarted = try BudgetGuard(config: config, ledgerFileURL: ledgerURL, now: day1)
        let stillTripped = try await restarted.reserve(module: .reminderSpeech, estimatedMicroUSD: 1000, now: day1)
        if case .tripped(requiresManualUnlock: true, _, _) = stillTripped {
            // Expected hard block.
        } else {
            Issue.record("Expected tripped state to persist across restarts.")
        }

        // Manual unlock with +$1.00 preserves already-spent $0.45 and raises limit to $1.50.
        let unlocked = try await restarted.unlockForToday(additionalLimitUSD: 1.0, now: day1)
        #expect(unlocked.isMainTripped == false)
        #expect(unlocked.unlockedAt == day1)
        #expect(unlocked.mainSpentMicroUSD == 450_000)
        #expect(unlocked.effectiveMainLimitMicroUSD == 1_500_000)

        let postUnlock = try await restarted.reserve(module: .mainChat, estimatedMicroUSD: 200_000, now: day1)
        if case let .allowed(res2) = postUnlock {
            await restarted.release(reservation: res2, now: day1)
        } else {
            Issue.record("Expected reservation to succeed after manual unlock.")
        }

        // Advance to next UTC midnight -> automatic rollover resets totals, limit, and trip state.
        let day2 = utcDate(2026, 12, 29, 0, 0)
        let rolled = await restarted.snapshot(now: day2)
        #expect(rolled.dayKey == "2026-12-29")
        #expect(rolled.mainSpentMicroUSD == 0)
        #expect(rolled.effectiveMainLimitMicroUSD == 500_000)
        #expect(rolled.isMainTripped == false)
        #expect(rolled.unlockedAt == nil)
    }

    // MARK: - 3. Isolated Persona Evolution Reserve Pool

    @Test
    func `Main circuit trip never starves evolution reserve and evolution exhaustion never trips main`() async throws {
        let now = utcDate(2026, 12, 28, 12, 0)
        let config = BudgetGuardConfig(dailyMainLimitUSD: 0.20, dailyEvolutionReserveUSD: 0.15)
        let guardActor = try BudgetGuard(config: config, ledgerFileURL: nil, now: now)
        let rate = ModelPricingRate(inputPerMillionUSD: 1.0, cachedInputPerMillionUSD: 1.0, outputPerMillionUSD: 1.0)

        // Trip main pool completely.
        let mainTrip = try await guardActor.reserve(module: .mainChat, estimatedMicroUSD: 250_000, now: now)
        if case .tripped = mainTrip {
            // Expected.
        } else {
            Issue.record("Expected main pool to trip.")
        }

        // Evolution reserve remains fully spendable despite main being tripped.
        #expect(await guardActor.canSpendEvolutionBudget(minimumEstimatedMicroUSD: 50000, now: now) == true)
        let evoDecision = try await guardActor.reserve(module: .personaEvolution, estimatedMicroUSD: 150_000, now: now)
        guard case let .allowed(evoRes) = evoDecision else {
            Issue.record("Expected persona evolution reserve to succeed while main is tripped.")
            return
        }
        let afterEvo = try await guardActor.commit(
            reservation: evoRes,
            usage: LLMTokenUsage(promptTokens: 150_000, completionTokens: 0),
            modelID: "evolution-model",
            rate: rate,
            isOffPeak: false,
            now: now,
        )
        #expect(afterEvo.evolutionSpentMicroUSD == 150_000)
        #expect(afterEvo.mainSpentMicroUSD == 0)
        #expect(await guardActor.canSpendEvolutionBudget(minimumEstimatedMicroUSD: 1, now: now) == false)

        // Fresh guard: exhausting evolution reserve must NEVER trip main pool.
        let freshGuard = try BudgetGuard(config: config, ledgerFileURL: nil, now: now)
        let evoOverflow = try await freshGuard.reserve(module: .personaEvolution, estimatedMicroUSD: 200_000, now: now)
        if case let .evolutionReserveExhausted(spentUSD, reserveUSD) = evoOverflow {
            #expect(spentUSD == 0 && abs(reserveUSD - 0.15) < 1e-6)
        } else {
            Issue.record("Expected evolutionReserveExhausted, got \(evoOverflow).")
        }
        let mainStillOpen = try await freshGuard.reserve(module: .mainChat, estimatedMicroUSD: 50000, now: now)
        if case .allowed = mainStillOpen {
            #expect(await freshGuard.snapshot(now: now).isMainTripped == false)
        } else {
            Issue.record("Expected main pool to remain untripped after evolution reserve exhaustion.")
        }
    }

    // MARK: - 4. DeepSeek Pure-UTC Off-Peak Window Boundaries

    @Test
    func `OffPeakScheduler enforces exact UTC 16:30 to 00:30 window and never defers interactive or urgent work`() {
        let t1629 = utcDate(2026, 12, 28, 16, 29)
        let t1630 = utcDate(2026, 12, 28, 16, 30)
        let t2359 = utcDate(2026, 12, 28, 23, 59)
        let t0029 = utcDate(2026, 12, 29, 0, 29)
        let t0030 = utcDate(2026, 12, 29, 0, 30)
        let tNext1630 = utcDate(2026, 12, 29, 16, 30)

        #expect(OffPeakScheduler.isOffPeak(at: t1629) == false)
        #expect(OffPeakScheduler.isOffPeak(at: t1630) == true)
        #expect(OffPeakScheduler.isOffPeak(at: t2359) == true)
        #expect(OffPeakScheduler.isOffPeak(at: t0029) == true)
        #expect(OffPeakScheduler.isOffPeak(at: t0030) == false)

        #expect(OffPeakScheduler.nextOffPeakWindowStart(after: t1629) == t1630)
        #expect(OffPeakScheduler.nextOffPeakWindowStart(after: t1630) == t1630)
        #expect(OffPeakScheduler.nextOffPeakWindowStart(after: t0030) == tNext1630)

        // Deferrable background defers during peak when preferOffPeak is true, runs immediately off-peak.
        #expect(OffPeakScheduler.evaluate(priority: .deferrableBackground, preferOffPeak: true, at: t1629)
            == .deferUntil(t1630))
        #expect(OffPeakScheduler.evaluate(priority: .deferrableBackground, preferOffPeak: true, at: t0030)
            == .deferUntil(tNext1630))
        #expect(OffPeakScheduler.evaluate(priority: .deferrableBackground, preferOffPeak: true, at: t2359)
            == .runNow(isOffPeak: true))
        #expect(OffPeakScheduler.evaluate(priority: .deferrableBackground, preferOffPeak: false, at: t1629)
            == .runNow(isOffPeak: false))

        // Interactive & urgent work NEVER defer during peak hours.
        #expect(OffPeakScheduler.evaluate(priority: .interactive, preferOffPeak: true, at: t1629)
            == .runNow(isOffPeak: false))
        #expect(OffPeakScheduler.evaluate(priority: .urgent, preferOffPeak: true, at: t0030)
            == .runNow(isOffPeak: false))
    }
}
