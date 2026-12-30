// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Five strictly isolated on-demand Python `uv` sub-environments (zero RVC, zero GPL static links).
public enum UVSubVenvKind: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case mflux
    case audioSeparator = "audio_separator"
    case zeroShotSVC = "zero_shot_svc"
    case colab
    case matAnyone2 = "mat_anyone_2"

    /// Canonical sub-directory name under `<KITH_ROOT>/runtime/uv/venvs/`.
    public var directoryName: String {
        switch self {
        case .mflux: "venv-mflux"
        case .audioSeparator: "venv-sep"
        case .zeroShotSVC: "venv-svc"
        case .colab: "venv-colab"
        case .matAnyone2: "venv-matanyone2"
        }
    }
}

/// Immutable specification for an isolated `uv` sub-venv, including exact Python version, license, and pinned packages.
public struct UVSubVenvSpec: Sendable, Equatable, Codable {
    public let kind: UVSubVenvKind
    public let directoryName: String
    public let pythonVersion: String
    public let estimatedDownloadBytes: Int64
    public let licenseName: String
    public let licenseURL: String
    public let requiresNonCommercialConsent: Bool
    public let pinnedPackages: [String]

    public init(
        kind: UVSubVenvKind,
        directoryName: String,
        pythonVersion: String,
        estimatedDownloadBytes: Int64,
        licenseName: String,
        licenseURL: String,
        requiresNonCommercialConsent: Bool,
        pinnedPackages: [String],
    ) {
        self.kind = kind
        self.directoryName = directoryName
        self.pythonVersion = pythonVersion
        self.estimatedDownloadBytes = max(0, estimatedDownloadBytes)
        self.licenseName = licenseName
        self.licenseURL = licenseURL
        self.requiresNonCommercialConsent = requiresNonCommercialConsent
        self.pinnedPackages = pinnedPackages
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(UVSubVenvKind.self, forKey: .kind)
        let directoryName = try container.decode(String.self, forKey: .directoryName)
        let pythonVersion = try container.decode(String.self, forKey: .pythonVersion)
        let estimatedDownloadBytes = try container.decode(Int64.self, forKey: .estimatedDownloadBytes)
        let licenseName = try container.decode(String.self, forKey: .licenseName)
        let licenseURL = try container.decode(String.self, forKey: .licenseURL)
        let requiresNonCommercialConsent = try container.decode(Bool.self, forKey: .requiresNonCommercialConsent)
        let pinnedPackages = try container.decode([String].self, forKey: .pinnedPackages)
        self.init(
            kind: kind,
            directoryName: directoryName,
            pythonVersion: pythonVersion,
            estimatedDownloadBytes: estimatedDownloadBytes,
            licenseName: licenseName,
            licenseURL: licenseURL,
            requiresNonCommercialConsent: requiresNonCommercialConsent,
            pinnedPackages: pinnedPackages,
        )
    }

    /// Returns the official v1.0 stable-release catalog baseline for the requested isolated sub-venv.
    public static func catalogSpec(for kind: UVSubVenvKind) -> UVSubVenvSpec {
        switch kind {
        case .mflux:
            UVSubVenvSpec(
                kind: .mflux,
                directoryName: kind.directoryName,
                pythonVersion: "3.14.11",
                estimatedDownloadBytes: 1_800_000_000,
                licenseName: "MIT",
                licenseURL: "https://github.com/filipstrand/mflux/blob/main/LICENSE",
                requiresNonCommercialConsent: false,
                pinnedPackages: ["mflux==0.25.0"],
            )
        case .audioSeparator:
            UVSubVenvSpec(
                kind: .audioSeparator,
                directoryName: kind.directoryName,
                pythonVersion: "3.14.11",
                estimatedDownloadBytes: 1_200_000_000,
                licenseName: "MIT",
                licenseURL: "https://github.com/nomadkaraoke/python-audio-separator/blob/main/LICENSE",
                requiresNonCommercialConsent: false,
                pinnedPackages: ["audio-separator==0.49.2"],
            )
        case .zeroShotSVC:
            UVSubVenvSpec(
                kind: .zeroShotSVC,
                directoryName: kind.directoryName,
                pythonVersion: "3.12.16",
                estimatedDownloadBytes: 2_600_000_000,
                licenseName: "Apache-2.0 / MIT",
                licenseURL: "https://github.com/Soul-AILab/SoulX-Singer/blob/main/LICENSE",
                requiresNonCommercialConsent: false,
                pinnedPackages: ["soulx-singer==1.0.0", "yingmusic-svc==1.0.0"],
            )
        case .colab:
            UVSubVenvSpec(
                kind: .colab,
                directoryName: kind.directoryName,
                pythonVersion: "3.14.11",
                estimatedDownloadBytes: 250_000_000,
                licenseName: "Apache-2.0",
                licenseURL: "https://github.com/googlecolab/colab-cli/blob/main/LICENSE",
                requiresNonCommercialConsent: false,
                pinnedPackages: ["google-colab-cli==0.8.1"],
            )
        case .matAnyone2:
            UVSubVenvSpec(
                kind: .matAnyone2,
                directoryName: kind.directoryName,
                pythonVersion: "3.12.16",
                estimatedDownloadBytes: 1_600_000_000,
                licenseName: "S-Lab License 1.0",
                licenseURL: "https://github.com/pq-yang/MatAnyone2/blob/main/LICENSE",
                requiresNonCommercialConsent: true,
                pinnedPackages: ["matanyone2==1.0.0"],
            )
        }
    }
}

/// Lifecycle state of an isolated `uv` sub-venv on disk.
public enum UVEnvironmentStatus: String, Sendable, Equatable, Codable {
    case notInstalled = "not_installed"
    case installing
    case ready
    case corrupted
    case offlineUnavailable = "offline_unavailable"
}

/// Read-only inspection snapshot for a single `uv` sub-venv, tagged with a monotonic `scanEpoch`.
public struct UVSubVenvSnapshot: Sendable, Equatable, Codable, Identifiable {
    public var id: String { kind.rawValue }

    public let kind: UVSubVenvKind
    public let status: UVEnvironmentStatus
    public let venvPath: String
    public let pythonExecutablePath: String
    public let diskUsageBytes: Int64
    public let scanEpoch: UInt64

    public init(
        kind: UVSubVenvKind,
        status: UVEnvironmentStatus,
        venvPath: String,
        pythonExecutablePath: String,
        diskUsageBytes: Int64,
        scanEpoch: UInt64,
    ) {
        self.kind = kind
        self.status = status
        self.venvPath = venvPath
        self.pythonExecutablePath = pythonExecutablePath
        self.diskUsageBytes = max(0, diskUsageBytes)
        self.scanEpoch = scanEpoch
    }
}

/// Persisted user consent proof for on-demand heavy downloads and non-commercial upstream licenses (e.g., S-Lab 1.0).
public struct MultimodalConsentRecord: Sendable, Equatable, Codable {
    public let kind: UVSubVenvKind
    public let licenseName: String
    public let licenseURL: String
    public let acceptedAt: Date
    public let estimatedDownloadBytes: Int64

    public init(
        kind: UVSubVenvKind,
        licenseName: String,
        licenseURL: String,
        acceptedAt: Date,
        estimatedDownloadBytes: Int64,
    ) {
        self.kind = kind
        self.licenseName = licenseName
        self.licenseURL = licenseURL
        self.acceptedAt = acceptedAt
        self.estimatedDownloadBytes = max(0, estimatedDownloadBytes)
    }
}
