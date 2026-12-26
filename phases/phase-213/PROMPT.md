# phase-213 — Wire Bytecode VM + OSR/JIT Tiering as Default Engine for rb run, rb test, and rb bench

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `critical` |
| Risk | `medium` |
| Depends on | phase-209 |
| Timeout | 120 min |
| Must change | `src/main.rs, src/bytecode/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Finding

src/main.rs `rb run` still executes the tree-walking interpreter by default instead of BytecodeVm with OSR/JIT enabled, leaving CLI execution 585x-33,918x slower than rustc -O even after phase-209.

## Goal

Make BytecodeVm with OSR/JIT tiering the default execution path for `rb run`, `rb test`, and `scripts/bench_vs_rust.py` (keeping `--interpreter` for fallback/differential checks), with full parity on spans, say-flush, capability sandboxing, and package imports.

## Acceptance Criteria

- `rb run` executes via BytecodeVm + OSR/JIT by default while `--interpreter` selects the tree-walker
- All existing CLI, package, stdlib, and differential tests pass with identical output and error spans
- `scripts/bench_vs_rust.py` release-mode timings updated in docs/PERFORMANCE_HISTORY.md showing measurable CLI speedup
