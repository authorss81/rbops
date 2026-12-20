# Phase 176 — Audit Unwinding Integrity Across Deep Nesting & Parser Recursion Limits

## Reproduced finding
A failure thrown inside a `catch` body skipped the sibling `finally` on both
engines, and the bytecode VM then handed the failure to an outer `catch` before
the inner `finally` ran.

Smallest command that showed it:

```
$ ./target/debug/rb run ./target/tmp/phase176/catch_fail.rb
# program:
#   try
#       set bad to 1 + "one"
#   catch error
#       set bad to 1 / 0
#   finally
#       say "cleanup"
#   end
Error: RuntimeError: Division by zero
# "cleanup" was never printed
```

The tree-walking VM propagated `run_catch_body(...)?` before calling
`run_finally_body`, and the bytecode VM propagated `run_catch(...)?` before
calling `run_finally`. A failure from a `catch` body therefore escaped past its
own `finally`. On the bytecode VM, once `finally` was made to run, the failure
from the catch body was also offered to an enclosing handler before the inner
`finally`, printing `cof` instead of `cfo`.

## What changed
| File | Lines | What |
|---|---|---|
| src/interpreter.rs | +14 −1 | `Statement::Try`: when `run_catch_body` fails, run `run_finally_body` first; propagate the catch failure unless the cleanup itself failed or an abrupt exit (`break`/`skip`/`return`) was recorded. |
| src/bytecode/vm.rs | +67 −7 | `handle_failure` now runs the sibling `finally` even when `run_catch` fails: a cleanup failure replaces the catch failure, an abrupt cleanup exit drops it, and a normal cleanup re-offers the catch failure to enclosing handlers. Added `handler_floor` / `guard_floor` so enclosing handlers and `might fail` guards are not consulted while the current `try`'s catch/finally bodies are still unwinding, while inner handlers and guards still work. |
| tests/unwind_integrity_test.rs | +229 −0 | New differential suite running every scenario on both the tree-walking and bytecode engines. |

## Tests added
| Test | Edge class covered |
|---|---|
| edge_a_failing_catch_still_runs_the_finally_on_both_engines | failure/ordering — catch failure runs inner `finally` before outer `catch` (`cfo`) |
| edge_a_failing_catch_without_outer_handler_runs_finally_before_the_error | failure — no outer handler: `finally` output precedes the reported `Division by zero` error on both engines |
| edge_a_failing_finally_after_a_failing_catch_replaces_it | failure/chaining — failure in `finally` masks the catch body's failure |
| edge_a_return_in_finally_after_a_failing_catch_overrides_the_failure | resource/abrupt exit — `give back` in `finally` overrides the pending catch failure |
| edge_a_break_in_finally_after_a_failing_catch_drops_the_failure | resource/abrupt exit — `break` in `finally` drops the pending catch failure and leaves the loop once |
| edge_deeply_nested_try_finally_unwinds_a_failing_catch_in_order | nesting — 30 nested `try`/`finally` layers unwind inside-out before the outer catch |
| edge_try_nesting_past_the_parser_limit_is_a_clean_error | out of bounds — nesting past `MAX_BLOCK_DEPTH` returns a clean `Error::Parser`, not a stack overflow |

Edge-case matrix rows:
- empty — N/A: control-flow unwinding has no empty collection/text input; empty bodies are covered by existing `return_unwind_test.rs` and `loop_control_test.rs`
- singleton / boundary — covered by `edge_a_failing_catch_still_runs_the_finally_on_both_engines` (single catch/finally pair) and `edge_a_failing_catch_without_outer_handler_runs_finally_before_the_error`
- out_of_bounds — covered by `edge_try_nesting_past_the_parser_limit_is_a_clean_error` (nesting past the enforced block limit)
- type_mismatch — N/A: no new typed API; failures are runtime `Division by zero` and `Cannot add non-numbers` already produced by the existing runtime
- numeric boundary — N/A: no numeric coercion introduced; `1 / 0` is used only to raise a runtime failure
- unicode — N/A: no text processing added
- nesting / recursion — covered by `edge_deeply_nested_try_finally_unwinds_a_failing_catch_in_order` (30 nested layers)
- duplicate / missing keys — N/A: no records involved
- malformed input — covered by `edge_try_nesting_past_the_parser_limit_is_a_clean_error` (malformed over-nested source rejected cleanly)
- resource / state — covered by `edge_a_return_in_finally_after_a_failing_catch_overrides_the_failure` and `edge_a_break_in_finally_after_a_failing_catch_drops_the_failure` (abrupt exit from cleanup)

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --lib | 879 passed, 0 failed |
| cargo test --test unwind_integrity_test | 7 passed, 0 failed |
| cargo test --test return_unwind_test --test loop_control_test --test parser_hardening_test --test bytecode_vm_test | pass, 0 failed |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh "phase-176" | PASS |

## Invariants touched
- None. Language syntax, values, error types, and existing `finally` semantics are unchanged; the fix makes both engines obey the documented rule that `finally` runs however its `try` region is left.

## Known gaps / follow-ups
- None.
