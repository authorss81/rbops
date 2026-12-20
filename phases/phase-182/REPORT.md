# Phase 182 — Implement Natural English Pattern Matching (`when ... matches ... otherwise`)

## What changed
| File | Lines | What |
|---|---|---|
| `src/parser.rs` | +488 | Parses `when <value> matches <pattern> [if <guard>] then ... [matches ...] [otherwise ...] end` into `Statement::When`/`MatchArm`/`Pattern` with literals, bindings, lists, rest `...name` bindings, records, `MAX_PATTERN_DEPTH = 64`, duplicate-binding rejection (including rest names), zero-arm `when` rejection, and contextual `when` recognition via `when_statement_ahead`. |
| `src/pattern.rs` | +90 (new) | Shared `match_pattern` matcher used by both engines; type/shape mismatches miss, list length and tail-rest rules, extra record fields allowed, named bindings returned in source order. |
| `src/analyzer.rs` | +49 | Analyses `when` arms with per-arm scopes, pattern bindings, guards, bodies, and names collected for imports/later declarations. |
| `src/interpreter.rs` | +64 | Tree-walking `Statement::When` evaluates the subject once, tries arms in order, and truncates arm scopes on matches, misses, guard/body errors, and done paths. |
| `src/bytecode/opcode.rs` | +28 | Adds `Match` (50), `EndMatch` (51), `MatchFail` (52) to the opcode table and mnemonic/operand metadata. |
| `src/bytecode/format.rs` | +139 −1 | Bumps `FORMAT_VERSION` 6 → 7, adds `Constant::Pattern` tag 4, and encodes/decodes the bounded pattern tree with strict validation. |
| `src/bytecode/codegen.rs` | +56 | Lowers `Statement::When` with the subject held on the stack, `MATCH` peeking it, arm scopes via `MATCH`/`END_MATCH`, `JUMP_IF_FALSE` miss paths, `POP` on chosen paths, and `MATCH_FAIL` when no `otherwise` exists. |
| `src/bytecode/vm.rs` | +107 −2 | Runs `MATCH`/`END_MATCH`/`MATCH_FAIL`, binds pattern names in captured scopes, and truncates locals on loop/handler/return/break/skip/failure paths so arm bindings cannot leak. |
| `src/formatter.rs` | +28 | Formats `when` statements, patterns, guards and `otherwise` back to reparsable source. |
| `src/linter.rs` | +20 | Walks `when` arms, bindings, guards and bodies so bound names are not reported unused. |
| `src/repl/introspect.rs`, `src/repl/weight.rs` | +17 each | Handles `Statement::When` in REPL introspection and weight accounting. |
| `bootstrap/compiler.rb` | +1 −1 | Writes format version `[7, 0]` in the self-hosted encoder header. |
| `docs/BYTECODE.md` | +38 −9 | Documents format version 7, `MATCH`/`END_MATCH`/`MATCH_FAIL`, constant tag 4 `Pattern` encoding, `when` compilation, and the v7 disassembly banner. |
| `docs/GRAMMAR.md` | +13 −12 | Replaces the `NOT IMPLEMENTED` `when_statement` with the implemented `matches`/`if`/`otherwise` production and notes `when` is contextual. |
| `SPEC.md` | +14 −10 | Replaces the unimplemented When section with semantics and a runnable example. |
| `NATIVE.md`, `README.md` | +10 −10, +1 −1 | Updates native study version references and README bytecode format to v7. |
| `tests/when_matching_test.rs` | +495 (new) | 13 cross-engine tests covering edge values, lists/rest, type misses, records, unicode/nesting, non-exhaustive catchable failure, duplicate bindings (including rest collisions), zero-arm `when`, depth limit, break/return/skip, try/finally, formatter, and linter; `agrees` compares the whole `Span` of an error. |
| `tests/pattern_matching_test.rs` | +18 −17 | Updates existing pattern tests for duplicate bindings, unicode display, and guard errors on both engines. |
| `tests/bytecode_test.rs` | +16 −1 | Pins bytes 50–52 and the opcode table length after version 7. |
| `tests/typed_catch_test.rs` | +5 −4 | Updates the format-version assertion after version 7 added pattern instructions above typed catch's bytes. |
| `tests/doc_blocks_test.rs`, `tests/doc_blocks_*.txt` | +150 −134 | Updates the doc-block guards and line-keyed classifications for the implemented `when` section and shifted SPEC/GRAMMAR blocks. |
| `tests/keyword_reservation_test.rs` | +36 −13 | Moves `when_statement` conformance from `NotImplemented` to `Parses` with accepted/refused samples and updates the freed-word grammar guard. |

