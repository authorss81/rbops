# Phase 166 — Add Gradual Type Annotations & Opt-In Static Type-Check Gate

## What changed

| File | Lines | What |
|---|---|---|
| src/parser.rs | +301 −8 | Parses optional `: <type>` annotations on `set`, `constant`, parameters, returns and `has` fields; `Program.annotations` carries them as erased metadata keyed by statement span; `TypeExpr` covers `number`, `text`, `yes/no`, `nothing`, `anything`, `list of <type>` and `A or B`; type nesting is bounded by the parser's 64-level guard and function-literal parameters still refuse annotations. |
| src/analyzer.rs | +360 −7 | Loads program annotations, infers shallow concrete/unknown types, and reports contradictory bindings, constants, fields, arguments and returns as spanned `AnalyzerError`s with named declared/actual types; an unknown type or unannotated value stays silent (gradual compatibility). |
| src/formatter.rs | +48 −5 | Retains and renders annotation metadata for bindings, constants, parameters, returns and fields so `rb format` does not erase type checks. |
| SPEC.md | +29 −29 | Documents the implemented colon annotations and their gradual/optional/list vocabulary while keeping the still-refused `record of`/`object`/`function`/generic/`as` forms marked Not Implemented. |
| docs/GRAMMAR.md | +45 −48 | Updates §2.1, §4.1, §4.5 and §4.6 to describe the implemented annotated forms and keep Not Implemented notes only on the still-refused productions. |
| src/interpreter.rs, src/bytecode/vm.rs, src/testing/harness.rs | +6 −1 | Add the empty `annotations` field to existing `Program` construction sites; runtime bytecode/execution is unchanged for unannotated programs. |
| tests/gradual_type_annotation_test.rs | +601 | New suite covering annotated bindings/constants/parameters/returns/fields/methods, union and optional annotations, generic lists, gradual unknown coercion, dynamic-program parity, formatter preservation, malformed syntax and deep-type resource bound. |
| tests/type_annotation_test.rs | +351 −433 | Rewritten as the implementation's contract test, as SPEC.md's own note requires when the annotation implementation lands: implemented forms now run/check, malformed and still-unimplemented forms remain refused, and the document markers are pinned. |
| tests/keyword_reservation_test.rs, tests/doc_blocks_*.txt | +49 −39 | Updates grammar-conformance samples and documentation-block line registries for the edited SPEC.md/GRAMMAR.md sections. |
| tests/bytecode_test.rs, tests/numeric_edge_test.rs | +8 −2 | Adds the empty `annotations` field to direct `Program` literals. |

## Tests added

| Test | Edge class covered |
|---|---|
| `annotated_binding_with_a_contradicting_value_is_rejected` | type mismatch; analyzer error with span |
| `edge_a_reassignment_to_a_declared_binding_is_checked` | type mismatch on rebinding |
| `edge_union_and_optional_annotations_accept_each_member_and_reject_others` | union/optional annotations, empty text, zero boundary |
| `edge_generic_list_annotations_check_element_types` | generic and nested lists, empty list, mixed unknown elements, type mismatch |
| `edge_gradual_unknown_coerces_without_a_false_diagnostic` | gradual unknown (unannotated name, call, record lookup, index, `anything`), `nothing` boundary |
| `dynamic_programs_without_annotations_behave_identically` | dynamic compatibility with no annotations |
| `annotated_runtime_values_are_unchanged` | annotations erased at runtime |
| `edge_parameter_contradiction_names_the_argument_and_points_at_parameter` | argument contradiction at call site with parameter span; singleton/second argument indexing |
| `edge_parameter_annotations_flow_into_the_body` | parameter type flows into body; reassignment contradiction |
| `edge_return_contradiction_points_at_return_annotation` | `give back`/`return` contradictions; union-compatible and unknown returns |
| `edge_constant_annotation_is_checked` | constant annotation contradiction and union constant |
| `edge_field_annotation_checks_default_and_assignment` | field default and `set Object.x` contradictions |
| `edge_method_annotations_are_checked` | method argument and return contradictions |
| `edge_function_literal_parameters_still_refuse_annotations` | malformed parameter annotation on literals |
| `edge_malformed_annotations_return_errors` | malformed/doubled/missing annotations on all hosts |
| `edge_type_words_outside_an_annotation_stay_ordinary_names` | type words remain non-reserved identifiers |
| `edge_deeply_nested_list_annotation_is_reported_not_overflowed` | nesting/resource limit guard |
| `edge_formatter_preserves_annotations_and_their_checking` | formatter round-trip/idempotence and preservation of checks |
| `edge_an_annotation_on_a_later_line_reports_its_own_line` | span line/column on later-line contradictions |
| `edge_annotations_work_with_crlf_line_endings` | CRLF line endings, malformed refusal |
| `edge_annotation_on_a_unicode_identifier_is_checked` | Unicode identifier > span/type mismatch |
| `edge_the_bare_form_of_every_annotated_declaration_still_runs` | unannotated declaration parity |
| `edge_annotation_absent_present_malformed_and_doubled_on_all_five_hosts` | absent/present/malformed/doubled matrix on all five hosts |
| `every_unimplemented_type_declaration_is_still_refused` | malformed/unimplemented syntax refusals |
| `edge_the_complex_type_examples_are_refused_exactly_as_spec_says` | documented refusal messages and columns |
| `edge_a_binder_shadows_an_outer_annotation` | loop/catch binder shadowing an outer annotation; outer annotation still enforced without a shadow |
| `edge_a_union_typed_value_is_not_admitted_by_a_narrower_declaration` | value-side union requires every member; widening still accepted |
| `edge_field_assignment_through_this_is_checked` | in-method `set this.x` field assignment checked against `has` annotation |

