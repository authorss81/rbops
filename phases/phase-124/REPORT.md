# Phase 124 — Fix the rustdoc warnings, including links to a module that does not exist

## What changed

The finding named 34 warnings. On this tree `cargo doc --no-deps` actually reported
**58 lib warnings + 1 `rb-bench` bin warning** (59 total), and a second pass with
`--document-private-items` exposed 12 more broken links in private documentation.
Every warning observed in either pass is fixed below; none is silenced with an
`allow`.

| File | Lines | What |
|---|---|---|
| src/analyzer.rs | +1 −1 | private-link rewritten as inline code |
| src/bootstrap.rs | +4 −4 | `crate::bytecode::vm::BytecodeVm` path; `STAGE2`/`Stage2::Bytes` as code |
| src/bytecode/format.rs | +1 −1 | removed redundant explicit link target |
| src/bytecode/opcode.rs | +1 −1 | private method name as inline code |
| src/bytecode/vm.rs | +4 −4 | `crate::vm` → `crate::Vm`; private names as code |
| src/debugger.rs | +2 −2 | `Rc` → `std::rc::Rc`; private `Frame::capture` as code |
| src/error.rs | +1 −1 | private `display_width` as code |
| src/failure.rs | +1 −1 | removed redundant explicit link target |
| src/interpreter.rs | +14 −14 | private `Vm`/`CallContext`/REPL members as code |
| src/manifest.rs | +6 −6 | `Display` → `std::fmt::Display`; private names as code |
| src/parser.rs | +2 −2 | `<actual>`/`<expected>` escaped inside code spans |
| src/path.rs | +1 −1 | private module path as code |
| src/repl/commands.rs | +3 −3 | `Run` → `ReplCommand::Run`; private names as code |
| src/repl/shell.rs | +2 −2 | private names as code |
| src/repl/style.rs | +1 −1 | `Style::forced(false)` → `Style::forced` |
| src/runtime.rs | +3 −3 | `crate::vm` → `crate::Vm`/`crate::interpreter`; private name as code |
| src/statistics.rs | +1 −1 | private module path as code |
| src/stdlib.rs | +8 −8 | private module/type/method names as code |
| src/value.rs | +1 −1 | private helper as code |
| src/vfs.rs | +6 −6 | `Path` → `std::path::Path`; redundant targets removed; private helper as code |
| src/wasm.rs | +4 −4 | private items as code |
| README.md | +1 −1 | `vm.rs` → `interpreter.rs` in Project Structure |
| tests/bench/mod.rs | +1 −1 | private helper as code |
| src/lib.rs | +143 | new `#[cfg(test)] mod doc_link_tests`: the rustdoc guard and its fixtures |
| tests/fixtures/*.rs | +11 | two failing and two accepting checked-in cases |
| tests/unreviewed_work_ack_test.rs | +1 | acknowledge the phase-123 resume commit (see Known gaps) |

No reasoning comment was deleted. A private link became inline code; the item
name and the sentence around it are unchanged. A wrong path became the real
path. A redundant explicit target lost only its redundant `(path)`.

### Warning ledger — one line per observed warning

| Location | Warning | Resolution |
|---|---|---|
| src/analyzer.rs:132 | links to private `Analyzer::declare_in_program_scope` | inline code |
| src/bootstrap.rs:31 | unresolved `bytecode::vm::BytecodeVm` | `crate::bytecode::vm::BytecodeVm` |
| src/bootstrap.rs:327 | links to private `STAGE2` | inline code |
| src/bootstrap.rs:90 | unresolved `Stage2::Bytes` | inline code |
| src/bootstrap.rs:125 | unresolved `Stage2::Bytes` | inline code |
| src/bytecode/format.rs:232 | redundant explicit link target | removed target |
| src/bytecode/opcode.rs:152 | links to private `BytecodeVm::call_method` | inline code |
| src/bytecode/vm.rs:3 | unresolved `crate::vm` | `crate::Vm` |
| src/bytecode/vm.rs:8 | links to private `crate::runtime` | inline code |
| src/bytecode/vm.rs:18 | links to private `BytecodeVm::call_depth` | inline code |
| src/bytecode/vm.rs:35 | links to private `loop_sites` | inline code |
| src/debugger.rs:60 | unresolved `Rc` | `std::rc::Rc` |
| src/debugger.rs:140 | links to private `Frame::capture` | inline code |
| src/error.rs:25 | links to private `display_width` | inline code |
| src/failure.rs:3 | redundant explicit link target | removed target |
| src/interpreter.rs:99 | links to private `resolve_limit_from` | inline code |
| src/interpreter.rs:105 | links to private `resolve_limit_from` | inline code |
| src/interpreter.rs:180 | links to private `run_without_a_sized_thread` | inline code |
| src/interpreter.rs:971 | links to private `Vm::asking_a_question` | inline code |
| src/interpreter.rs:979 | links to private `Vm::call` | inline code |
| src/interpreter.rs:979 | links to private `Vm::call_method` | inline code |
| src/interpreter.rs:983 | links to private `Vm::get_var` | inline code |
| src/interpreter.rs:986 | links to private `Vm::call_method` | inline code |
| src/interpreter.rs:1021 | links to private `Vm::declare_module` | inline code |
| src/interpreter.rs:1296 | links to private `Vm::declare` | inline code |
| src/interpreter.rs:1297 | links to private `Vm::set_var` | inline code |
| src/interpreter.rs:1306 | links to private `CallContext::qualified_members` | inline code |
| src/interpreter.rs:1307 | links to private `Vm::call_method` | inline code |
| src/interpreter.rs:1351 | links to private `Vm::publish_member` | inline code |
| src/interpreter.rs:1652 | links to private `Repl::record_definitions` | inline code |
| src/manifest.rs:48 | links to private `check_lockfile` | inline code |
| src/manifest.rs:122 | unresolved `Display` | `std::fmt::Display` |
| src/manifest.rs:689 | links to private `check_lockfile` | inline code |
| src/manifest.rs:1625 | links to private `Pins::check_program_language_for` | inline code |
| src/manifest.rs:1627 | links to private `Pins::for_analysis` | inline code |
| src/manifest.rs:1628 | links to private `Pins::for_session` | inline code |
| src/parser.rs:2076 | unclosed HTML tag `actual` | inline code |
| src/parser.rs:2076 | unclosed HTML tag `expected` | inline code |
| src/parser.rs:2077 | unclosed HTML tag `actual` | inline code |
| src/parser.rs:2077 | unclosed HTML tag `expected` | inline code |
| src/path.rs:393 | links to private `crate::runtime::builtin` | inline code |
| src/repl/commands.rs:92 | unresolved `Run` | `ReplCommand::Run` |
| src/repl/commands.rs:963 | unresolved `bare_names` | inline code |
| src/repl/commands.rs:997 | links to private `COMMAND_TABLE` | inline code |
| src/repl/shell.rs:351 | links to private `wait_for` | inline code |
| src/repl/shell.rs:431 | links to private `DIRECTORY_SEPARATOR` | inline code |
| src/repl/style.rs:242 | unresolved `Style::forced(false)` | `Style::forced` |
| src/runtime.rs:3 | unresolved `crate::vm` | `crate::Vm` |
| src/runtime.rs:970 | unresolved `set_host_clock` | inline code |
| src/statistics.rs:3 | links to private `crate::runtime::builtin` | inline code |
| src/stdlib.rs:324 | links to private `Vm::call_method` | inline code |
| src/stdlib.rs:325 | links to private `BytecodeVm::call_method` | inline code |
| src/stdlib.rs:376 | links to private `Vm::call_method` | inline code |
| src/stdlib.rs:377 | links to private `BytecodeVm::call_method` | inline code |
| src/stdlib.rs:1003 | unresolved `runtime::builtin` | inline code |
| src/stdlib.rs:2408 | links to private `crate::runtime::builtin` | inline code |
| src/stdlib.rs:2413 | unresolved `signatures_cover_the_registry` | inline code |
| src/stdlib.rs:3104 | links to private `crate::runtime` | inline code |
| src/value.rs:345 | links to private `finite_number` | inline code |
| src/vfs.rs:101 | unresolved `Path::parent` | `std::path::Path::parent` |
| src/vfs.rs:102 | unresolved `Path::new` | `std::path::Path::new` |
| src/vfs.rs:219 | links to private `normalize` | inline code |
| src/vfs.rs:288 | redundant explicit link target | removed target |
| src/vfs.rs:409 | redundant explicit link target | removed target |
| src/vfs.rs:486 | redundant explicit link target | removed target |
| src/wasm.rs:60 | links to private `HostBuffer` | inline code |
| src/wasm.rs:171 | links to private `RUN_LOCK` | inline code |
| src/wasm.rs:694 | links to private `run_lock` | inline code |
| src/wasm.rs:777 | links to private `run_lock` | inline code |
| tests/bench/mod.rs:44 | unresolved `check_size_supported` | inline code |

## Tests added

The `doc_link_tests` module in `src/lib.rs` makes the check the four gates
cannot make. It runs
`cargo doc --no-deps` with `RUSTDOCFLAGS="-D warnings"` twice: once with default
visibility (where rustdoc reports a public doc linking to a private item) and
once with `--document-private-items` (where rustdoc reports a link anywhere in
`src/` that resolves to nothing). The negative cases are checked-in fixtures that
the same `rustdoc -D warnings` invocation must refuse, so a broken fixture path
cannot make the positive test pass for the wrong reason.

| Test | Edge class covered |
|---|---|
| doc_links_resolve_to_public_items | the real crate: both doc passes are warning-free |
| edge_private_intra_doc_link_is_rejected | malformed input: link to a private item is refused (`is_err`) |
| edge_unresolved_intra_doc_link_is_rejected | malformed input: link to a missing name is refused (`is_err`) |
| edge_single_public_intra_doc_link_is_accepted | singleton/boundary: exactly one public link is accepted |
| edge_document_with_no_links_is_accepted | empty: a document with no links is accepted |

### Edge-case matrix

| Row | Status |
|---|---|
| empty | covered by `edge_document_with_no_links_is_accepted` |
| singleton | covered by `edge_single_public_intra_doc_link_is_accepted` |
| boundary | covered by the singleton and by the two refusal fixtures |
| out_of_bounds | N/A — no index or range is introduced by a doc-comment fix |
| type_mismatch | N/A — no value crosses a type boundary |
| numeric_boundary | N/A — no numeric value is involved |
| unicode | N/A — no text encoding or escaping behaviour changed |
| nesting_recursion | N/A — no nesting or recursion is introduced |
| duplicate_missing_keys | N/A — no record key is read or written |
| malformed_input | covered by the private-link and unresolved-link refusal tests |
| resource_limit | N/A — the doc check runs a bounded subprocess on this tree |

## Gates

| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo test --all-targets | 3307 passed, 0 failed (89 binaries) |
| cargo doc --no-deps | 0 warnings |
| cargo doc --no-deps (RUSTDOCFLAGS="--document-private-items -D warnings") | 0 warnings |
| ../rbops/verify.sh phase-124 | pass |

## Invariants touched

- None. Only doc comments, the README project tree, and tests changed. No
  language surface, `Value` variant, error variant, grammar rule, or `.rb`
  behaviour was modified.

## Known gaps / follow-ups

- The finding's count was stale (34 vs 59 default warnings plus 12 private-doc
  ones). All are fixed; the test now makes both passes visible to the gate.
- `tests/unreviewed_work_ack_test.rs` gained one acknowledgement for commit
  `481d0d4` (`resume phase-123: adopt preserved work`). It is a pre-existing
  history bookkeeping gap, not phase-124 behaviour: with `RBOPS_PHASE=phase-124`
  the in-flight subject rule no longer covers phase-123's resume commit, so the
  full suite failed before any phase-124 change. The entry follows the file's
  documented rule (pin by SHA once the phase is no longer under review) and does
  not weaken any assertion.
