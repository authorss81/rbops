# Phase 215 — Register-Allocated Hot JIT Loops, Hoisted Step/Cap Guards & Multi-Block/Recursive Call JIT

## What changed
| File | Lines | What |
|---|---|---|
| src/bytecode/ir.rs | +7 −1 | Added `IrOp::Parameter(u32)` for helper parameter reads, updated verification operand/definition counts and IR operand enumeration |
| src/bytecode/jit.rs | +1067 −76 | Added callee-saved register allocation for the two hottest `Load`/`Store` variable slots, epilogue flushing for OSR/deopt parity, inlined `Store` constant-flag fast path, inline step/loop-turn guards with exact `Limit` fallback, inline truthiness/boolean/integer comparison paths, and multi-block pure recursive native/portable helper lowering, argument slots, call-depth enforcement and AOT `CallDepth` relocation support |
| tests/phase_215_jit_register_loops_test.rs | +606 | Added 16 target tests covering native/portable/bytecode parity, hoisted guards, exact limit errors and boundary progress, recursive helpers (sibling depth release and text/float/bool/nothing argument/return values), AOT reload, truthiness, register-mapped variables and failure paths |
| docs/PERFORMANCE_HISTORY.md | +28 | Added Phase 215 cumulative row and detailed same-machine benchmark report with hardware profile, fixed-point proof and follow-up gap |

## Tests added
| Test | Edge class covered |
|---|---|
| recursive_fib_24_runs_on_native_jit_with_vm_parity | Recursive multi-block native helper execution, exact output/value parity and numeric fast-path hits |
| tight_int_loop_hoists_step_and_loop_guards_without_abi_calls | Hot integer loop parity and zero runtime ABI trampoline calls on both backends |
| edge_step_limit_matches_vm_after_guard_hoisting | Failure assertion: exact step-budget `Limit` message/label parity after guard hoisting |
| edge_step_limit_boundary_matches_vm_progress | Boundary: scans step budgets around the exact completion threshold, pinning `Ok`/`Err` and output/value parity across both backends |
| edge_loop_cap_matches_vm_after_guard_hoisting | Failure assertion: exact per-loop iteration cap `Limit` message/label parity after guard hoisting |
| edge_loop_cap_boundary_matches_vm_progress | Boundary: asserts 7 iterations fail while 8 complete with exact output, plus parity across the cap scan |
| edge_impure_recursive_function_is_rejected | Failure assertion: impure recursive function is refused with `UnsupportedOperation` |
| edge_recursive_two_argument_helper_matches_vm | Recursive helper with two parameters and accumulator recursion |
| edge_recursive_helper_supports_unused_parameter | Recursive helper with an unused parameter slot |
| edge_recursive_call_depth_limit_matches_vm | Failure assertion: native/portable helper call-depth cap matches the VM `Limit` error exactly |
| edge_sibling_recursive_helper_calls_release_call_depth | Resource/state: ten sibling depth-3 recursive helper calls fit a call-depth cap of 6, pinning decrement on return |
| edge_recursive_helpers_preserve_text_float_bool_and_nothing_values | Type/Unicode: recursive helpers pass and return text (`héllo`, empty, `✓`), float, yes/no and `nothing` with native/portable/bytecode parity |
| edge_truthy_int_bool_float_and_boxed_values_match_vm | Truthiness for empty/nonempty text, `0`/`1` ints, yes/no bools, `0.0` float and boxed/list fallback parity |
| edge_aot_reload_recursive_helper_matches_vm | AOT relocation reload of a recursive helper with parity and numeric fast-path hits |
| edge_register_mapped_loop_with_three_variables_matches_vm | Three live loop variables (two register-mapped, one memory-backed) with post-loop reads |
| edge_register_mapped_constant_rebinding_matches_vm | Failure assertion: constant rebinding in a loop-capable program reports the exact VM error on both backends |

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --lib | 1135 passed, 0 failed, 0 ignored |
| cargo test --test phase_215_jit_register_loops_test | 16 passed, 0 failed |
| cargo test --test phase_192_native_jit_test | 28 passed, 0 failed |
| cargo test --test phase_193_osr_deopt_test | 20 passed, 0 failed |
| cargo test --test phase_209_jit_expansion_test | 30 passed, 0 failed |
| cargo test --test phase_210_aot_native_test | 12 passed, 0 failed |
| cargo test --test phase_213_default_engine_test | 27 passed, 0 failed |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh "phase-215" | pass (diff/report/test-policy checks; build/test gates skipped under preflight) |

## Details
- **Same-machine control**: baseline binary built from commit `94774f8` and the phase-215 working tree, both on AMD EPYC 9V74 (4 vCPU visible), Linux 7.0.0-1024-azure x86_64, `rustc 1.101.0`, debug profile. `scripts/bench_vs_rust.py --runs 3` medians:
  - `tight_int_loop`: `rb run` 0.6904 s → 0.0207 s; AOT 0.7103 s → 0.0306 s (23.21× AOT speedup, 41.8× vs `rustc -O`).
  - `call_loop_500k`: `rb run` 0.3607 s → 0.0238 s; AOT 0.3660 s → 0.0262 s (13.97× AOT speedup, 17.1× vs `rustc -O`).
  - `fib_24`: AOT 1.3720 s → 0.0240 s (57.17× speedup, 27.4× vs `rustc -O`); default `rb run` 1.3661 s → 1.3846 s is unchanged because recursive fib has no loop for OSR tiering.
  - `list_sum_50k`: unchanged 3.39 s / 3.37 s, outside this phase and still on the list-builtin fallback.
- **Exact outputs**: `499999500000`, `500000`, `46368`, and `1249975000` verified by the benchmark script on every timed run.
- **Bytecode fixed point**: `rb compile` of all three target programs from baseline and phase-215 binaries compare byte-identical (`cmp` exit 0).
- **Guard semantics**: step-budget, loop-cap and call-depth failures preserve the exact VM label, message and source span; the tight integer loop records `runtime_calls == 0` on the native backend. Inline step/iteration/call-depth comparisons use unsigned `jb` so limits at or above `2^63` keep the fast path instead of degrading into the runtime trampoline.
- **Edge-case matrix notes**: empty/singleton/unbound variable behavior covered by existing phase-192/193 suites and constant-rebinding/short-circuit truthiness tests; Unicode, duplicate keys and malformed input are N/A because lexer/parser/record semantics were not changed; recursion/resource limits are covered by recursive helper and call-depth tests.

## Invariants touched
- Added internal/public IR variant `IrOp::Parameter(u32)` for helper parameter reads; all existing IR verification and operand enumeration paths updated. No `.rb`/`.rbl` syntax, `Value` variants, `Error` variants, English grammar, `to … end`, or `say` semantics changed.
- Native register mapping uses callee-saved `RBP`/`R12` with helper/runtime call preservation and epilogue flush, preserving OSR/deopt and error-path variable visibility.
- Bytecode output for target programs is unchanged (byte-identical fixed point).

## Known gaps / follow-ups
- The AOT / `rustc -O` gap narrowed substantially (1014× / 244× / 1524× baseline to 41.8× / 17.1× / 27.4×) but has not yet reached the `<10×` target; further guard batching/chunked step accounting and additional register allocation remain follow-ups.
- Default `rb run fib_24` does not tier recursively called functions without loops; only `rb build --native`/explicit native JIT executes it natively.
- `list_sum_50k` remains on the list-builtin fallback and is unchanged by this phase.
- Recursive native helper subset rejects loops and impure operations by design.
