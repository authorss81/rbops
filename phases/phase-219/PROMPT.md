# phase-219 — Replace Arc<ValueKind> with 8-byte inline NaN-boxed Value(u64) (F-149-01)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-218 |
| Timeout | 150 min |
| Must change | `src/, tests/, docs/PERFORMANCE_HISTORY.md, docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md` |

## Goal

Implement allocation-free quiet-NaN-boxed 64-bit `Value(u64)` for floats, inline 48/51-bit integers, YesNo, and Nothing so scalar arithmetic, comparisons, and variable reads/writes perform zero heap allocation and zero Arc refcounting.

## Finding / Evidence

docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md F-149-01 records that `pub struct Value(Arc<ValueKind>)` still heap-allocates and atomically refcounts every scalar Number, YesNo, and Nothing on construction.

## Acceptance Criteria

- sizeof(Value) == 8 and primitive Number/YesNo/Nothing construction performs 0 heap allocations in counting-allocator tests
- All NaN, -0.0, +/-Infinity, and 53-bit integer edge cases preserve exact Redblue semantics on both engines
- docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md marks F-149-01 as [RESOLVED by phase-219]
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
