# Phase 114 — multiple assignment parses; dotted import marked Not Implemented

## What changed
| File | Lines | What |
|---|---|---|
| src/parser.rs | +98 −0 | `Statement::SetMultiple`; `set a, b to x, y` parses with arity and duplicate-name checks; module declared names include both names; three parser unit tests |
| src/analyzer.rs | +10 −0 | analyses every right-hand side, then declares every bound name |
| src/interpreter.rs | +10 −0 | evaluates all right-hand sides before binding any name |
| src/bytecode/codegen.rs | +9 −0 | emits all right-hand sides, then stores in reverse to preserve evaluate-before-bind |
| src/bytecode/vm.rs | +1 −0 | module-body filter keeps a multiple assignment |
| src/formatter.rs | +16 −0 | formats `set a, b to x, y` |
| src/linter.rs | +8 −0 | assigns and analyses every name/value in a multiple assignment |
| src/repl/introspect.rs | +4 −0 | statement name and call-walk support |
| src/repl/weight.rs | +4 −0 | weight walk support |
| docs/GRAMMAR.md | +1 −1 | dotted `import a.b as c` carries a **Not Implemented** note with the working alternatives |
| tests/multiple_assignment_test.rs | +196 −0 | new tests, helpers and edge cases |

## Tests added
| Test | Edge class covered |
|---|---|
| multiple_assignment_binds_each_name | singleton / happy path, two names |
| multiple_assignment_three_names | boundary: three names and three values |
| multiple_assignment_evaluates_before_binding | nesting/state: swap reads both right-hand sides first |
| multiple_assignment_agrees_with_the_bytecode_vm | nesting: tree VM and bytecode VM agree on the swap |
| edge_trailing_comma_in_names_is_refused | malformed input: trailing comma in names |
| edge_trailing_comma_in_values_is_refused | malformed input: trailing comma in values |
| edge_missing_right_hand_side_is_refused | arity mismatch (`set x, y to 1`) |
| edge_extra_right_hand_side_is_refused | arity mismatch (`set x to 1, 2`) |
| edge_duplicate_name_is_refused | duplicate keys: repeated left-hand name |
| single_assignment_still_works | regression: ordinary `set x to 1` |
| existing_import_forms_still_work | regression: `import Mod` and `import a as b` |
| edge_dotted_import_with_alias_is_refused | failure assertion: `import math.sqrt as s` is a Parser error |
| edge_dotted_import_without_alias_is_refused | failure assertion: `import math.sqrt` is a Parser error |
| edge_dotted_import_missing_name_is_refused | failure assertion: nonexistent dotted member is a Parser error |
| parser::tests::multiple_assignment_parses_into_one_statement | singleton: one AST statement holds both names and both values |
| parser::tests::edge_multiple_assignment_arity_mismatch_is_a_parser_error | failure assertion: arity mismatch at the parser |
| parser::tests::edge_dotted_import_is_a_parser_error | failure assertion: dotted import at the parser |

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --all-targets | pass — 3102 tests, 0 failed |
| ../rbops/verify.sh phase-114 | pass |

## Invariants touched
- `set x to <expr>` is unchanged; `set x, y to <a>, <b>` is the newly accepted form the grammar already documented.
- `import a` and `import a as b` are unchanged; the dotted `import a.b as c` form remains a clean `ParserError`, now stated as Not Implemented in `docs/GRAMMAR.md`.

## Known gaps / follow-ups
- Dotted import (`import a.b as c`) is documented as Not Implemented rather than implemented → `FINDINGS.md`.
- Multiple assignment in a module file is parsed and exported by name, but `runtime::module_bindings` still collects only single `set`/`constant` values, so a member bound by multiple assignment is not copied to an importer → `FINDINGS.md`.

## Edge-case matrix
| Row | Disposition |
|---|---|
| empty | N/A — the grammar requires at least one name and one value; `set x, y to 1` and `set x to 1, 2` cover the missing side. |
| singleton | covered — `single_assignment_still_works` and `multiple_assignment_binds_each_name`. |
| boundary | covered — two and three names. |
| out_of_bounds | N/A — no index is involved. |
| type_mismatch | N/A — assignment binds any `Value`; no declared types in this form. |
| numeric_boundary | N/A — no arithmetic is performed by the statement. |
| unicode | N/A — identifiers are tokenised by the existing lexer; no new text handling. |
| nesting_recursion | covered — swap evaluation order, plus bytecode agreement. |
| duplicate_missing_keys | covered — duplicate left-hand name refused; missing right-hand side refused. |
| malformed_input | covered — trailing commas, missing/extra values, dotted imports. |
| resource_limit | N/A — the statement adds no loops or recursion; existing call/loop limits apply. |
