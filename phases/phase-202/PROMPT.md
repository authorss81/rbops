# phase-202 — Add Fast Binary Self-Update (rb upgrade / rb update) and Windows Release Binary

| | |
|---|---|
| Severity | `major` |
| Priority | `unblock` |
| Risk | `medium` |
| Depends on | _none_ |
| Timeout | 120 min |
| Must change | `src/ or tests/ or .github/workflows/release.yml` |

## Evidence — verified finding

```
v0.15.1 release.yml failed on windows-latest (tests/phase_149_allocation_test.rs edge_reading_a_scalar_does_not_allocate 196 vs 195), leaving Windows without a prebuilt rb.exe release asset, and src/main.rs lacks an rb upgrade / rb update subcommand for 1-2s binary updates like pip.
```

## Goal

Ensure .github/workflows/release.yml passes on both ubuntu-latest and windows-latest to publish rb and rb.exe (plus checksums), implement `rb upgrade` (alias `rb update`, supporting `--check` and `--version`) in Rust for fast ~1-2s atomic self-updates, and emit a cached/throttled out-of-date notice on older `rb` versions (e.g. `Your rb version is old; run `rb upgrade` to update to vX.Y.Z`) without breaking scripts or CI.
