---
name: benchmark-checklist
description: "Vet performance claims, speedups, latency numbers, and optimization results before reporting or shipping. Use on performance investigations, profiling, optimization tasks, or whenever citing before/after benchmark metrics."
---

# Benchmark Checklist

Verify every performance claim, latency improvement, or regression measurement under controlled, repeatable conditions before reporting numbers or keeping an optimization.

## Checklist

1. **State the exact claim before measuring.**
   Write down the hypothesis in production terms first (metric, aggregation such as p50/p95, dataset/input scale, and production build/flags). Never benchmark debug builds unless measuring dev-tool startup itself.

2. **Control machine noise and interleave runs.**
   - Inspect load (`uptime`) and core count (`sysctl -n hw.ncpu` / `nproc`) before measuring.
   - Interleave baseline and candidate runs (`A, B, A, B, ...`) rather than running all `A` then all `B`, so thermal throttling or background load affects both equally.

3. **Warm up and sample enough runs.**
   - Account for JIT compilation, cold filesystem/module caches, and lazy initialization with explicit warmup iterations before sampling.
   - Run at least **5 alternating iterations per side** and report **median and min-max range** (never cherry-pick a single best run).
   - Treat any claimed delta smaller than the run-to-run variation as unproved.

4. **Rule out false speedups (`explain-the-number`).**
   Confirm the candidate executed equivalent work on equivalent inputs (no dead-code elimination, skipped validation, truncated dataset, or mismatched cache state).

5. **Name the limiter ("Why not 2x faster?").**
   Identify what bounds further speedup (CPU saturation, lock contention, I/O wait, serialization, GC, network RTT). Run profilers (`node --cpu-prof`, `py-spy`, traces) in **separate non-timed runs** so instrumentation overhead does not distort reported numbers.
