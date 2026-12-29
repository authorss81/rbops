# phase-223 — Loop-invariant step/bounds guard hoisting, register allocation & escape analysis

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-221, phase-222 |
| Timeout | 150 min |
| Must change | `src/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Goal

Hoist invariant bounds and step/iteration guards out of hot loops (or compile unguarded in --release AOT with --check-budget opt-in), keep induction variables and accumulators in hardware registers, inline hot calls, and stack-allocate non-escaping records/lists.

## Finding / Evidence

tight_int_loop (15.8x rb / 25.7x AOT) and call_loop_500k (4.6x rb / 9.8x AOT) still pay per-iteration step-budget checks, bounds checks, and trampoline/stack spills.

## Acceptance Criteria

- Hot loops keep integer/float induction variables and accumulators in registers without per-iteration memory spills or trampoline calls
- Non-escaping short-lived records/tuples inside loops perform 0 heap allocations
- docs/PERFORMANCE_HISTORY.md records tight_int_loop and call_loop_500k approaching 1.x vs rustc -O
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
