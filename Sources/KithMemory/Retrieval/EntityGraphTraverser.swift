// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import GRDB

/// Ranked fact candidate discovered via 1–2 hop associative traversal over `memory_entities` / `memory_edges`.
public struct GraphFactMatch: Sendable, Equatable {
    public let factID: String
    public let hopDistance: Int
    public let score: Double
    public let viaEntityID: String

    public init(factID: String, hopDistance: Int, score: Double, viaEntityID: String) {
        self.factID = factID
        self.hopDistance = hopDistance
        self.score = score
        self.viaEntityID = viaEntityID
    }
}

/// Privacy-safe 1–2 hop entity graph traverser.
/// Enforces `audience_scope` filtering in SQL on BOTH `memory_edges` and `memory_facts` at EVERY hop,
/// and chunks token / entity lookups by 500 items to eliminate N+1 and oversized SQL parameter lists.
public enum EntityGraphTraverser: Sendable {
    public static let chunkSize = 500
    public static let hop1Decay = 1.0
    public static let hop2Decay = 0.5

    private struct TraversedEdge {
        let fromEntityID: String
        let toEntityID: String
        let factID: String
        let weight: Double
    }

    /// Performs bounded 1–2 hop bidirectional traversal from seed entities matching `tokens`.
    public static func traverse(
        in db: Database,
        characterID: String,
        tokens: [String],
        allowedScopes: [String],
        limit: Int = 20,
    ) throws -> [GraphFactMatch] {
        guard limit > 0, !characterID.isEmpty, !allowedScopes.isEmpty else { return [] }
        let normalizedTokens = uniqueNormalizedTokens(tokens)
        guard !normalizedTokens.isEmpty else { return [] }

        let scopesJSON = try encodeStringArrayJSON(allowedScopes)
        let seedEntityIDs = try resolveSeedEntityIDs(in: db, characterID: characterID, tokens: normalizedTokens)
        guard !seedEntityIDs.isEmpty else { return [] }

        var bestByFactID: [String: GraphFactMatch] = [:]
        var hop1Frontier = Set<String>()

        for edge in try fetchAuthorizedEdges(
            in: db,
            characterID: characterID,
            entityIDs: seedEntityIDs,
            scopesJSON: scopesJSON,
        ) {
            let fromIsSeed = seedEntityIDs.contains(edge.fromEntityID)
            let toIsSeed = seedEntityIDs.contains(edge.toEntityID)
            let via = fromIsSeed ? edge.fromEntityID : edge.toEntityID
            recordMatch(
                GraphFactMatch(
                    factID: edge.factID,
                    hopDistance: 1,
                    score: max(0.0, edge.weight) * hop1Decay,
                    viaEntityID: via,
                ),
                into: &bestByFactID,
            )
            if fromIsSeed, !seedEntityIDs.contains(edge.toEntityID) { hop1Frontier.insert(edge.toEntityID) }
            if toIsSeed, !seedEntityIDs.contains(edge.fromEntityID) { hop1Frontier.insert(edge.fromEntityID) }
        }

        // Hop 2: expand strictly from entities reached via authorized hop-1 edges, re-checking scope in SQL.
        if !hop1Frontier.isEmpty {
            for edge in try fetchAuthorizedEdges(
                in: db,
                characterID: characterID,
                entityIDs: hop1Frontier,
                scopesJSON: scopesJSON,
            ) {
                let via = hop1Frontier.contains(edge.fromEntityID) ? edge.fromEntityID : edge.toEntityID
                recordMatch(
                    GraphFactMatch(
                        factID: edge.factID,
                        hopDistance: 2,
                        score: max(0.0, edge.weight) * hop2Decay,
                        viaEntityID: via,
                    ),
                    into: &bestByFactID,
                )
            }
        }

        let sorted = bestByFactID.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.hopDistance != rhs.hopDistance { return lhs.hopDistance < rhs.hopDistance }
            return lhs.factID < rhs.factID
        }
        return Array(sorted.prefix(limit))
    }

    // MARK: - Chunked Parameterized Queries

    private static func resolveSeedEntityIDs(
        in db: Database,
        characterID: String,
        tokens: [String],
    ) throws -> Set<String> {
        var matched = Set<String>()
        let tokenSet = Set(tokens)

        for chunk in chunked(tokens, size: chunkSize) {
            let tokensJSON = try encodeStringArrayJSON(chunk)
            let ids = try String.fetchAll(
                db,
                sql: """
                SELECT id FROM memory_entities
                WHERE character_id = ?
                  AND LOWER(canonical_name) IN (SELECT value FROM json_each(?))
                """,
                arguments: [characterID, tokensJSON],
            )
            matched.formUnion(ids)
        }

        let aliasRows = try Row.fetchAll(
            db,
            sql: "SELECT id, aliases_text FROM memory_entities WHERE character_id = ? AND aliases_text != ''",
            arguments: [characterID],
        )
        let separators = CharacterSet(charactersIn: ",;|/ \t\n\r，、；")
        for row in aliasRows {
            guard let id: String = row["id"], let aliases: String = row["aliases_text"], !matched.contains(id) else {
                continue
            }
            if aliases.lowercased().components(separatedBy: separators).contains(where: { tokenSet.contains($0) }) {
                matched.insert(id)
            }
        }
        return matched
    }

    private static func fetchAuthorizedEdges(
        in db: Database, characterID: String, entityIDs: Set<String>, scopesJSON: String,
    ) throws -> [TraversedEdge] {
        var edges: [TraversedEdge] = []
        for chunk in chunked(entityIDs.sorted(), size: chunkSize) {
            let idsJSON = try encodeStringArrayJSON(chunk)
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT e.from_entity_id, e.to_entity_id, e.fact_id, e.weight
                FROM memory_edges e
                INNER JOIN memory_facts f ON f.id = e.fact_id
                WHERE e.character_id = ?
                  AND f.character_id = ?
                  AND e.audience_scope IN (SELECT value FROM json_each(?))
                  AND f.audience_scope IN (SELECT value FROM json_each(?))
                  AND (
                      e.from_entity_id IN (SELECT value FROM json_each(?))
                      OR e.to_entity_id IN (SELECT value FROM json_each(?))
                  )
                """,
                arguments: [characterID, characterID, scopesJSON, scopesJSON, idsJSON, idsJSON],
            )
            for row in rows {
                guard let fID: String = row["from_entity_id"], let tID: String = row["to_entity_id"],
                      let factID: String = row["fact_id"], let weight: Double = row["weight"]
                else { continue }
                edges.append(TraversedEdge(fromEntityID: fID, toEntityID: tID, factID: factID, weight: weight))
            }
        }
        return edges
    }

    private static func recordMatch(_ candidate: GraphFactMatch, into table: inout [String: GraphFactMatch]) {
        guard let existing = table[candidate.factID] else {
            table[candidate.factID] = candidate
            return
        }
        if candidate.score > existing
            .score || (candidate.score == existing.score && candidate.hopDistance < existing.hopDistance) {
            table[candidate.factID] = candidate
        }
    }

    private static func uniqueNormalizedTokens(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for token in raw {
            let clean = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty, seen.insert(clean).inserted { result.append(clean) }
        }
        return result
    }

    private static func chunked(_ items: [String], size: Int) -> [[String]] {
        guard !items.isEmpty, size > 0 else { return [] }
        var chunks: [[String]] = []
        var idx = 0
        while idx < items.count {
            let end = min(idx + size, items.count)
            chunks.append(Array(items[idx ..< end]))
            idx = end
        }
        return chunks
    }

    private static func encodeStringArrayJSON(_ values: [String]) throws -> String {
        let data = try JSONEncoder().encode(values)
        return String(bytes: data, encoding: .utf8) ?? "[]"
    }
}