## Reproduction (before the change)
At the base commit `HEAD`, `docs/GRAMMAR.md` marked `when_statement` as
`NOT IMPLEMENTED` and `SPEC.md` said the form did not parse; `src/parser.rs`
had no `Statement::When` and neither engine had a matcher. Sending:

```redblue
when value
    case 1 then say "one"
    else say "other"
end
```

through the parser returned `Error::Parser` because `case`/the unimplemented form
was not recognized, and the new `when ... matches ...` form could not parse at
all. The new tests in `tests/pattern_matching_test.rs` and
`tests/when_matching_test.rs` pin the new grammar and both-engine behaviour;
the pre-change tree fails them before `src/parser.rs`/`src/pattern.rs` exist.

## Tests added
| Test | Edge class covered |
|---|---|
| `when_matches_nothing_zero_negative_and_singleton_values` | empty / zero / negative / singleton literals on both engines |
| `edge_when_out_of_bounds_list_patterns_miss_cleanly` | out of bounds — short/long lists miss without panicking; exact length and rest tail |
| `edge_when_type_mismatches_are_misses_never_errors` | type mismatch — list/text/number/record/yes-no/nothing patterns miss rather than error |
| `edge_when_missing_record_fields_miss_and_extra_fields_are_ignored` | duplicate/missing keys — missing record field misses, extra fields allowed, empty record pattern |
| `edge_when_deep_nesting_and_unicode_patterns_bind_in_source_order` | unicode / nesting — CJK/emoji/list nesting and source-order bindings |
| `edge_when_non_exhaustive_failure_is_catchable_on_both_engines` | asserts a failure — no match without `otherwise` raises catchable runtime failure on both engines |
| `edge_when_pattern_that_binds_twice_is_a_parser_error` | asserts a failure — duplicate binding in one pattern is a parser error naming the pattern; the matrix now includes a rest name colliding with an item binding (`[x, ...x]`, `[{a: x}, ...x]`, `[[...x], ...x]`) as well as `[x, x]` and `{a: x, b: x}` |
| `edge_when_without_a_matches_arm_is_a_parser_error` | asserts a failure — a `when` with no `matches` arm (before `end` or `otherwise`) is a parser error naming the missing arm, matching the grammar production |
| `edge_when_pattern_nesting_limit_is_refused_not_overflowed` | resource limit / nesting — a source pattern past depth 64 is refused cleanly by the parser |
| `edge_pattern_constant_nested_past_limit_is_refused` | resource limit / nesting — the decoder half: a hand-built v7 `Constant::Pattern` nested past `MAX_PATTERN_DEPTH` is refused with the limit named, not recursed into |
| `edge_pattern_constant_unknown_tags_are_refused` | asserts a failure — the decoder refuses an unknown rest marker (`2`), an unknown yes/no pattern byte (`2`) and an unknown pattern tag (`7`), each naming the offending value |
| `edge_when_arm_break_return_and_skip_exit_like_any_other_block` | control flow — break/return/skip inside an arm behave like other blocks and clean scopes |
| `edge_when_try_finally_runs_around_an_arm_body` | resource/state — `try`/`finally` runs around a matching arm |
| `when_formats_to_source_that_reparses_to_the_same_output` | malformed/formatting round-trip — formatter output reparses identically |
| `when_bound_names_are_not_reported_as_unused_by_the_linter` | linter — arm-bound names are recognized as used |
| `edge_when_guards_and_overlapping_arms_are_ordered_first_match` (updated existing suite) | guard / overlap — first matching arm wins and guards decide order |
| `edge_when_malformed_patterns_are_refused_at_parse_time` (updated existing suite) | asserts a failure — malformed patterns are parser errors naming `pattern` |
| `spec_when_section_documents_the_implemented_form`, `spec_when_block_is_a_run_and_compiles`, `edge_grammar_productions_require_then_and_document_when_matches` (updated docs suite) | docs conformance — SPEC/GRAMMAR document implemented `when ... matches ... otherwise`, and the example both runs and compiles |

## Gates
| Gate | Result |
|---|---|
| `cargo fmt --all -- --check` | pass |
| `cargo clippy --all-targets -- -D warnings` | pass |
| `cargo test --lib` | 886 passed, 0 failed, 0 ignored |
| `cargo test --test pattern_matching_test` | 8 passed, 0 failed |
| `cargo test --test when_matching_test` | 13 passed, 0 failed |
| `cargo test --test bytecode_test` | 51 passed, 0 failed |
| `cargo test --test bytecode_vm_test` | 86 passed, 0 failed |
| `cargo test --test disasm_cli_test` | 11 passed, 0 failed |
| `cargo test --test repl_test` | 123 passed, 0 failed |
| `cargo test --test typed_catch_test` | 19 passed, 0 failed |
| `cargo test --test parser_hardening_test` | 24 passed, 0 failed |
| `cargo test --test formatter_test` | 77 passed, 0 failed |
| `cargo test --test linter_test` | 53 passed, 0 failed |
| `cargo test --test keyword_reservation_test` | 47 passed, 0 failed |
| `cargo test --test doc_blocks_test` | 30 passed, 0 failed |
| `cargo test --test bytecode_docs_test` | 21 passed, 0 failed |

