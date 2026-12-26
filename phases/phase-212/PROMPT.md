# phase-212 — Add OS-Level Windowing, Native Framebuffer/GPU Surface & Input Event Primitives for rbl-gui and rbos

<!-- GENERATED from rbops/phases.json -->

| | |
|---|---|
| Severity | `high` |
| Risk | `high` |
| Depends on | phase-210 |
| Timeout | 120 min |
| Must change | `src/, tests/` |

## Finding

rbl-gui/gui currently targets TUI, software framebuffer, and WASM command streams because Redblue lacks native OS window creation, surface blit, and pointer/keyboard event stream primitives.

## Goal

Expose native windowing, pixel-surface/GPU present, and non-blocking input event stream primitives (with headless/rbos framebuffer parity and capability checks) so rbl-gui can render OS-level UI.

## Acceptance Criteria

- Native window/surface/input primitives pass capability-gated and headless tests on Linux and Windows
- rbl-gui components can drive native surfaces without [BLOCKED_BY_CORE] workarounds
- cargo test and cargo clippy --all-targets -- -D warnings pass cleanly
