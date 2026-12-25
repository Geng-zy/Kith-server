// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts

/// Identifies a remote API provider and endpoint URL for secret-binding checks.
public struct EndpointDescriptor: Sendable, Hashable, Codable {
    public let provider: String
    public let baseURL: String

    public init(provider: String, baseURL: String) {
        self.provider = provider
        self.baseURL = baseURL
    }

    /// Normalized provider identifier (trimmed and lowercased).
    public var normalizedProvider: String {
        provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Normalized base URL: lowercased scheme/host, folded default port (`:443` / `:80`), stripped trailing `/`.
    public var normalizedBaseURL: String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased()
        else {
            return Self.stripTrailingSlashes(trimmed.lowercased())
        }

        components.scheme = scheme
        components.host = host

        if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
            components.port = nil
        }

        components.path = Self.stripTrailingSlashes(components.path)

        guard let rebuilt = components.string else {
            return Self.stripTrailingSlashes(trimmed.lowercased())
        }
        return Self.stripTrailingSlashes(rebuilt)
    }

    /// Returns true if two descriptors point to the exact same normalized provider and base endpoint.
    public func isEquivalent(to other: EndpointDescriptor) -> Bool {
        normalizedProvider == other.normalizedProvider && normalizedBaseURL == other.normalizedBaseURL
    }

    private static func stripTrailingSlashes(_ value: String) -> String {
        var result = value
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

/// Outcome of applying a three-state `SecretPatchValue` alongside an endpoint configuration save.
public enum EndpointSecretPatchResult: Sendable, Equatable {
    case unchanged
    case updated
    case clearedExplicitly
    case clearedDueToEndpointChange
}

/// Enforces the critical security invariant: switching a provider or base URL without supplying a new secret
/// MUST delete the previously stored secret so old credentials are never sent to a different endpoint.
public struct EndpointBoundSecretManager: Sendable {
    private let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    public func applyPatch(
        secretKey: String,
        previous: EndpointDescriptor?,
        next: EndpointDescriptor,
        patch: SecretPatchValue,
    ) async throws -> EndpointSecretPatchResult {
        let endpointChanged = previous.map { !$0.isEquivalent(to: next) } ?? false

        switch patch {
        case let .set(newSecret):
            try await store.set(newSecret, forKey: secretKey)
            return .updated

        case .clear:
            try await store.remove(forKey: secretKey)
            return .clearedExplicitly

        case .unchanged:
            if endpointChanged {
                try await store.remove(forKey: secretKey)
                return .clearedDueToEndpointChange
            }
            return .unchanged
        }
    }
}
