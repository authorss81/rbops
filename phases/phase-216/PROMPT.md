# phase-216 — Full-Language Fast-Path Integration & Release Benchmark Parity Gate Across All .rbl Features

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `medium` |
| Depends on | phase-210, phase-213, phase-214, phase-215 |
| Timeout | 120 min |
| Must change | `src/, scripts/bench_vs_rust.py, tests/, docs/PERFORMANCE_HISTORY.md` |

## Finding

All language features (packages, closures, when/matches, modules, async/buffers, AOT rb build --native, and OSR/JIT) need unified end-to-end integration and a release-mode performance regression gate.

## Goal

Integrate fast Bytecode/JIT/AOT execution across all .rbl features without semantic regressions, wire release-mode benchmarks for both dynamic JIT and typed AOT (`rb build --native`) in scripts/bench_vs_rust.py, and verify accuracy and speed parity against Rust/C baselines.

## Acceptance Criteria

- All language features (packages, modules, closures, error handling, buffers, AOT native) pass differential parity tests
- Release-mode `scripts/bench_vs_rust.py` verifies both dynamic JIT and typed AOT (`rb build --native`) speedups in docs/PERFORMANCE_HISTORY.md
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
