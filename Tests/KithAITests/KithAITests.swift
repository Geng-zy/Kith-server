// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import KithAI
import MLX
import Testing

@Suite("KithAI MLX Metal Verification")
struct KithAITests {
    @Test("Executes real MLX Metal GPU tensor kernel via compiled default.metallib")
    func realMetalTensorEvaluation() {
        let result = KithAIModule.runMetalTensorProbe()
        #expect(KithAIModule.moduleName == "KithAI")
        #expect(result.gpuAvailable == true)
        #expect(result.values == [4.0, 6.0, 8.0, 10.0])
    }
}
