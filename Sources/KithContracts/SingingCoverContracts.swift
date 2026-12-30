// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import Foundation

/// Supported next-generation zero-shot singing voice conversion engines (strictly zero RVC, zero GPL Rubber Band).
public enum ZeroShotSVCEngineKind: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// `Soul-AILab/SoulX-Singer` (Apache-2.0) running in isolated `Python 3.12.16` `venv-svc`.
    case soulXSinger = "soulx_singer"
    /// `GiantAILab/YingMusic-SVC` (MIT) running in isolated `Python 3.12.16` `venv-svc`.
    case yingMusicSVC = "yingmusic_svc"
}

/// Character's dry acapella reference vocal slot with SHA-256 fingerprint for automatic cache invalidation.
public struct SingingCoverReferenceVoice: Sendable, Equatable, Codable {
    public let characterID: String
    public let dryVocalPath: String
    public let contentSHA256: String
    public let durationSeconds: Double

    public init(
        characterID: String,
        dryVocalPath: String,
        contentSHA256: String,
        durationSeconds: Double,
    ) {
        self.characterID = characterID
        self.dryVocalPath = dryVocalPath
        self.contentSHA256 = contentSHA256
        self.durationSeconds = (durationSeconds.isFinite && durationSeconds >= 0) ? durationSeconds : 0
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let characterID = try container.decode(String.self, forKey: .characterID)
        let dryVocalPath = try container.decode(String.self, forKey: .dryVocalPath)
        let contentSHA256 = try container.decode(String.self, forKey: .contentSHA256)
        let durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        self.init(
            characterID: characterID,
            dryVocalPath: dryVocalPath,
            contentSHA256: contentSHA256,
            durationSeconds: durationSeconds,
        )
    }
}

/// Zero-shot singing cover request accepting strictly user-provided local/IM audio (never third-party song scrapers).
public struct SingingCoverRequest: Sendable, Equatable, Codable {
    public static let minPitchShift = -12
    public static let maxPitchShift = 12

    public let requestID: String
    public let characterID: String
    public let sourceAudioPath: String
    public let referenceVoice: SingingCoverReferenceVoice
    public let preferredEngine: ZeroShotSVCEngineKind
    public let acapellaOnly: Bool
    public let pitchShiftSemitones: Int

    public init(
        requestID: String,
        characterID: String,
        sourceAudioPath: String,
        referenceVoice: SingingCoverReferenceVoice,
        preferredEngine: ZeroShotSVCEngineKind = .soulXSinger,
        acapellaOnly: Bool = false,
        pitchShiftSemitones: Int = 0,
    ) {
        self.requestID = requestID
        self.characterID = characterID
        self.sourceAudioPath = sourceAudioPath
        self.referenceVoice = referenceVoice
        self.preferredEngine = preferredEngine
        self.acapellaOnly = acapellaOnly
        self.pitchShiftSemitones = min(Self.maxPitchShift, max(Self.minPitchShift, pitchShiftSemitones))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let requestID = try container.decode(String.self, forKey: .requestID)
        let characterID = try container.decode(String.self, forKey: .characterID)
        let sourceAudioPath = try container.decode(String.self, forKey: .sourceAudioPath)
        let referenceVoice = try container.decode(SingingCoverReferenceVoice.self, forKey: .referenceVoice)
        let preferredEngine = try container.decodeIfPresent(ZeroShotSVCEngineKind.self, forKey: .preferredEngine)
            ?? .soulXSinger
        let acapellaOnly = try container.decodeIfPresent(Bool.self, forKey: .acapellaOnly) ?? false
        let pitchShiftSemitones = try container.decodeIfPresent(Int.self, forKey: .pitchShiftSemitones) ?? 0
        self.init(
            requestID: requestID,
            characterID: characterID,
            sourceAudioPath: sourceAudioPath,
            referenceVoice: referenceVoice,
            preferredEngine: preferredEngine,
            acapellaOnly: acapellaOnly,
            pitchShiftSemitones: pitchShiftSemitones,
        )
    }
}

/// Intermediate stem artifacts produced by dual-stage RoFormer separation inside isolated job subdirectories.
public struct StemSeparationArtifacts: Sendable, Equatable, Codable {
    public let leadVocalsURL: URL
    public let instrumentalURL: URL
    public let dereverbVocalsURL: URL?
    public let wasDereverbFallbackUsed: Bool

    public init(
        leadVocalsURL: URL,
        instrumentalURL: URL,
        dereverbVocalsURL: URL?,
        wasDereverbFallbackUsed: Bool,
    ) {
        self.leadVocalsURL = leadVocalsURL
        self.instrumentalURL = instrumentalURL
        self.dereverbVocalsURL = dereverbVocalsURL
        self.wasDereverbFallbackUsed = wasDereverbFallbackUsed
    }
}

/// Raw unmastered zero-shot cover outputs ready for Step 38b DSP mastering, with staging cleanup verification.
public struct ZeroShotCoverRawResult: Sendable, Equatable, Codable {
    public let convertedVocalsURL: URL
    public let instrumentalURL: URL
    public let engineUsed: ZeroShotSVCEngineKind
    public let referenceFeatureCacheHit: Bool
    public let referenceVoiceSHA256: String
    public let wasDereverbFallbackUsed: Bool
    public let wasStagingDirectoryCleaned: Bool

    public init(
        convertedVocalsURL: URL,
        instrumentalURL: URL,
        engineUsed: ZeroShotSVCEngineKind,
        referenceFeatureCacheHit: Bool,
        referenceVoiceSHA256: String,
        wasDereverbFallbackUsed: Bool,
        wasStagingDirectoryCleaned: Bool,
    ) {
        self.convertedVocalsURL = convertedVocalsURL
        self.instrumentalURL = instrumentalURL
        self.engineUsed = engineUsed
        self.referenceFeatureCacheHit = referenceFeatureCacheHit
        self.referenceVoiceSHA256 = referenceVoiceSHA256
        self.wasDereverbFallbackUsed = wasDereverbFallbackUsed
        self.wasStagingDirectoryCleaned = wasStagingDirectoryCleaned
    }
}
