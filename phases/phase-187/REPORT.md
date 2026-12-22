# Phase 187 — Add Compile-Time Escape Analysis & Scalar Replacement (SRA)

## What changed
| File | Lines | What |
|---|---|---|
| src/bytecode/sra.rs | +626 | New bytecode escape-analysis and plan builder: finds single-literal record bindings, pairs field reads/writes with finite existing-field checks, rejects escaping uses and unknown fields, rejects closure/other-block mentions even in untaken conditional branches, and emits per-instruction actions without changing `.rbc` encoding |
| src/bytecode/vm.rs | +280 −16 | Adds per-frame SRA state and scalar slots, intercepts literal key pushes/build/store and field reads/writes, falls back to dynamic access before activation, materializes active records into globals when a frame unwinds/aborts, and disables SRA for module frames |
| src/bytecode/mod.rs | +1 | Declares the `sra` module |
| tests/phase_187_escape_test.rs | +353 | Allocation-counting tests and semantic/escape/failure regression tests for SRA |
| docs/PERFORMANCE_HISTORY.md | +27 | Records measured allocation control, hardware profile, and SRA invariants |

## Tests added
| Test | Edge class covered |
|---|---|
| sra_eliminates_temporary_record_allocations | allocation elimination for non-escaping loop temporary |
| sra_preserves_field_writes_and_duplicate_keys | duplicate-key last-wins and field mutation |
| sra_materializes_the_final_record_into_the_global_binding | materialization at frame end preserves record shape |
| returned_record_escapes_and_keeps_record_semantics | return escape fallback |
| listed_record_escapes_and_keeps_record_semantics | list-store escape fallback |
| edge_closure_escape_inside_conditional_branch_disables_sra_safely | mandatory edge case: closure mention in an untaken conditional branch disables SRA safely |
| sra_field_arithmetic_failure_is_a_clean_runtime_error | type mismatch failure assertion |
| sra_preserves_unicode_field_values | unicode field value preservation |
| sra_preserves_nested_record_field_values | nested record value preservation |
| sra_empty_record_loop_eliminates_allocations | empty record literal allocation elimination |
| missing_or_added_fields_fall_back_to_a_heap_record | missing key read and dynamic field addition fallback |

## Test requirements matrix
- empty — covered by `sra_empty_record_loop_eliminates_allocations`
- singleton — covered by `sra_eliminates_temporary_record_allocations` and `sra_materializes_the_final_record_into_the_global_binding`
- boundary — covered by `sra_preserves_field_writes_and_duplicate_keys` (duplicate-key ordering and write slot boundaries)
- out_of_bounds — N/A: scalar slots are statically indexed from known literal fields; dynamic out-of-bounds/unknown-field access disqualifies the candidate and falls back, covered by `missing_or_added_fields_fall_back_to_a_heap_record`
- type_mismatch — covered by `sra_field_arithmetic_failure_is_a_clean_runtime_error`
- numeric_boundary — N/A: SRA stores/clones `Value` unchanged and performs no arithmetic of its own; numeric operators keep their existing VM behavior
- unicode — covered by `sra_preserves_unicode_field_values`
- nesting_recursion — covered by `sra_preserves_nested_record_field_values`
- duplicate_missing_keys — covered by `sra_preserves_field_writes_and_duplicate_keys` and `missing_or_added_fields_fall_back_to_a_heap_record`
- malformed_input — N/A: analysis runs only on validated compiler-produced/host-constructed chunks; malformed bytecode remains rejected by existing decoder tests
- resource_limit — N/A: no new runtime limit is added; materialization is bounded by the compile-time finite field list and SRA removes allocations

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --lib | 994 passed, 0 failed |
| cargo test --test phase_187_escape_test | 11 passed, 0 failed |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh "phase-187" | pass |

## Invariants touched
- No language surface, `.rb`/`.rbl` extension, grammar, value variants, or public error variants changed.
- Serialized `.rbc` bytecode is unchanged; SRA is a runtime frame-creation analysis over existing instructions, preserving byte-identity checks.
- Escaping records (return, list storage, closure capture, unknown/added fields, aliases) fall back to ordinary heap records with existing semantics.

## Known gaps / follow-ups
- Analysis is intentionally conservative and per-block: cross-block references, calls, try/match regions, runtime constants, and local-scope bindings disable SRA rather than attempting interprocedural or local-escape analysis.
- Only bindings initialized by one record literal with known existing fields are candidates; records gaining fields later stay on the heap.
