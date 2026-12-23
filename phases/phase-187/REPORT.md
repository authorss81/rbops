# Phase 187 — Add Compile-Time Escape Analysis & Scalar Replacement (SRA)

## What changed
| File | Lines | What |
|---|---|---|
| src/bytecode/sra.rs | +788 | New bytecode escape-analysis and plan builder: finds single-literal record bindings, pairs field reads/writes with finite existing-field checks, rejects escaping uses and unknown fields, rejects closure/other-block mentions even in untaken conditional branches, rejects multiple-assignment store runs, rejects jumps into the literal region or any planned action offset, rejects plans that place an action at a loop's computed `exit` for indirect `break` transfers using the shared `format::loop_sites` helper, merges multi-candidate actions through a conflict-checked helper, and emits per-instruction actions without changing `.rbc` encoding |
| src/bytecode/format.rs | +104 | Exposes the shared `LoopSite` and `loop_sites` helper so the VM and escape analysis derive loop boundaries from the same computation |
| src/bytecode/vm.rs | +466 −123 | Adds per-frame SRA state and scalar slots, caches `Arc<SraPlan>` per `(chunk, path)` across frames, activates candidates only at the skipped `STORE` when runtime `store_target` resolves to a global (materializing into the resolved local target and staying inactive otherwise), intercepts literal key pushes/build/store and field reads/writes, falls back to dynamic access before activation, materializes active records through their resolved target when a frame unwinds/aborts, disables SRA for module frames, and leaves scalar-replaced reads uncounted by the heap inline cache |
| src/bytecode/mod.rs | +1 | Declares the `sra` module |
| tests/phase_187_escape_test.rs | +1241 | Allocation-counting tests (against forced-heap same-loop baselines, including active field-write interception) and semantic/escape/failure regression tests for SRA, plus Function/Test/Method frames, inactive fallback, multiple-assignment rollback, empty-record materialization, inline-cache accounting, break/skip with active scalars, two independent candidates in one block, imported-module local-target binding parity, and boundary regression coverage |
| docs/PERFORMANCE_HISTORY.md | +38 | Records measured allocation control, hardware profile, and SRA invariants |

