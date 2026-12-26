# phase-210 — Add AOT Native Machine-Code Backend (rb build --native) Pairing Gradual Typing & Unboxed Specialization

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-209 |
| Timeout | 120 min |
| Must change | `src/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Finding

ROADMAP.md and AGENTS.md slate Milestone 2.0 gradual typing + AOT native compilation to close the remaining gap toward Rust/Go speeds, but no phase after phase-208 scheduled the AOT native backend.

## Goal

Implement rb build --native lowering typed/specialized SSA IR (leveraging phase-166 gradual types and phase-187/209 SRA/specialization) into standalone native executables with unboxed fast paths and runtime fallback.

## Acceptance Criteria

- rb build --native <file.rbl> -o <bin> emits a working native executable that passes all parity tests against rb run
- scripts/bench_vs_rust.py shows measured AOT vs rb run and rustc -O ratios in docs/PERFORMANCE_HISTORY.md
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
