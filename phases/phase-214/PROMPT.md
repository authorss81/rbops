# phase-214 — Reduce Heap & Arc Churn via Unboxed Numeric Lists, Bump-Arena Frames & Perceus In-Place Reuse

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-209 |
| Timeout | 120 min |
| Must change | `src/value.rs, src/bytecode/, tests/, docs/PERFORMANCE_HISTORY.md` |

## Finding

list_sum_50k is 33,918x slower than rustc -O because lists allocate per-element Arc<ValueKind> heap objects and closures/records churn refcounted allocations on every iteration.

## Goal

Add specialized contiguous unboxed storage (Vec<i64> / Vec<f64>) for homogeneous numeric lists with Perceus refcount==1 in-place mutation/append, plus arena-backed scratch frames for short-lived call/record temporaries, reducing heap allocations by >10x on list and loop benchmarks.

## Acceptance Criteria

- Homogeneous numeric lists store unboxed i64/f64 elements with copy-on-write and exact NaN/-0.0/overflow parity
- In-place list append/index/sum avoid per-element Arc<ValueKind> heap allocations when uniquely owned
- Verified allocation reduction and wall-clock speedup on list_sum_50k recorded in docs/PERFORMANCE_HISTORY.md