## Tests added
| Test | Edge class covered |
|---|---|
| sra_eliminates_temporary_record_allocations | allocation elimination for non-escaping loop temporary |
| sra_preserves_field_writes_and_duplicate_keys | duplicate-key last-wins and field mutation |
| sra_eliminates_field_write_loop_allocations | allocation elimination proves active `WriteLoad`/`WriteProperty` interception for a field-writing loop |
| sra_materializes_the_final_record_into_the_global_binding | materialization at frame end preserves record shape |
| returned_record_escapes_and_keeps_record_semantics | return escape fallback |
| listed_record_escapes_and_keeps_record_semantics | list-store escape fallback |
| edge_closure_escape_inside_conditional_branch_disables_sra_safely | mandatory edge case: closure mention in an untaken conditional branch disables SRA safely |
| sra_field_arithmetic_failure_is_a_clean_runtime_error | type mismatch failure assertion |
| sra_preserves_unicode_field_values | unicode field value preservation |
| sra_preserves_nested_record_field_values | nested record value preservation |
| sra_empty_record_loop_eliminates_allocations | empty record literal allocation elimination |
| missing_or_added_fields_fall_back_to_a_heap_record | missing key read and dynamic field addition fallback |
| edge_sra_inline_cache_accounting_matches_record_reads | scalar-replaced property reads keep per-site cache hit/miss accounting |
| edge_sra_empty_singleton_and_boundary_fields_keep_values | empty, singleton, and boundary field reads preserve values |
| edge_sra_property_on_nested_scalar_number_fails_cleanly | type mismatch failure assertion on scalar field chain |
| edge_sra_duplicate_keys_and_reinitialization_keep_last_wins | duplicate-key last-wins across scalar-replacement reinitialization |
| edge_sra_repeated_function_calls_share_inline_cache_sites | persistent per-site inline-cache accounting across repeated Function calls |
| edge_sra_active_in_function_frame_failure | active Function frame materializes on failure unwind |
| edge_sra_active_plan_in_test_frame_materializes | active Test frame scalar replacement and materialization |
| edge_sra_inactive_write_before_literal_falls_back | read/write before an untaken literal branch keeps heap behavior |
| edge_sra_multiple_assignment_tail_falls_back | multiple-assignment tail/head refusal rolls back without SRA publication |
| edge_sra_empty_record_materializes | active empty record materializes with empty-record shape |
| edge_sra_active_plan_in_method_frame_materializes | active Method frame scalar replacement and materialization |
| edge_sra_mixed_inactive_active_reads_only_count_heap_accesses | inactive heap read and active scalar-replaced read at one site keep counters honest |
| edge_sra_loop_variable_binding_is_not_promoted_to_global | `for each` turn variable binding is rejected as a candidate and stays on the heap without leaking to globals |
| edge_sra_loop_variable_shadowing_preserves_global_binding | loop variable shadowing stays on the heap and preserves an outer global record |
| edge_sra_break_after_active_write_materializes | `break` after an active scalar field write preserves results and materializes the final record |
| edge_sra_skip_reenters_loop_top_with_active_scalar | `skip` re-enters the loop top with active scalar state intact |
| sra_two_candidates_in_one_block_materialize_both | two independent candidates in one block merge into one plan and both materialize |
| edge_sra_conflicting_planned_actions_are_rejected | unit test: action merge rejects overlapping planned actions without overwriting the existing action |
| edge_sra_loop_exit_action_rejects_plan | unit test: a loop `exit` landing on a planned action is rejected because `break` enters it indirectly |
| edge_sra_global_function_called_from_imported_module_binds_like_plain_store | global function called from an imported module writes through `store_target` like an ordinary `set`, preserving caller-local binding and globals |
| edge_sra_materializes_into_a_local_store_target_and_stays_inactive | unit test: skipped `STORE` resolving to a local target materializes there and stays inactive without publishing to globals |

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
- malformed_input — covered by rejecting jumps into the literal region or any planned action offset, including loop `exit` targets reachable by indirect `break` transfers in `sra.rs` using the shared `format::loop_sites` discovery; malformed bytecode remains rejected by existing decoder tests
- resource_limit — N/A: no new runtime limit is added; materialization is bounded by the compile-time finite field list and SRA removes allocations

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test (preflight fast suites: `--lib --bins` plus all fast integration tests) | 4600 passed, 0 failed |
| cargo test --lib | 1001 passed, 0 failed |
| cargo test --test phase_187_escape_test | 30 passed, 0 failed |
| cargo test --test phase_151_inline_cache_test | 8 passed, 0 failed |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh "phase-187" | pass (preflight clean; full gate runs after completion) |

## Invariants touched
- No language surface, `.rb`/`.rbl` extension, grammar, value variants, or public error variants changed.
- Serialized `.rbc` bytecode is unchanged; SRA is a runtime frame-creation analysis over existing instructions, preserving byte-identity checks.
- Escaping records (return, list storage, closure capture, unknown/added fields, aliases) fall back to ordinary heap records with existing semantics.

## Known gaps / follow-ups
- Analysis is intentionally conservative and per-block: cross-block references, calls, try/match regions, runtime constants, and local-scope bindings at frame entry disable SRA. Any additional `STORE` or mention of a candidate name in the block — including a `for each` turn variable's binding `STORE` that shadows it — rejects the candidate, so that block stays on heap records; at runtime `SkipStore` still checks the resolved `store_target`, materializing into a local target and staying inactive when one applies.
- Only bindings initialized by one record literal with known existing fields are candidates; records gaining fields later stay on the heap.
- Property access inside a loop that does not also contain the candidate's literal stays on the heap so long-lived records keep their inline-cache fast path.
- `SkipStore` activates only when runtime `store_target` resolves to a global; otherwise it materializes the literal into that resolved local target and stays inactive, and an out-of-range candidate index is still reported.
- Loop `exit` offsets are checked against every planned action because indirect `break` transfers do not encode the destination; `top` and `while` exits are already encoded jump operands rejected by the jump-target check, and loop discovery is shared through `format::loop_sites`.
