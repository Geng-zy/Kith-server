// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Platform-neutral node inside a merged-forward message tree.
public struct ForwardMessageNode: Sendable, Equatable, Codable {
    public let senderDisplayName: String
    public let timestamp: Date?
    public let text: String
    public let nestedNodes: [ForwardMessageNode]

    public init(
        senderDisplayName: String,
        timestamp: Date? = nil,
        text: String,
        nestedNodes: [ForwardMessageNode] = [],
    ) {
        self.senderDisplayName = senderDisplayName
        self.timestamp = timestamp
        self.text = text
        self.nestedNodes = nestedNodes
    }
}

/// Bounded flattened summary of a merged-forward message tree.
public struct FlattenedForwardSummary: Sendable, Equatable {
    public let renderedText: String
    public let includedNodeCount: Int
    public let maxDepthReached: Int
    public let wasTruncated: Bool

    public init(renderedText: String, includedNodeCount: Int, maxDepthReached: Int, wasTruncated: Bool) {
        self.renderedText = renderedText
        self.includedNodeCount = includedNodeCount
        self.maxDepthReached = maxDepthReached
        self.wasTruncated = wasTruncated
    }
}

/// Bounded recursive flattener for merged-forward messages preventing stack overflow
/// and context explosion across all IM adapters.
public enum ForwardMessageFlattener: Sendable {
    private static let truncationNotice = "……（其余转发记录因深度或条数上限已省略）"

    public static func flatten(
        _ nodes: [ForwardMessageNode],
        maxDepth: Int = 4,
        maxNodes: Int = 50,
        timeZone: TimeZone = .gmt,
    ) -> FlattenedForwardSummary {
        let depthLimit = max(1, maxDepth)
        let nodeLimit = max(1, maxNodes)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var lines: [String] = []
        var included = 0
        var deepest = 0
        var truncated = false

        func visit(_ list: [ForwardMessageNode], depth: Int) {
            guard depth <= depthLimit else {
                if !list.isEmpty { truncated = true }
                return
            }
            let indent = String(repeating: "  ", count: depth - 1)
            for node in list {
                guard included < nodeLimit else {
                    truncated = true
                    return
                }
                included += 1
                deepest = max(deepest, depth)

                let sender = node.senderDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let safeSender = sender.isEmpty ? "匿名" : sender
                let body = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let timePrefix: String
                if let ts = node.timestamp {
                    let c = calendar.dateComponents([.hour, .minute], from: ts)
                    timePrefix = String(format: "%02d:%02d ", c.hour ?? 0, c.minute ?? 0)
                } else {
                    timePrefix = ""
                }
                lines.append("\(indent)[\(timePrefix)\(safeSender)] \(body)")

                if !node.nestedNodes.isEmpty {
                    if depth >= depthLimit {
                        truncated = true
                    } else {
                        visit(node.nestedNodes, depth: depth + 1)
                    }
                }
            }
        }

        visit(nodes, depth: 1)
        if truncated {
            lines.append(truncationNotice)
        }
        return FlattenedForwardSummary(
            renderedText: lines.joined(separator: "\n"),
            includedNodeCount: included,
            maxDepthReached: deepest,
            wasTruncated: truncated,
        )
    }
}
