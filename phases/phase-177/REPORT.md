# Phase 177 — Streaming Buffered File Reader & Lazy Line Iterators

## What changed
| File | Lines | What |
|---|---|---|
| src/vfs.rs | +114 −4 | Shared `next_streamed_line` (using `BufRead::read_until(b'\n')`, stripping `\n` then a preceding `\r` so lone `\r` is kept), `read_lines` for `files.lines`, and `LineReader`/`open_lines` for both the native filesystem and the in-memory VFS. Both readers decode line by line, so `files.lines` and streaming agree by construction. |
| src/stream.rs | +400 | New reader-handle registry: opaque record handles carrying `kind`, `id`, `token` and `path`, with `open_lines` / `next_line` / `close`; a 64-reader open bound; finished and closed handles refused by name; ids never reused and finished records bounded to the most recent 1024. The serial is 128 random bits from `getrandom` (hex), not derived from the id, so a hand-built record cannot name a live reader. The table is thread-local with an explicit `reset()` hook called at program/session boundaries. |
| src/runtime.rs | +10 −6 | Dispatches `files_open_lines`, `files_next_line` and `files_close`; `files_lines` now calls `vfs::read_lines` instead of reading a whole file into one `String` and splitting it. |
| src/stdlib.rs | +34 | Registers the three `files` members, flat builtin names, signatures and effectful entries. |
| src/capability.rs | +8 | `files_open_lines` requires `Need::Read(0)` like `files_lines`; `files_next_line` and `files_close` are listed as unguarded-effectful with a note that the path authority was checked at open. |
| src/lib.rs | +1 | Declares `mod stream;`. |
| tests/phase_177_streaming_files_test.rs | +451 | Nine integration tests through both engines: mixed line endings, empty files, 2 MiB file, invalid UTF-8, missing file, forged/closed handles, 100 sequential walks, BOM/unicode/lone CR, and non-text paths. |
| tests/stdlib_module_docs_test.rs | +39 | Adds answerable rows for the three new registered builtins required by the registry-surface audit. |
| README.md, SPEC.md | +18 | Document `files.open_lines`, `files.next_line` and `files.close`; renumber the affected documentation block citations. |
| SURVEY.md, tests/doc_blocks_*.txt | ± | Reconcile the builtin/member inventory counts and the line citations moved by this phase's additions. |
| src/repl/mod.rs, src/repl/completer.rs, src/repl/editor.rs, src/repl/history.rs | test helpers + reset hooks | Resumed gate fix: per-test scratch paths under `target/tmp` now include the process id as well as the in-process serial, so two concurrent `cargo test` processes in one checkout cannot remove or share each other's scratch directories (which failed `repl::tests::onboarding::edge_a_block_the_editor_saved_past_the_session_limit_is_refused` on the previous gate run). `Repl::new` and `Repl::reset_session` call `stream::reset()` so a session that leaks readers releases them on `:reset`. |
| src/interpreter.rs, src/bytecode/vm.rs | +14 | Program-boundary reader reset: the inline wasm path resets `stream` at the start of a program, and `BytecodeVm::new` / `new_in` / `new_in_with_profile` reset it for a new program VM (the REPL's `new_session_in` deliberately does not, so session handles live across lines). |
| src/random.rs | +32 (new) | Host random source split by target: native `getrandom::fill`, wasm32 import `redblue_host.random_fill` with an error result instead of a guessable fallback. `src/stream.rs` reader serials and `src/runtime.rs` UUID generation call it. |
| Cargo.toml, Cargo.lock | ± | Target-gate `getrandom` to non-wasm targets; disable `rustyline` default features (keeps `custom-bindings` and `with-file-history`, drops the wasm-broken `home` via `with-dirs`); drop `uuid`'s unused `v4` feature so wasm does not pull a second `getrandom`. |
| wasm/redblue.js, wasm/README.md | +60 −~12 | Default wasm import object now supplies `redblue_host.random_fill` from `crypto.getRandomValues` in 64 KiB chunks against the module's exported memory, returning a nonzero status when the host has no crypto source; other wasm-bindgen stubs unchanged. |
| src/vfs.rs (memory VFS), build.rs, src/runtime.rs, src/upgrade.rs, src/wasm.rs | ± | In-memory files are shared `Arc<Mutex<Vec<u8>>>` buffers so open readers follow live rewrites/appends and survive unlink/copy like descriptors; non-wasm-only helpers are cfg-gated so `cargo check --lib --target wasm32-unknown-unknown` is warning-clean under `-D warnings`. |

## Reproduction of the resumed gate failure (before → after)
Two runs of the same suite in one checkout shared `target/tmp/repl-onboarding/edit-too-large-0`
because both processes started their serial counter at 0; the second run's
`remove_dir_all` deleted the first run's private edit directory:

```
$ cargo test --lib repl::tests::onboarding & cargo test --lib repl::tests::onboarding &
thread '...::edge_a_block_the_editor_saved_past_the_session_limit_is_refused' panicked:
no copy of the block is left in .../target/tmp/repl-onboarding/edit-too-large-0: ["redblue-edit-12767-0"]
```

After the fix the two concurrent runs both pass (each run's 24 tests green).

## Review round 1 fixes (before → after)
- **Forged handle naming a live reader** (`src/stream.rs`): the serial was `reader-<id>`, derivable from the sequential id, so a hand-built record could read or close any live reader. The serial is now 128 random bits in hex from `getrandom`, so `{kind: "file_reader", id: 1, token: "reader-1"}` is refused with "serial"; a copy of the real handle is unchanged (it still reads).
- **Finished-list eviction** (`src/stream.rs`, `SPEC.md`): documented the 1,024-entry bound in `SPEC.md` (and the module docs) and added `edge_the_oldest_finished_reader_is_forgotten_past_the_bound`, which pins that a finished handle keeps answering `nothing` up to the bound and is refused as closed once evicted.
- **Process-global registry** (`src/stream.rs`, `src/interpreter.rs`, `src/bytecode/vm.rs`, `src/repl/mod.rs`): the table is thread-local with `stream::reset()` called at program boundaries (native programs run on their own thread and drop it; the inline wasm path resets at program start; new bytecode program VMs reset; the REPL resets on `Repl::new` and `:reset`). `edge_leaked_readers_do_not_break_the_next_program` runs a program that leaves all 64 readers open and proves the next program on both engines opens one cleanly.
- **Scratch collision** (`src/stream.rs`, `tests/phase_177_streaming_files_test.rs`): both scratch helpers now include `std::process::id()` in their directory names, matching the REPL helper fix.

## Review round 2 fixes (before → after)
- **Tree-walking `Vm::new()` did not reset the reader table** (`src/interpreter.rs`): every other program constructor reset it (`BytecodeVm::new`/`new_in`/`new_in_with_profile`, `Repl::new`, the inline wasm path), so a host that built a `Vm` per program on one thread inherited the previous program's open readers; 64 leaked readers made the next program's `files.open_lines` fail. `Vm::new()` now calls `crate::stream::reset()` (not `new_session_in`, so the REPL's handles still live across lines), and `edge_a_fresh_vm_releases_the_readers_the_previous_program_leaked` runs two `Vm::new()` programs back-to-back on one thread with 64 leaked readers in the first.
- **SPEC overclaimed the serial guarantee** (`SPEC.md`): a record built *without* the serial `files.open_lines` answered cannot name a live reader; a copy of a real handle is the same capability, as the module docs already said. The spec sentence now says exactly that.
- **The 64-reader bound was checked after the OS file was opened** (`src/stream.rs`): a refused open briefly held a 65th descriptor and its message depended on whether the path existed. `open()` now checks the bound through `refuse_when_full` before `vfs::open_lines`, so a refused open touches no file and the refusal is uniform; `edge_open_at_the_bound_refuses_before_touching_the_file` pins that an existing and a missing path are both refused by the bound, and that with a free slot the missing path is refused by the open.

## Review round 3 fixes (before → after)
- **Directory-rooted program boundary** (`src/interpreter.rs`): `Vm::new_in` / `new_in_with_profile` no longer stand in for the program boundary, because `new_session_in`, `Vm::fork` and the debugger's scratch VM share the running program's thread and must not wipe its live reader handles. The new `Vm::new_program_in` / `new_program_in_with_profile` constructors call `stream::reset()` and are used by both program run paths (the spawned thread and the inline wasm path). `edge_a_fresh_vm_releases_the_readers_the_previous_program_leaked` now also pins that `Vm::new_in` keeps the table full while `Vm::new_program_in` releases it.
- **`Vm::new()` contract** (`src/interpreter.rs`, `src/bytecode/vm.rs`): the doc now says it is a program VM that resets the reader table, not a session/REPL-line constructor; sessions use `new_session_in` and the REPL owns `Repl::reset_session`.
- **In-memory streaming reader shares bytes** (`src/vfs.rs`): the VFS store holds `Arc<Vec<u8>>` and `memory::LineReader` walks the stored bytes through a position, so the wasm/in-memory path no longer clones the whole file into a cursor.
- **Thread-local table comment** (`src/stream.rs`): the stale "process-wide table" comment now says the table belongs to one program on one thread.
- **Doc-block line citations** (`tests/doc_blocks_*.txt`): the SPEC.md additions moved the first block after the new prose from line 1723 to 1731, so every SPEC.md citation at or after that point moved by +8; `cargo test --test doc_blocks_test` is 30/30 green again.

## Review round 4 fixes (before → after)
- **wasm32 target failed to build and had no randomness source on wasm** (`src/random.rs`, `Cargo.toml`, `wasm/redblue.js`, `src/runtime.rs`, `src/stream.rs`): `getrandom` 0.4 does not compile for `wasm32-unknown-unknown` without a JS feature, and `uuid`'s `v4` feature plus `rustyline`'s default `home` dependency pulled additional wasm-broken paths. Native and wasm now share `crate::random::fill`: native calls `getrandom::fill` (target-gated dependency), while wasm declares a single host import `redblue_host.random_fill(ptr, len) -> i32`. The default `Redblue.load` import object now wires that import to `crypto.getRandomValues` over the module's exported linear memory in ≤65,536-byte chunks, returning nonzero if the host has no crypto source so the interpreter reports a catchable error rather than emitting a guessable constant. `rustyline` loses only its directory features (the REPL uses `custom-bindings` and `with-file-history`), and `uuid` loses the unused `v4` feature (code only calls `Builder::from_random_bytes` and `parse_str`). `cargo check --lib --target wasm32-unknown-unknown` passes cleanly; a `rustc --target wasm32-unknown-unknown` probe loaded through `Redblue.load` confirmed the host import fills 16 bytes from Node's `crypto.getRandomValues`.
- **In-memory streaming reader served a snapshot** (`src/vfs.rs` `memory`): the in-memory store now holds `Arc<Mutex<Vec<u8>>>` per file, so `open_lines` shares the live byte buffer exactly as the native `File` descriptor shares the inode. `write`, `write_bytes`, `append`, and `copy` mutate an existing file's buffer in place, `rename` moves the same buffer, removing the path only drops the map's handle, and `copy` clones source bytes into a fresh buffer for a new destination so the two files do not alias. `edge_open_reader_follows_live_rewrites_appends_and_deletes_on_both_filesystems` runs the same rewrite/append/delete/recreate sequence against both filesystems and expects identical lines; `SPEC.md` notes the native buffered-reader caveat (a rewrite is seen when the reader has not already buffered the bytes). `tests/wasm_test.rs` (`memory::copy` length 12 and rename/remove expectations) and `tests/vfs_path_boundary_test.rs` remain green.
- **Documented handle text was nondeterministic** (`SPEC.md`, `src/stream.rs`, `src/stream.rs` unit tests): the spec and module docs now state that a handle is an ordinary record whose printed/serialised form includes the random serial, so printed text differs between runs/builds and is a debugging view rather than a stable identifier; compare or carry the live value itself. `stream::tests::edge_a_handle_prints_as_a_debugging_record_with_its_random_serial` asserts the `kind`, `id`, `path`, and 32-hex lowercase serial are printed and that two handles differ.

## Reproduction (before → after)
Before the change, `files.open_lines` was not a member of the `files` module:

```
$ cat repro.rb
say files.open_lines("data.txt")
$ ./target/debug/rb run repro.rb
RuntimeError: Module 'files' has no function 'open_lines'
```

`files.lines` in `src/runtime.rs` called `crate::vfs::read_to_string` on the whole
file before splitting it. After the change, the same streaming call open, reads
one line at a time, answers `nothing` at EOF and closes its OS handle:

```redblue
set reader to files.open_lines("data.txt")
set line to files.next_line(reader)
say line
files.close(reader)
```

The 2 MiB integration test reads 256 lines of 8 KiB each and compares them with
`files.lines` on both engines.

## Tests added
| Test | Edge class covered |
|---|---|
| edge_streaming_matches_files_lines_on_mixed_line_endings | malformed/CRLF boundaries: CRLF, LF, blank line, final line without newline; matches `files.lines` |
| edge_streaming_empty_file_answers_no_lines | empty / out of bounds: empty file answers `nothing` repeatedly and closes cleanly |
| edge_streaming_reads_a_multimegabyte_file_line_by_line | boundary / resource: 2 MiB over 256 lines matches `files.lines` exactly |
| edge_streaming_reports_invalid_utf8_at_the_offending_line | malformed input / unicode: good lines first, invalid UTF-8 line fails with catchable `IoError` and releases handle |
| edge_open_lines_missing_file_is_a_catchable_io_error | missing resource / failure: missing file is catchable `IoError` naming path |
| edge_next_line_requires_a_live_reader_handle | type mismatch / stale handle: forged, non-record, missing and closed handles refused; exhausted handle answers `nothing` until close |
| edge_streaming_walks_many_files_without_running_out_of_slots | resource limit: 100 sequential open-to-EOF walks without `close` never exhaust the 64-slot table |
| edge_streaming_preserves_bom_and_unicode_exactly | unicode / malformed: BOM, emoji, CJK, RTL, combining marks and lone `\r` preserved |
| edge_streaming_rejects_non_text_paths | type mismatch / malformed: non-text path and non-handle refused cleanly |
| stream::tests::edge_the_reader_registry_is_bounded_and_never_reuses_an_id | resource / stale handle: registry bound, close frees slot, ids never reused, EOF frees open slot |
| stream::tests::edge_the_finished_list_is_bounded | resource limit: finished-handle list is bounded |
| edge_streaming_singleton_delimiters_and_one_very_long_line | singleton / boundary: newline-only and CRLF-only files are one empty line; a 1 MiB line without a final newline survives and matches `files.lines` |
| edge_open_lines_on_a_directory_is_a_catchable_io_failure | malformed input / failure: opening and reading a directory is a catchable IoError naming the path |
| edge_streaming_first_line_invalid_utf8_is_a_catchable_failure | malformed input / failure: undecodable first line yields a catchable IoError naming UTF-8 and the path, and the handle still closes cleanly |
| repl::tests::onboarding::edge_a_scratch_directory_is_named_for_the_process_that_made_it | resource / isolation: scratch directories carry the process id so concurrent suite runs cannot collide |
| edge_streaming_forgery_cannot_name_a_live_reader | forged handle: a hand-built record with a live id and a derivable or near-copy serial is refused with "serial" while the real handle still reads |
| edge_leaked_readers_do_not_break_the_next_program | resource isolation: a program that leaves all 64 readers open does not block the next program on either engine |
| stream::tests::edge_a_reader_serial_is_not_derivable_from_its_id | forgery: serials differ across registries for the same id, are 128-bit hex, and the old `reader-1` spelling and a crossed registry's serial are refused |
| stream::tests::edge_the_oldest_finished_reader_is_forgotten_past_the_bound | resource limit: a finished handle answers `nothing` up to MAX_FINISHED, the oldest is evicted at the bound, and the newest is still remembered |
| stream::tests::edge_reset_releases_every_reader_the_program_held | program boundary: `reset()` drops a live reader so its handle is refused and a fresh reader opens |
| interpreter::tests::edge_a_fresh_vm_releases_the_readers_the_previous_program_leaked | resource isolation: a second `Vm::new()` on the same thread starts with all 64 slots free after the previous program leaked them |
| stream::tests::edge_open_at_the_bound_refuses_before_touching_the_file | boundary / error precedence: at the bound an existing and a missing path are both refused by the reader bound before any OS open; a free slot attempts the open and names the failure |
| repl::tests::edge_reset_releases_the_file_readers_the_session_held | session boundary: `:reset` releases the session's reader so 64 new readers fit |
| edge_open_reader_follows_live_rewrites_appends_and_deletes_on_both_filesystems | backend parity: native and in-memory open readers see pre-read rewrites/appends and survive unlink while a recreated path gets a new bytes buffer |
| stream::tests::edge_a_handle_prints_as_a_debugging_record_with_its_random_serial | debug-view printing: handle text carries `kind`, `id`, `path`, and a 32-hex random serial, and differs across openings |

## Test matrix
| Row | Status |
|---|---|
| empty | covered — empty file answers `nothing` repeatedly; `files.close` succeeds |
| singleton | covered — one-line and single-byte/varied fixtures read and close; lone `\r` preserved |
| boundary | covered — final line without newline, CRLF/LF stripped, 2 MiB boundary, 64-reader bound |
| out_of_bounds | covered — `files.next_line` after EOF answers `nothing`; missing/closed reader refused; non-text arguments refused |
| type_mismatch | covered — number path, string handle, missing argument and forged record refused by name |
| numeric_boundary | covered — forged ids `9999`, non-integer/negative/absent ids refused in the registry tests; loop count 100 exceeds 64-slot bound |
| unicode | covered — BOM, emoji, CJK, RTL, combining marks and lone CR match `files.lines` |
| nesting_recursion | N/A — readers are flat handles; no recursive algorithm or nesting is added |
| duplicate_missing_keys | covered — missing file path is a catchable IoError; forged record with missing/incorrect `kind`/`id`/`token` refused |
| malformed_input | covered — invalid UTF-8 at a later line, CRLF/LF shapes, lone CR, non-text path, missing argument |
| resource_limit | covered — open-reader cap, finished-list cap, 100 sequential walks release slots at EOF, invalid line drops reader |

## Gates
| Gate | Result |
|---|---|
| cargo fmt --all -- --check | pass |
| cargo clippy --all-targets -- -D warnings | pass |
| cargo check --lib --target wasm32-unknown-unknown | pass (also verified `random_fill` via Node + a wasm32 probe) |
| cargo test --lib | 890 passed, 0 failed |
| cargo test --test phase_177_streaming_files_test | 15 passed, 0 failed |
| cargo test --test capability_test | 19 passed, 0 failed |
| cargo test --test doc_blocks_test | 30 passed, 0 failed |
| cargo test --test stdlib_gap_survey_test | 6 passed, 0 failed |
| cargo test --test stdlib_module_docs_test | 90 passed, 0 failed |
| cargo test --test stdlib_module_names_test | 24 passed, 0 failed |
| cargo test --test stdlib_modules_test | 136 passed, 0 failed |
| cargo test --test libraries_policy_test | 6 passed, 0 failed |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh phase-177 | pass — PREFLIGHT CLEAN; 4 rust tests, 4 edge, 3 failure assertions |

## Invariants touched
- None. The language grammar, `.rb` extension, `end` blocks, `set x to`, `say`,
  `Value` variants and existing error variants are unchanged.
- New behaviour: `files.open_lines` / `files.next_line` / `files.close` stream
  lines with O(line length) memory; `files.lines` now shares the same line
  reader/decoder while preserving its previous results and error message.

## Known gaps / follow-ups
- The reader table is per thread, so a handle is used by the program that
  opened it (matching how a program runs on one interpreter thread); reading
  one handle from two threads at once is not supported.
- The streaming reader exposes line iteration only; chunked byte reads are left
  for a future phase if a binary consumer needs them.
