# phase-225 — Add standard multi-language benchmarks (AWFY Mandelbrot, Kostya Matmul & mutable-index roadmap)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `medium` |
| Risk | `low` |
| Depends on | phase-224 |
| Timeout | 90 min |
| Must change | `scripts/bench_vs_rust.py, docs/STANDARD_BENCHMARKS.md, docs/PERFORMANCE_HISTORY.md` |

## Goal

Add verified awfy_mandelbrot and kostya_matmul (plus mutable-index benchmarks once supported) to scripts/bench_vs_rust.py against rustc -O and go build, keeping deferred CLBG/AWFY/Kostya/TechEmpower suites documented without breaking CI.

## Finding / Evidence

docs/STANDARD_BENCHMARKS.md identifies that current 4 microbenchmarks are too primitive. Smoke-testing on v0.58.2 verified awfy_mandelbrot and kostya_matmul run cleanly, while awfy_sieve and clbg_spectral_norm require mutable list-index assignment (`set a[i] to v`).

## Acceptance Criteria

- awfy_mandelbrot and kostya_matmul execute with exact stdout parity against rustc -O and go build in scripts/bench_vs_rust.py
- docs/STANDARD_BENCHMARKS.md and docs/PERFORMANCE_HISTORY.md record measured ratios and remaining deferred suites
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
