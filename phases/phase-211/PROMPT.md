# phase-211 — Add Async/Await Structured Concurrency, Non-Blocking Event Loop, Channels & Mutable Buffers

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-190, phase-209 |
| Timeout | 120 min |
| Must change | `src/, tests/, SPEC.md` |

## Finding

src/lexer.rs has no async/await/spawn/channel keywords and List/Record mutations copy on push(), causing list_sum_50k to run 13,117x slower than rustc -O and blocking high-traffic servers.

## Goal

Implement async/await tasks, bounded MPSC channels, non-blocking network/timer event loop integration, and explicit in-place mutable buffers/lists so Redblue handles high-concurrency servers and large traffic without O(N^2) copies.

## Acceptance Criteria

- async to / await / spawn / channel primitives execute cleanly on both interpreter and bytecode VM
- In-place mutable buffer/list append eliminates O(N^2) copying in tight loops
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
