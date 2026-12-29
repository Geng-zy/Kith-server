// swift-tools-version: 6.3
// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import PackageDescription

let package = Package(
    name: "KithServer",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "KithContracts", targets: ["KithContracts"]),
        .library(name: "KithCore", targets: ["KithCore"]),
        .library(name: "KithMemory", targets: ["KithMemory"]),
        .library(name: "KithAI", targets: ["KithAI"]),
        .library(name: "KithChannels", targets: ["KithChannels"]),
        .executable(name: "KithDaemon", targets: ["KithDaemon"]),
        .executable(name: "KithApp", targets: ["KithApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.33.1"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm.git", exact: "3.33.0"),
        .package(url: "https://github.com/Neywa-Labs/mlx-audio-swift.git", exact: "0.2.2"),
    ],
    targets: [
        // Layer 0: Pure Sendable contracts and internal protocols (zero third-party deps)
        .target(
            name: "KithContracts",
            dependencies: [],
        ),

        // Layer 1: Runtime foundation (KithPaths, secrets, logging, security, memory governor)
        .target(
            name: "KithCore",
            dependencies: [
                "KithContracts",
            ],
        ),

        // Layer 1b: Statically compiled C sqlite-vec v0.1.9 amalgamation (MIT/Apache-2.0, zero dylib path deps)
        .target(
            name: "CSQLiteVec",
            dependencies: [],
            path: "Sources/CSQLiteVec",
            exclude: ["vendor/sqlite-vec.c"],
            publicHeadersPath: "include",
            cSettings: [
                .define("SQLITE_CORE"),
                .define("SQLITE_VEC_STATIC"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ],
        ),

        // Layer 2a: Four-layer timeline memory, personality evolution, and reminders
        .target(
            name: "KithMemory",
            dependencies: [
                "KithCore",
                "CSQLiteVec",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
        ),

        // Layer 2b: LLM gateway, BudgetGuard, on-device MLX LM & MLX Audio
        .target(
            name: "KithAI",
            dependencies: [
                "KithCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioTTS", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioVAD", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTS", package: "mlx-audio-swift"),
            ],
        ),

        // Layer 2c: Equal multi-channel IM gateway (OneBot v11/Milky & Telegram)
        .target(
            name: "KithChannels",
            dependencies: [
                "KithCore",
            ],
        ),

        // Layer 3a: Headless local-UDS daemon
        .executableTarget(
            name: "KithDaemon",
            dependencies: [
                "KithMemory",
                "KithAI",
                "KithChannels",
            ],
        ),

        // Layer 3b: Native macOS desktop app (strictly isolated from daemon business layers)
        .executableTarget(
            name: "KithApp",
            dependencies: [
                "KithContracts",
                "KithCore",
            ],
            resources: [
                .process("Resources"),
            ],
        ),

        // Stratified Test Targets
        .testTarget(
            name: "KithContractsTests",
            dependencies: ["KithContracts"],
        ),
        .testTarget(
            name: "KithCoreTests",
            dependencies: ["KithCore"],
        ),
        .testTarget(
            name: "KithMemoryTests",
            dependencies: [
                "KithMemory",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
        ),
        .testTarget(
            name: "KithChannelsTests",
            dependencies: ["KithChannels"],
        ),
        .testTarget(
            name: "KithAITests",
            dependencies: [
                "KithAI",
                .product(name: "MLX", package: "mlx-swift"),
            ],
        ),
        .testTarget(
            name: "KithDaemonTests",
            dependencies: ["KithDaemon"],
        ),
        .testTarget(
            name: "KithAppTests",
            dependencies: [
                "KithApp",
                "KithContracts",
                "KithCore",
            ],
        ),
    ],
    swiftLanguageModes: [.v6],
)
