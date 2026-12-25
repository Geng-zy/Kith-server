// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB
import NaturalLanguage

/// Ranked SQLite FTS5 match returned by `NLTokenizerSegmenter.searchFacts`.
public struct FTSFactMatch: Sendable, Equatable {
    public let factID: String
    /// SQLite FTS5 `bm25()` score (lower / more negative indicates stronger lexical relevance).
    public let bm25Score: Double

    public init(factID: String, bm25Score: Double) {
        self.factID = factID
        self.bm25Score = bm25Score
    }
}

/// Apple native `NaturalLanguage.NLTokenizer` CJK + multilingual word segmenter and injection-safe FTS5 query builder.
public enum NLTokenizerSegmenter: Sendable {
    /// Extracts normalized lowercase word tokens from mixed CJK/Latin text, omitting punctuation and control chars.
    public static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text

        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let rawToken = String(text[range])
            let cleaned = sanitizeToken(rawToken)
            if !cleaned.isEmpty {
                tokens.append(cleaned)
            }
            return true
        }
        return tokens
    }

    /// Produces a space-separated token stream suitable for storing in `memory_facts.segmented_text` and FTS5.
    public static func segment(_ text: String) -> String {
        tokenize(text).joined(separator: " ")
    }

    /// Builds a syntax-safe FTS5 MATCH expression by quoting every extracted token,
    /// neutralizing FTS5 operators (`AND`/`OR`/`NOT`/`NEAR`/`*`/`"`/`-`/`:`) in raw user input.
    /// Defaults to `OR` disjunction (`matchAll == false`) ranked by `bm25()` so natural conversational
    /// queries recall relevant facts; pass `matchAll: true` for strict `AND` conjunction.
    public static func buildSafeFTSQuery(from userQuery: String, matchAll: Bool = false) -> String? {
        let rawTokens = tokenize(userQuery)
        var seen = Set<String>()
        var quoted: [String] = []

        for token in rawTokens {
            guard !token.isEmpty, seen.insert(token).inserted else { continue }
            quoted.append("\"\(token)\"")
        }

        guard !quoted.isEmpty else { return nil }
        return quoted.joined(separator: matchAll ? " " : " OR ")
    }

    /// Indexes a fact row into `memory_facts_fts` using parameterized SQL.
    public static func indexFact(
        in db: Database,
        factID: String,
        characterID: String,
        rawText: String
    ) throws -> String {
        let segmented = segment(rawText)
        try db.execute(
            sql: "DELETE FROM memory_facts_fts WHERE fact_id = ? AND character_id = ?",
            arguments: [factID, characterID]
        )
        try db.execute(
            sql: "INSERT INTO memory_facts_fts (fact_id, character_id, segmented_text) VALUES (?, ?, ?)",
            arguments: [factID, characterID, segmented]
        )
        return segmented
    }

    /// Executes a parameterized FTS5 `bm25()` search strictly scoped to `characterID`.
    public static func searchFacts(
        in db: Database,
        characterID: String,
        userQuery: String,
        limit: Int = 20,
        matchAll: Bool = false
    ) throws -> [FTSFactMatch] {
        guard limit > 0, let matchExpr = buildSafeFTSQuery(from: userQuery, matchAll: matchAll) else {
            return []
        }

        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT fact_id, bm25(memory_facts_fts) AS score
                FROM memory_facts_fts
                WHERE memory_facts_fts MATCH ? AND character_id = ?
                ORDER BY score ASC
                LIMIT ?
                """,
            arguments: [matchExpr, characterID, limit]
        )

        return rows.compactMap { row in
            guard let factID: String = row["fact_id"],
                  let score: Double = row["score"]
            else {
                return nil
            }
            return FTSFactMatch(factID: factID, bm25Score: score)
        }
    }

    private static func sanitizeToken(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(lowered.unicodeScalars.count)
        for scalar in lowered.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
                continue
            }
            if scalar == "\"" || scalar == "*" || scalar == ":" || scalar == "^" {
                continue
            }
            if CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
            {
                continue
            }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }
}
