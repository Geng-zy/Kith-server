# Kith-server Quantitative Performance Benchmarks

> **Sanitized Public Report**: All measurements below are captured deterministically offline on `Apple Silicon macOS (Xcode 27.3, Swift 6.4, Arm64 Metal)` under the `Debug` test gate configuration (`xcodebuild test`) with zero network dependencies and zero `Task.sleep` waits. Hardware details are reported strictly by memory tier (`≤16GB` / `24–36GB` / `≥48GB`).

---

## 1. Methodology & One-Command Reproduction

- **Timing Primitive**: Swift `ContinuousClock` with exact percentile reporting (`P50` median and `P95` tail latency).
- **Memory Accounting**: Mach `Darwin.task_info(mach_task_self_, TASK_VM_INFO, ...)` reporting true Apple Silicon unified physical footprint (`phys_footprint`) and `resident_size`.
- **Metal Verification**: Confirms compiled `mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib` presence and executes real GPU `MLXArray` multiply-add kernels with `eval()` synchronization.
- **Reproduce Locally**:

```bash
# Run the full 6-KPI benchmark suite and print structured [KITH-BENCHMARK] summaries:
xcodebuild test \
  -scheme KithServer-Package \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:KithDaemonTests/PerformanceBenchmarkTests \
  2>&1 | grep '\[KITH-BENCHMARK\]'

# Or run the full anti-fake-green-light MLX/Metal gate:
bash scripts/xcode_test_gate.sh
```

---

## 2. Six Core KPI Measurements (`Debug` Gate Baseline)

Reference environment: `Apple Silicon macOS (Xcode 27.3, Swift 6.4, Arm64 Metal)`, `≤16GB` compact tier (`compact16GB`), offline deterministic workload.

| KPI | Metric & Workload | Measured Result | Design Guardrail | Status |
| :--- | :--- | :--- | :--- | :--- |
| **KPI 1** | Test-host baseline `phys_footprint` / `resident_size` (`ProcessMemoryMetrics`) | `32.126 MiB` footprint / `103.094 MiB` resident | Low idle RAM (`< 4 GiB` full test-host cap) | PASS |
| **KPI 2** | 3-tier `HardwareMemoryGovernor` + `MLX.Memory.cacheLimit` clear/reclaim (`15` runs, 3 handlers) | `P50 = 0.002 ms` · `P95 = 22.746 ms` (`4 / 8 / 16 GB` `mflux` tiers verified) | `P95 < 500 ms` | PASS |
| **KPI 3** | `mlx-swift_Cmlx.bundle` / `default.metallib` integrity + MLX Metal GPU `eval()` round-trip (`20` runs after warmup) | `5,491,712 B` (`5.24 MiB`) · `P50 = 0.220 ms` · `P95 = 0.428 ms` | `metallib > 1 MB` · `P95 < 250 ms` | PASS |
| **KPI 4** | 4-channel `HybridRetriever` on `1,000` real bilingual facts (GRDB WAL + FTS5 + static C `sqlite-vec v0.1.9` 64D Float32 + entity graph + timeline, `30` queries) | `P50 = 2.120 ms` · `P95 = 2.702 ms` | `P95 < 500 ms` | PASS |
| **KPI 5a** | `VoicePrefetcher` zero-external-network recall on `1,000` facts (`20` turns, remote embedder hard-blocked) | `P50 = 0.810 ms` · `P95 = 1.079 ms` (`0` remote calls) | `P95 < 250 ms` · `0` remote calls | PASS |
| **KPI 5b** | Singing cover DSP hot paths on `15 s @ 16 kHz` (`240,000` samples, `5` runs): `ChorusWindowLocator` & `DereverbFlatnessGuard` (`256`-pt radix-2 FFT) | Chorus `P50 = 13.540 ms` · Dereverb FFT `P50 = 271.949 ms` | Chorus `< 200 ms` · Dereverb `< 1,500 ms` | PASS |
| **KPI 6a** | Transparent avatar `AlphaMaskTemporalSmoother.smoothPixelBuffer` (`256×256` 8-bit `CVPixelBuffer`, `30` frames) | `P50 = 12.147 ms` · `P95 = 16.075 ms` | `P95 < 300 ms` (`Debug` CI VM safe) | PASS |
| **KPI 6b** | `AvatarOverlayGeometryPolicy` (`18 pt` edge-snap + multi-display anti-loss clamp, `1,000` iterations) | `0.927 µs/op` | `< 500 µs/op` | PASS |

> **Note on `Debug` vs `Release`**: Pure-Swift numerical hot paths (KPI 5b radix-2 FFT and KPI 6a pixel-loop EMA smoothing) run without `-O` compiler optimizations under `xcodebuild test` (`Debug`), leaving significant additional headroom in `Release` distribution builds.

---

## 3. Three-Tier Adaptive Hardware Memory Budget Matrix

`Kith-server` never hardcodes a single 16 GB global memory ceiling. `HardwareMemoryGovernor` and `MediaRoutingEngine` scale GPU caches, `mflux` limits, residency policies, and heavy-subprocess concurrency deterministically across all three Apple Silicon memory tiers:

| Hardware Tier | Physical RAM Range | `mlxGPUCacheLimitBytes` | `mflux --mlx-cache-limit-gb` | Voice + Helper LM Coexistence | Heavy Subprocess Concurrency | Idle Unload Window | Compact Local GPU Mutual Exclusion |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`.compact16GB`** | `≤ 16 GB` (`< 22 GiB`) | `2 GiB` | `4 GB` | `false` (`SpeechAnalyzer` fast path preferred) | `1` (strict serial) | `180 s` | Auto-reclaims local MLX before local heavy GPU jobs |
| **`.balanced24To36GB`** | `24–36 GB` (`22–44 GiB`) | `6 GiB` | `8 GB` | `true` (`Qwen3-ASR` + `Qwen3-TTS` resident) | `1` | `600 s` | Local MLX coexists under normal pressure |
| **`.abundant48GBPlus`** | `≥ 48 GB` (`≥ 44 GiB`) | `12 GiB` | `16 GB` | `true` (full local stack resident) | `2` | `1800 s` | Local MLX coexists under normal pressure |

---

## 4. Source Traceability

- Benchmark suite: `Tests/KithDaemonTests/PerformanceBenchmarkTests.swift`
- Physical memory sampler: `Sources/KithCore/Diagnostics/ProcessMemoryMetrics.swift`
- Three-tier budget contract: `Sources/KithContracts/SecretAndMemoryContracts.swift`
- MLX Metal & cache probes: `Sources/KithAI/KithAIModule.swift`
