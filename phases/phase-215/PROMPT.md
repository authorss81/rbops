# phase-215 — Register-Allocated Hot JIT Loops, Hoisted Step/Cap Guards & Multi-Block/Recursive Call JIT

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-209, phase-213 |
| Timeout | 120 min |
| Must change | `src/bytecode/ir.rs, src/bytecode/jit.rs, tests/, docs/PERFORMANCE_HISTORY.md` |

## Finding

Even on the Phase 209 native JIT path, tight_int_loop (524ms vs 1.1ms Rust) and call_loop_500k (270ms vs 1.8ms Rust) pay per-iteration step-counter/tag/ABI overhead, and multi-block/recursive calls (fib_24) fall back to the VM.

## Goal

Upgrade src/bytecode/ir.rs and src/bytecode/jit.rs to keep loop induction variables and numeric accumulators in x86-64 registers, batch/hoist step-limit and loop-cap checks to bounded chunks, and JIT-compile multi-block control flow plus direct recursive calls (fib_24) with OSR/deopt safety.

## Acceptance Criteria

- tight_int_loop, call_loop_500k, and recursive fib_24 execute on the native JIT path with exact VM parity
- Step/loop-cap guards preserve exact Limit error semantics without per-instruction ABI calls
- Verified speedup closing toward <10x of rustc -O recorded in docs/PERFORMANCE_HISTORY.md
