# phase-209 — Expand SSA IR & Native JIT Backend (Full Loops, Unboxed Floats, Calls/Inlining, Windows x86-64)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-193 |
| Timeout | 120 min |
| Must change | `src/bytecode/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Finding

src/bytecode/jit.rs currently compiles only exact small-integer ADD/SUB/MUL on Unix x86-64 and falls back to the VM for loops, unboxed floats, function calls, and Windows x86-64. Expanding IR/SRA/JIT coverage is required to reach LuaJIT/V8 dynamic throughput.

## Goal

Extend src/bytecode/ir.rs, src/bytecode/sra.rs, and src/bytecode/jit.rs to JIT-compile full loop control flow, unboxed f64/i64 arithmetic, direct/monomorphic function calls with inlining, and Windows x86-64 ABI trampolines, with verified speedup in docs/PERFORMANCE_HISTORY.md.

## Acceptance Criteria

- Hot integer, float, and direct-call loops execute on the native JIT path with OSR/deopt safety
- scripts/bench_vs_rust.py shows verified speedup on tight_int_loop and call_loop_500k recorded in docs/PERFORMANCE_HISTORY.md
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