## Edge-case matrix
- **empty** — covered: empty list/record/text patterns and `nothing`/`0`/singleton values (`when_matches_nothing_zero_negative_and_singleton_values`, `edge_when_missing_record_fields_miss_and_extra_fields_are_ignored`).
- **singleton** — covered: singleton list patterns and exact-length boundary matching (`edge_when_out_of_bounds_list_patterns_miss_cleanly`).
- **boundary** — covered: exact list length, rest tail, `MAX_PATTERN_DEPTH = 64` on both the parser and the decoder, pattern byte index boundaries (`edge_when_pattern_nesting_limit_is_refused_not_overflowed`, `edge_pattern_constant_nested_past_limit_is_refused`, `edge_when_out_of_bounds_list_patterns_miss_cleanly`).
- **out_of_bounds** — covered: short and long list patterns miss cleanly, no index panic (`edge_when_out_of_bounds_list_patterns_miss_cleanly`).
- **type_mismatch** — covered: every pattern kind against a mismatched value is a miss, never a runtime error (`edge_when_type_mismatches_are_misses_never_errors`).
- **numeric_boundary** — covered: zero, negative, fractional and literal numeric patterns (`when_matches_nothing_zero_negative_and_singleton_values`); NaN/infinity are not pattern-literal syntax and are rejected by the parser.
- **malformed_binary** — covered: the decoder refuses a `Constant::Pattern` nested past the limit, an unknown rest marker (`2`), an unknown yes/no byte (`2`) and an unknown pattern tag (`7`) (`edge_pattern_constant_nested_past_limit_is_refused`, `edge_pattern_constant_unknown_tags_are_refused`).
- **unicode** — covered: CJK/emoji pattern text and bindings (`edge_when_deep_nesting_and_unicode_patterns_bind_in_source_order`).
- **nesting_recursion** — covered: nested list/record patterns and depth-limit refusal (`edge_when_deep_nesting_and_unicode_patterns_bind_in_source_order`, `edge_when_pattern_nesting_limit_is_refused_not_overflowed`).
- **duplicate_missing_keys** — covered: duplicate bindings rejected, including a rest name colliding with an item binding, missing record fields miss, extra fields ignored, empty record pattern matches (`edge_when_pattern_that_binds_twice_is_a_parser_error`, `edge_when_missing_record_fields_miss_and_extra_fields_are_ignored`).
- **malformed_input** — covered: malformed patterns, duplicate bindings, zero-arm `when`, depth overflow, unclosed patterns, malformed forms and hostile `.rbc` pattern constants are parser errors (`edge_when_malformed_patterns_are_refused_at_parse_time`, `edge_when_pattern_that_binds_twice_is_a_parser_error`, `edge_when_without_a_matches_arm_is_a_parser_error`, `edge_pattern_constant_nested_past_limit_is_refused`, `edge_pattern_constant_unknown_tags_are_refused`).
- **resource_limit** — covered: pattern nesting limit in both source and bytecode decoding, and scope cleanup on all exits (`edge_when_pattern_nesting_limit_is_refused_not_overflowed`, `edge_pattern_constant_nested_past_limit_is_refused`, `edge_when_arm_break_return_and_skip_exit_like_any_other_block`).

## Invariants touched
- Added the `when` pattern statement and pattern AST (`Statement::When`, `MatchArm`, `Pattern`) without making `when`, `matches` or `otherwise` lexer keywords; ordinary identifier use is preserved.
- Added bytecode instructions `MATCH` (50), `END_MATCH` (51), `MATCH_FAIL` (52) and constant tag 4 `Pattern`, bumping `.rbc` `FORMAT_VERSION` 6 → 7; older files are refused and the self-hosted encoder header is updated.
- No `Value` variants, `Error` variants, `.rb` extension, existing grammar productions, or existing tests were weakened.

## Known gaps / follow-ups
- No `when` exhaustiveness analysis at compile time: a non-exhaustive `when` without `otherwise` raises the catchable runtime failure `when statement matched no pattern and has no otherwise`, tested on both engines.
- Pattern types are runtime values; there is no guard-side binding syntax beyond names already bound by the pattern.
- Full `cargo test --all-targets`, differential corpus, and bootstrap self-hosting suites are left to CI/verify per the local execution speed discipline; targeted bootstrap/format-sensitive tests and `cargo test --lib` were run.
