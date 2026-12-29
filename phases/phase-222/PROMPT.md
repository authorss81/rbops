# phase-222 — Unboxed native lists, zero-copy views & Bytecode/AOT in-place push fast path

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `medium` |
| Depends on | phase-219, phase-221 |
| Timeout | 120 min |
| Must change | `src/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Goal

Implement unboxed numeric array storage, in-place append/push specialization, and direct indexed loads/stores in both Bytecode VM and native AOT/JIT codegen.

## Finding / Evidence

In v0.58.2 (`Benchmark 52546038125`), list_sum_50k is still 112.2x (rb) / 116.7x (AOT) slower than rustc -O because Bytecode VM and AOT lack Phase 214's unboxed SmallList and in-place push specialization.

## Acceptance Criteria

- list_sum_50k executes with unboxed contiguous numeric storage and in-place push on Bytecode VM, JIT, and AOT
- Copy-on-write aliasing, mixed-type promotion, and out-of-bounds error parity remain intact
- docs/PERFORMANCE_HISTORY.md records measured speedup on list_sum_50k vs Rust
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
