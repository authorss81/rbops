# phase-224 — Release benchmark parity gate (>=95% of Rust & Go speed on core compute kernels)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `medium` |
| Depends on | phase-223 |
| Timeout | 120 min |
| Must change | `scripts/bench_vs_rust.py, tests/, docs/PERFORMANCE_HISTORY.md` |

## Goal

Extend scripts/bench_vs_rust.py to benchmark typed AOT (`rb build --native --release`) against both `rustc -O` and `go build` across tight_int_loop, call_loop_500k, fib_24, and list_sum_50k, verifying >=95% speed parity (ratio <= 1.05x) on core compute kernels.

## Finding / Evidence

scripts/bench_vs_rust.py currently compares only against rustc -O without Go baseline or automated >=95% parity enforcement.

## Acceptance Criteria

- scripts/bench_vs_rust.py reports both `rustc -O` and `go build` medians and ratios
- Measured release AOT ratios on tight_int_loop, call_loop_500k, fib_24, and list_sum_50k are recorded in docs/PERFORMANCE_HISTORY.md
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
