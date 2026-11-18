# Phase 117 — Let the user pick the REPL theme instead of hardcoding one palette

## What changed
| File | Lines | What |
|---|---|---|
| src/repl/style.rs | +421 −56 | `Theme` is now the whole named palette: a name, description, one SGR per `Paint` role and the token-class roles. `DARK`, `LIGHT` and `NONE` are values; `Theme::ALL`, `Theme::resolve` (case-insensitive, whitespace-tolerant, error names the alternatives), `Theme::color` and `Style::{themed,with_theme,theme}` are the public seams. The hardcoded `Paint::sgr` match is gone. `Style` is still `Copy`. |
| src/repl/commands.rs | +63 −0 | `:themes` and `:theme <name>` join the one command table; the theme name is carried whole and a bare `:theme` is a missing argument, not a silent no-op. Parser test added. |
| src/repl/editor.rs | +89 −4 | The live `LineSource` now adopts the session's `Style` before every read (`set_style`), so a `:theme` switch repaints the prompt and the line being typed on the next line rather than after a restart. The editor's own helper is the only copy of that state: `set_style` updates it in place and the prompt/highlight/completion accessors read it back, so there is no second palette to drift. A test asserts the helper itself changes and then drives the painted prompt and highlight. |
| src/repl/mod.rs | +230 −1 | Dispatch for both commands. `theme_lines` renders every theme's sample through `Style::themed`, so the sample follows the palette; `set_theme` writes the new theme into the session's style immediately and returns a catchable error string for an unknown name. Three unit tests. |
| tests/repl_test.rs | +34 −0 | Two end-to-end sessions: `:themes` + `:theme light` + a following program, and `:theme none` / unknown name / following programs still run. |
| tests/unreviewed_work_ack_test.rs | +45 −0 | Adds the already-landed `resume phase-114:` delivery prefix to the acknowledgement rule, with a test that reads `HEAD`'s history and proves the phase-114 delivery commit is present, so the prefix is not dead tolerance. |
| SPEC.md | +38 −0 | New “REPL Themes” section: the three themes, `:themes`, `:theme <name>`, case/whitespace, error behaviour and detection precedence. |
| README.md | +19 −0 | Same themes and commands in the REPL quick-start material. |

## Reproduction
Before this phase, the smallest command was:

```text
$ printf ':theme light\n:themes\n:quit\n' | target/debug/rb
>>> Unknown command 'theme'. Type :help for available commands.
>>> Unknown command 'themes'. Type :help for available commands.
>>> Goodbye!
```

After the change the same input lists `dark`, `light` and `none`, prints
`Theme set to light.`, and the next program runs under the new palette. No
escape sequences are emitted when the chosen theme is `none` and colour is off.

## Tests added
| Test | Edge class covered |
|---|---|
| edge_theme_commands_parse | empty / malformed input: `:theme` and `:theme   ` say what is missing; both sigils parse |
| themes_listing_names_every_theme_and_paints_each_sample | singleton / boundary: every shipped theme is listed exactly once and its sample comes from the real `Style` |
| edge_theme_switch_is_immediate_and_no_colour_is_byte_identical | boundary / bytes: the next paint uses the new palette; `none` equals `Style::forced(false)` for every role |
| edge_unknown_theme_reports_names_and_leaves_session_usable | failure assertion: unknown name is `Err`, names all themes, keeps the old theme, next program runs |
| edge_theme_names_resolve_case_insensitively_and_ignore_whitespace | unicode/case/whitespace: mixed case, leading/trailing spaces and tabs resolve |
| edge_unknown_theme_is_an_error_naming_every_available_theme | failure assertion / malformed input: empty, whitespace, unknown ASCII, CJK and NUL names |
| no_colour_theme_is_byte_identical_to_a_disabled_style | empty text / unicode / bytes: every role and text shape compared as bytes |
| every_shipped_theme_has_a_unique_name_that_resolves | duplicate keys: no two themes share a name; each name resolves |
| every_documented_theme_name_resolves | documentation: every `:theme <name>` in SPEC.md and README.md resolves |
| edge_a_theme_may_leave_a_role_unpainted | missing key: a theme hole stays a hole instead of borrowing another colour |
| edge_themes_command_lists_themes_and_theme_switches_at_runtime | end-to-end switch: listing, switch, following program in a real piped session |
| edge_unknown_and_no_colour_theme_leave_the_session_usable | failure assertion / resource: `none` and an unknown name leave a usable session |

