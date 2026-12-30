// SPDX-License-Identifier: LicenseRef-MITNC-1.1

import KithCore
import MLX
import MLXAudioCore
import MLXAudioSTT
import MLXAudioTTS
import MLXLLM
import MLXLMCommon

/// Layer 2b inference & on-device MLX audio/LLM module metadata.
public enum KithAIModule: Sendable {
    public static let moduleName = "KithAI"
    public static let coreDependency = KithCoreModule.moduleName

    /// Result of a real Metal-backed MLX tensor smoke computation.
    public struct MetalComputeProbeResult: Sendable, Equatable {
        public let gpuAvailable: Bool
        public let values: [Float]
    }

    /// Runs a real MLX tensor multiply-add kernel on the GPU device to prove Metal shaders are compiled and loaded.
    public static func runMetalTensorProbe() -> MetalComputeProbeResult {
        let gpuAvailable = Device.gpu.deviceType == .gpu
        let values: [Float] = Device.withDefaultDevice(.gpu) {
            let lhs = MLXArray([Float(1.5), Float(2.5), Float(3.5), Float(4.5)])
            let rhs = MLXArray([Float(2.0), Float(2.0), Float(2.0), Float(2.0)])
            let scaled = lhs * rhs + Float(1.0)
            eval(scaled)
            return scaled.asArray(Float.self)
        }
        return MetalComputeProbeResult(
            gpuAvailable: gpuAvailable,
            values: values,
        )
    }

    /// Applies an `MLX.Memory.cacheLimit` budget in bytes, clears GPU cache, and restores the prior limit.
    @discardableResult
    public static func applyAndClearMLXCacheLimit(bytes: Int) -> (previousLimit: Int, appliedLimit: Int) {
        let previous = Memory.cacheLimit
        Memory.cacheLimit = max(0, bytes)
        let applied = Memory.cacheLimit
        Memory.clearCache()
        Memory.cacheLimit = previous
        return (previous, applied)
    }
}