Mandatory edge-case matrix coverage:
- empty — covered by empty list and empty text annotations.
- singleton — covered by single-element lists and one-argument calls.
- boundary — covered by `nothing` where admitted, zero, and named type boundaries.
- out_of_bounds — N/A: annotations do not alter runtime indexing; existing index bounds tests cover it.
- type_mismatch — covered by binding, constant, field, argument and return contradictions.
- numeric_boundary — N/A: annotations check value kinds, not numeric ranges; numeric edge tests are unchanged.
- unicode — covered by the Unicode identifier annotation test and CRLF test.
- nesting_recursion — covered by nested `list of list of` and the deep-list nesting guard.
- duplicate_missing_keys — covered by doubled and missing-type annotation refusals; record key rules are unchanged.
- malformed_input — covered by malformed/doubled annotation matrix and the dedicated malformed test.
- resource_limit — covered by the 64-level type-annotation nesting bound.

## Gates

| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --lib | 853 passed, 0 failed, 0 ignored |
| cargo test --test gradual_type_annotation_test | 21 passed, 0 failed, 0 ignored |
| cargo test --test type_annotation_test | 18 passed, 0 failed, 0 ignored |
| cargo test --test formatter_test | 77 passed, 0 failed, 0 ignored |
| cargo test --test keyword_reservation_test | 47 passed, 0 failed, 0 ignored |
| cargo test --test doc_blocks_test | 30 passed, 0 failed, 0 ignored |
| cargo test --test tooling_grammar_test | 185 passed, 0 failed, 0 ignored |
| cargo test --test parser_hardening_test | 24 passed, 0 failed, 0 ignored |
| cargo test --test numeric_edge_test | 23 passed, 0 failed, 0 ignored |
| cargo test --test doc_test | 20 passed, 0 failed, 0 ignored |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh "phase-166" | pass |

## Invariants touched

- No runtime invariant changed: `Program.annotations` is erased static metadata and unannotated programs behave identically.
- `set`, `to … end`, `constant`, `object`/`has`, error variants and existing tests in `tests/` remain compatible; the tests that explicitly pinned the old "annotations are Not implemented" state were rewritten as directed by SPEC.md's own note.

## Known gaps / follow-ups

- `record of`, `object`, `function`, generic `name of …`, `needs`/`gives`, the `as` spelling and `identifier of type` parameters remain Not Implemented and are still marked so in SPEC.md and docs/GRAMMAR.md.
- Type checking is deliberately gradual/shallow: unannotated values, calls without return annotations and property/index/lookup results infer `anything`, so contradictions those expressions hide are not reported; richer inference is a future phase.
- Runtime values are not enforced against annotations; the gate is static (`rb run` executes the value the program wrote).