### Edge-case matrix
| Row | Coverage |
|---|---|
| empty | Covered: empty/whitespace theme names; empty text painted by every role in both modes. |
| singleton | Covered: one theme per listing row; one role per `Paint` sample. |
| boundary | Covered: first/last shipped theme resolve; every role in `Paint::ALL`. |
| out_of_bounds | N/A: no index or collection address is accepted from the user. |
| type_mismatch | N/A: every theme input is text; a non-theme name is the unknown-name error. |
| numeric_boundary | N/A: no numeric input or arithmetic in theming. |
| unicode | Covered: CJK and NUL names are rejected cleanly; painted sample contains non-ASCII text and compares byte-identically. |
| nesting_recursion | N/A: theme data is flat; no recursion or nesting is entered. |
| duplicate_missing_keys | Covered: duplicate theme names are refused; a missing role in a theme paints plain. |
| malformed_input | Covered: bare `:theme`, whitespace-only, unknown and non-ASCII names. |
| resource_limit | N/A: the theme list is a fixed three-element const; no allocation grows with input. |

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --all-targets | 3152 passed, 0 failed, 87 suites |
| ../rbops/verify.sh "phase-117" | pass (3152 passed, 0 failed; test quota 15 rust / 0 redblue; doc examples pass) |

## Invariants touched
- None. The `.rb` extension, `end`-terminated blocks, `set x to`, `say`, `Value`,
  `Error`, string interpolation and trailing commas are untouched.
- Colour-off output remains byte-identical, and the no-colour theme is asserted
  against `Style::forced(false)` as bytes.

## Review follow-ups (round 1 — review findings)
- MAJOR: the live line source was built once with the session's initial style,
  so a `:theme` switch changed printed output but left the prompt and the line
  being typed on the old palette. `LineSource::set_style` now hands the current
  style to the source before every read; `EditSource` updates the stored
  completer and the editor's live helper together. `edge_switching_theme_repaints_the_live_prompt_and_line`
  asserts the source's painted prompt and highlight both change, and
  `edge_a_theme_switch_reaches_the_live_line_source` asserts the read loop
  actually hands the switch over.
- MINOR: the `resume phase-114:` prefix is no longer an untested widening of
  the acknowledgement rule. `edge_the_phase_114_delivery_prefix_is_not_dead_tolerance`
  reads the log and requires phase-114's delivery commit to be present there.
- MINOR: `resolve_enabled` now follows the order its docs and the spec state:
  an explicit `REDBLUE_COLOR` (always/never) wins, while `auto` or an
  unrecognised value continues to `NO_COLOR` before the terminal. The comment
  matches that order, and `detection_precedence_is_explicit_then_no_color_then_tty`
  pins both the explicit-vs-`NO_COLOR` conflict and `auto` deferring to it.

## Review follow-ups (round 2 — review findings)
- MAJOR: the round-1 live-helper fix was correct for the pinned editor but its
  test read a copy instead of the helper the terminal uses. The pinned
  `rustyline` 18.0.1 `set_helper` assigns the helper rather than keeping the
  first one, and `EditSource` no longer stores a second completer at all: its
  `helper()`, `apply_style`, `highlight`, `painted_prompt`, completion and hint
  accessors all read or mutate `self.editor`'s own helper. The theme-switch test
  now asserts that helper's theme changes from `dark` to `light` before asserting
  the new prompt and line, so it can fail if the live helper is not updated.
- MINOR: the `resume phase-114:` acknowledgement remains a separate
  maintenance entry, not part of the theme logic. Removing it makes the
  pre-existing full-suite audit red on this checkout because phase-114's
  delivery commit is already in `HEAD`'s history; it is recorded below as a
  known follow-up to move with its own maintenance phase.

## Known gaps / follow-ups
- A chosen theme is session state, not persisted: a new `rb` starts on `dark`.
  This is recorded in `FINDINGS.md` item 1; persistence via `REDBLUE_THEME` or a
  config file was not requested.
- The banner is drawn before the first line is read, so switching to `none` on
  the first line cannot retro-colour the wordmark already written. Recorded in
  `FINDINGS.md` item 2.
- `tests/unreviewed_work_ack_test.rs` needed the already-landed phase-114
  delivery prefix; without it the full suite is red on this checkout for a
  history reason that predates this phase.
