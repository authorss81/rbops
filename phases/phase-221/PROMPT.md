# phase-221 — Full-program native machine-code backend (Cranelift / full SSA AOT, F-197-01)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-220 |
| Timeout | 150 min |
| Must change | `src/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Goal

Eliminate Bytecode VM fallback in `rb build --native` for recursive functions, lists, records, closures, and multi-module imports using a full native backend (Cranelift or expanded SSA emitter) so whole programs execute as native machine code.

## Finding / Evidence

Redblue v0.58.2 AOT (`rb build --native`) still falls back to the Bytecode VM for recursion (fib_24: 12.9x slower than Rust) and list workloads (list_sum_50k: 116.7x slower than Rust).

## Acceptance Criteria

- fib_24 and list_sum_50k execute purely in native machine code under `rb build --native` with zero Bytecode VM fallback
- All runtime error, exit-code, and output parity tests match `rb run` identically
- docs/PERFORMANCE_HISTORY.md records measured release speedup vs Rust
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
