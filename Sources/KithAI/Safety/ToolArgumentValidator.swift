// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import CoreFoundation
import Darwin
import Foundation
import KithContracts
import KithCore

/// Strongly typed parameter constraint used by `ToolArgumentValidator`.
public enum ToolParameterKind: Sendable, Equatable, Codable {
    case string(maxLength: Int)
    case integer(min: Int, max: Int)
    case boolean
    case enumValues([String])
    case url(allowLoopback: Bool)
    case relativePath
}

/// Declarative schema for a single tool parameter.
public struct ToolParameterSchema: Sendable, Equatable, Codable {
    public let name: String
    public let kind: ToolParameterKind
    public let isRequired: Bool
    public let description: String

    public init(name: String, kind: ToolParameterKind, isRequired: Bool = true, description: String = "") {
        self.name = name
        self.kind = kind
        self.isRequired = isRequired
        self.description = description
    }
}

/// Validated, strongly typed parameter value passed to `ToolExecutable.execute(...)`.
public enum ToolValidatedValue: Sendable, Equatable, Codable {
    case string(String)
    case integer(Int)
    case boolean(Bool)
    case url(URL)
    case relativePath(String)
}

/// Strict JSON-schema argument validator enforcing type safety (distinguishing JSON Bool vs Int),
/// unknown-key rejection, control-character blocking, path traversal defense, and SSRF URL checks.
public enum ToolArgumentValidator: Sendable {
    /// Parses and validates `argumentsJSON` against `schemas`, throwing typed `KithDomainError` on any violation.
    public static func validate(
        argumentsJSON: String,
        schemas: [ToolParameterSchema],
        rejectUnknownKeys: Bool = true,
    ) throws -> [String: ToolValidatedValue] {
        let rawObject = try parseJSONObject(argumentsJSON)
        var schemaMap: [String: ToolParameterSchema] = [:]
        for schema in schemas { schemaMap[schema.name] = schema }

        if rejectUnknownKeys {
            for key in rawObject.keys where schemaMap[key] == nil {
                throw formatError("Unknown argument key '\(key)' is not permitted by tool schema.")
            }
        }

        var validated: [String: ToolValidatedValue] = [:]
        for schema in schemas {
            guard let rawValue = rawObject[schema.name], !(rawValue is NSNull) else {
                if schema.isRequired {
                    throw formatError("Missing required tool argument '\(schema.name)'.")
                }
                continue
            }
            validated[schema.name] = try validateValue(rawValue, schema: schema)
        }
        return validated
    }

    /// Produces a sorted-key canonical JSON string for deterministic repeat-loop detection.
    public static func canonicalizeJSON(_ argumentsJSON: String) -> String {
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "{}" }
        do {
            let obj = try JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [])
            guard JSONSerialization.isValidJSONObject(obj) else { return trimmed }
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
            return String(bytes: data, encoding: .utf8) ?? trimmed
        } catch {
            return trimmed
        }
    }

    // MARK: - Private Validation Helpers

    private static func parseJSONObject(_ raw: String) throws -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        let decoded: Any
        do {
            decoded = try JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [])
        } catch {
            throw formatError("Tool arguments must be a valid JSON object.")
        }
        guard let dict = decoded as? [String: Any] else {
            throw formatError("Tool arguments top-level JSON value must be an object.")
        }
        return dict
    }

    private static func validateValue(_ raw: Any, schema: ToolParameterSchema) throws -> ToolValidatedValue {
        switch schema.kind {
        case let .string(maxLength):
            guard let str = raw as? String else { throw formatError("Argument '\(schema.name)' must be a string.") }
            guard !containsForbiddenControl(str, allowNewlineAndTab: true) else {
                throw formatError("Argument '\(schema.name)' contains forbidden control characters.")
            }
            guard str.count <= max(0, maxLength) else {
                throw formatError("Argument '\(schema.name)' exceeds maxLength \(maxLength).")
            }
            return .string(str)

        case let .integer(minVal, maxVal):
            guard let num = raw as? NSNumber,
                  CFGetTypeID(num) != CFBooleanGetTypeID(),
                  !CFNumberIsFloatType(num)
            else {
                throw formatError("Argument '\(schema.name)' must be an integer.")
            }
            let intVal = num.intValue
            guard (minVal ... maxVal).contains(intVal) else {
                throw formatError("Argument '\(schema.name)' must be within \(minVal)...\(maxVal).")
            }
            return .integer(intVal)

        case .boolean:
            guard let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
                throw formatError("Argument '\(schema.name)' must be a boolean.")
            }
            return .boolean(num.boolValue)

        case let .enumValues(allowed):
            guard let str = raw as? String, !containsForbiddenControl(str, allowNewlineAndTab: false) else {
                throw formatError("Argument '\(schema.name)' must be a valid enum string.")
            }
            guard allowed.contains(str) else {
                throw formatError("Argument '\(schema.name)' value '\(str)' is not in allowed enum set.")
            }
            return .string(str)

        case let .url(allowLoopback):
            guard let str = raw as? String, !containsForbiddenControl(str, allowNewlineAndTab: false),
                  let url = URL(string: str)
            else {
                throw formatError("Argument '\(schema.name)' must be a valid URL string.")
            }
            try validateURLSafety(url, allowLoopback: allowLoopback)
            return .url(url)

        case .relativePath:
            guard let str = raw as? String
            else { throw formatError("Argument '\(schema.name)' must be a path string.") }
            try validateSafeRelativePath(str, name: schema.name)
            return .relativePath(str)
        }
    }

    private static func validateURLSafety(_ url: URL, allowLoopback: Bool) throws {
        do {
            let host = try SSRFGuard.validateURLSyntax(url)
            if isIPLiteral(host), !SSRFGuard.isAllowedIPAddress(host) {
                throw KithDomainError(
                    code: .securitySSRFBlocked, userFacingSummaryKey: "error.security.ssrf_blocked",
                    diagnosticDetail: "Direct IP '\(host)' is blocked by SSRF policy.",
                )
            }
        } catch {
            if allowLoopback {
                try LLMProviderSupport.validateLoopbackOnlyURL(url)
                return
            }
            throw error
        }
    }

    private static func validateSafeRelativePath(_ path: String, name: String) throws {
        guard !path.isEmpty,
              !containsForbiddenControl(path, allowNewlineAndTab: false),
              !path.hasPrefix("/"), !path.contains("\\")
        else {
            throw traversalError("Argument '\(name)' violates relative path safety boundaries.")
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains("..") {
            throw traversalError("Argument '\(name)' contains forbidden '..' traversal segment.")
        }
    }

    private static func containsForbiddenControl(_ text: String, allowNewlineAndTab: Bool) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            if allowNewlineAndTab, v == 0x09 || v == 0x0A { return false }
            return v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F)
        }
    }

    private static func isIPLiteral(_ host: String) -> Bool {
        var cleaned = host
        if cleaned.hasPrefix("["), cleaned.hasSuffix("]") { cleaned = String(cleaned.dropFirst().dropLast()) }
        var v4 = in_addr()
        if Darwin.inet_pton(AF_INET, cleaned, &v4) == 1 { return true }
        var v6 = in6_addr()
        return Darwin.inet_pton(AF_INET6, cleaned, &v6) == 1
    }

    private static func formatError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .invalidContractFormat, userFacingSummaryKey: "ai.error.invalid_tool_arguments",
            diagnosticDetail: detail,
        )
    }

    private static func traversalError(_ detail: String) -> KithDomainError {
        KithDomainError(
            code: .securityPathTraversal, userFacingSummaryKey: "error.security.path_traversal",
            diagnosticDetail: detail,
        )
    }
}
