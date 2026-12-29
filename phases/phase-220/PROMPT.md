# phase-220 — Add hybrid gradual static type annotations & unboxed typed SSA lowering (Milestone 2.0)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-219 |
| Timeout | 150 min |
| Must change | `src/, tests/, SPEC.md, docs/GRAMMAR.md` |

## Goal

Support optional gradual type annotations (Int, Float, Number, Text, Bool, List<T>, Record) validated by analyzer.rs and lowered to specialized unboxed SSA IR operations while preserving full dynamic .rbl compatibility.

## Finding / Evidence

Dynamic type checks on every operation prevent the SSA IR and native backend from emitting raw unboxed i64/f64 machine instructions without runtime tag guards.

## Acceptance Criteria

- Optional type annotations parse, type-check with clear compile-time diagnostics on mismatch, and remain 100% optional for existing .rbl code
- Typed functions lower to unboxed typed SSA IR ops without dynamic tag dispatch on typed paths
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
