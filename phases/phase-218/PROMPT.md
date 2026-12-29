# phase-218 — Fix v0.58.2 module resolution and visibility regression (F-NIGHTLY-01)

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `critical` |
| Risk | `medium` |
| Depends on | _none_ |
| Timeout | 120 min |
| Must change | `src/, tests/, docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md` |

## Goal

Restore .rbl-over-.rb module precedence, src/<name>.rbl fallback lookup when modules/ is absent, and backwards-compatible module export/visibility resolution on both the default Bytecode VM and --interpreter engines.

## Finding / Evidence

After v0.58.2 (phase-194, phase-213, phase-216), nightly sweeps regressed across 163 packages, 54 apps, and 3 GUI components. gui_scroll_list passes 86/86 on v0.49.3 and fails 0/86 on v0.58.2 (`Module 'gui_scroll_list' has no function 'new_viewport'`, prioritizing 26-byte .rb stub over .rbl); packages without modules/ fail with `Cannot find module` (F-HALT-03 src/ fallback regression); and strict export enforcement breaks existing helper calls.

## Acceptance Criteria

- Importing a module prefers modules/<name>.rbl over a .rb path-stub and falls back to src/<name>.rbl when modules/ is absent
- All regression tests covering .rbl vs .rb precedence, src/ fallback, and module export visibility pass on both default and --interpreter engines
- docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md marks F-NIGHTLY-01 as [RESOLVED by phase-218]
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
