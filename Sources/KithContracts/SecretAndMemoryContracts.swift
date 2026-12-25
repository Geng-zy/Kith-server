// SPDX-License-Identifier: LicenseRef-MITNC-1.0

/// Explicit three-state secret patch: absent key -> `.unchanged`, JSON `null` -> `.clear`, string -> `.set`.
public enum SecretPatchValue: Sendable, Equatable, Codable {
    case unchanged
    case set(String)
    case clear

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .clear
        } else {
            self = .set(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .unchanged:
            // Callers encoding optional patch objects should use `SecretPatchField` or `encodeSecretPatch`.
            try container.encodeNil()
        case .clear:
            try container.encodeNil()
        case .set(let value):
            try container.encode(value)
        }
    }
}

/// Property wrapper enabling synthesized Codable structs to distinguish absent key (.unchanged), null (.clear), and string (.set).
@propertyWrapper
public struct SecretPatchField: Sendable, Equatable, Codable {
    public var wrappedValue: SecretPatchValue

    public init(wrappedValue: SecretPatchValue = .unchanged) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        self.wrappedValue = try SecretPatchValue(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        try wrappedValue.encode(to: encoder)
    }
}

public extension KeyedDecodingContainer {
    func decode(_ type: SecretPatchField.Type, forKey key: Key) throws -> SecretPatchField {
        SecretPatchField(wrappedValue: try decodeSecretPatch(forKey: key))
    }

    func decodeSecretPatch(forKey key: Key) throws -> SecretPatchValue {
        guard contains(key) else {
            return .unchanged
        }
        if try decodeNil(forKey: key) {
            return .clear
        }
        return .set(try decode(String.self, forKey: key))
    }
}

public extension KeyedEncodingContainer {
    mutating func encode(_ value: SecretPatchField, forKey key: Key) throws {
        try encodeSecretPatch(value.wrappedValue, forKey: key)
    }

    mutating func encodeSecretPatch(_ value: SecretPatchValue, forKey key: Key) throws {
        switch value {
        case .unchanged:
            break
        case .clear:
            try encodeNil(forKey: key)
        case .set(let secret):
            try encode(secret, forKey: key)
        }
    }
}

/// Three-tier Apple Silicon unified memory classification (never hardcode a single 16GB global ceiling).
public enum HardwareMemoryTier: String, Sendable, Equatable, Codable, Comparable {
    case compact16GB
    case balanced24To36GB
    case abundant48GBPlus

    private var sortRank: Int {
        switch self {
        case .compact16GB: return 0
        case .balanced24To36GB: return 1
        case .abundant48GBPlus: return 2
        }
    }

    public static func < (lhs: HardwareMemoryTier, rhs: HardwareMemoryTier) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    public static func classify(physicalMemoryBytes: UInt64) -> HardwareMemoryTier {
        let gib: UInt64 = 1024 * 1024 * 1024
        if physicalMemoryBytes < 20 * gib {
            return .compact16GB
        } else if physicalMemoryBytes < 44 * gib {
            return .balanced24To36GB
        } else {
            return .abundant48GBPlus
        }
    }
}

/// Adaptive memory and concurrency budget derived from `HardwareMemoryTier`.
public struct HardwareMemoryBudget: Sendable, Equatable, Codable {
    public let tier: HardwareMemoryTier
    public let mlxGPUCacheLimitBytes: UInt64
    public let mfluxCacheLimitGB: Int
    public let allowConcurrentVoiceAndHelperLM: Bool
    public let maxConcurrentHeavySubprocesses: Int
    public let idleUnloadSeconds: Int

    public init(
        tier: HardwareMemoryTier,
        mlxGPUCacheLimitBytes: UInt64,
        mfluxCacheLimitGB: Int,
        allowConcurrentVoiceAndHelperLM: Bool,
        maxConcurrentHeavySubprocesses: Int,
        idleUnloadSeconds: Int
    ) {
        self.tier = tier
        self.mlxGPUCacheLimitBytes = mlxGPUCacheLimitBytes
        self.mfluxCacheLimitGB = mfluxCacheLimitGB
        self.allowConcurrentVoiceAndHelperLM = allowConcurrentVoiceAndHelperLM
        self.maxConcurrentHeavySubprocesses = maxConcurrentHeavySubprocesses
        self.idleUnloadSeconds = idleUnloadSeconds
    }

    public static func defaultBudget(for tier: HardwareMemoryTier) -> HardwareMemoryBudget {
        let gib: UInt64 = 1024 * 1024 * 1024
        switch tier {
        case .compact16GB:
            return HardwareMemoryBudget(
                tier: .compact16GB,
                mlxGPUCacheLimitBytes: 2 * gib,
                mfluxCacheLimitGB: 4,
                allowConcurrentVoiceAndHelperLM: false,
                maxConcurrentHeavySubprocesses: 1,
                idleUnloadSeconds: 180
            )
        case .balanced24To36GB:
            return HardwareMemoryBudget(
                tier: .balanced24To36GB,
                mlxGPUCacheLimitBytes: 6 * gib,
                mfluxCacheLimitGB: 8,
                allowConcurrentVoiceAndHelperLM: true,
                maxConcurrentHeavySubprocesses: 1,
                idleUnloadSeconds: 600
            )
        case .abundant48GBPlus:
            return HardwareMemoryBudget(
                tier: .abundant48GBPlus,
                mlxGPUCacheLimitBytes: 12 * gib,
                mfluxCacheLimitGB: 16,
                allowConcurrentVoiceAndHelperLM: true,
                maxConcurrentHeavySubprocesses: 2,
                idleUnloadSeconds: 1800
            )
        }
    }
}

public enum ModelFamily: String, Sendable, Hashable, Codable {
    case mlxLM = "mlx-lm"
    case mlxAudio = "mlx-audio"
    case mflux = "mflux"
    case svc = "svc"
    case matAnyone2 = "matanyone2"
}

public struct ModelAssetEntry: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let family: ModelFamily
    public let relativePath: String
    public let expectedBytes: Int64
    public let sha256: String?
    public let requiresLicenseConsent: Bool
    public let licenseSummary: String?

    public init(
        id: String,
        family: ModelFamily,
        relativePath: String,
        expectedBytes: Int64,
        sha256: String? = nil,
        requiresLicenseConsent: Bool = false,
        licenseSummary: String? = nil
    ) {
        self.id = id
        self.family = family
        self.relativePath = relativePath
        self.expectedBytes = expectedBytes
        self.sha256 = sha256
        self.requiresLicenseConsent = requiresLicenseConsent
        self.licenseSummary = licenseSummary
    }
}
