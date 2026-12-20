# Phase 177 — Streaming Buffered File Reader & Lazy Line Iterators

## What changed
| File | Lines | What |
|---|---|---|
| src/vfs.rs | +114 −4 | Shared `next_streamed_line` (using `BufRead::read_until(b'\n')`, stripping `\n` then a preceding `\r` so lone `\r` is kept), `read_lines` for `files.lines`, and `LineReader`/`open_lines` for both the native filesystem and the in-memory VFS. Both readers decode line by line, so `files.lines` and streaming agree by construction. |
| src/stream.rs | +400 | New reader-handle registry: opaque record handles carrying `kind`, `id`, `token` and `path`, with `open_lines` / `next_line` / `close`; a 64-reader open bound; finished and closed handles refused by name; ids never reused and finished records bounded. Unit tests cover the bound, closed-handle refusal, slot-freeing at EOF and the finished bound. |
| src/runtime.rs | +10 −6 | Dispatches `files_open_lines`, `files_next_line` and `files_close`; `files_lines` now calls `vfs::read_lines` instead of reading a whole file into one `String` and splitting it. |
| src/stdlib.rs | +34 | Registers the three `files` members, flat builtin names, signatures and effectful entries. |
| src/capability.rs | +8 | `files_open_lines` requires `Need::Read(0)` like `files_lines`; `files_next_line` and `files_close` are listed as unguarded-effectful with a note that the path authority was checked at open. |
| src/lib.rs | +1 | Declares `mod stream;`. |
| tests/phase_177_streaming_files_test.rs | +451 | Nine integration tests through both engines: mixed line endings, empty files, 2 MiB file, invalid UTF-8, missing file, forged/closed handles, 100 sequential walks, BOM/unicode/lone CR, and non-text paths. |
| tests/stdlib_module_docs_test.rs | +39 | Adds answerable rows for the three new registered builtins required by the registry-surface audit. |
| README.md, SPEC.md | +18 | Document `files.open_lines`, `files.next_line` and `files.close`; renumber the affected documentation block citations. |
| SURVEY.md, tests/doc_blocks_*.txt | ± | Reconcile the builtin/member inventory counts and the line citations moved by this phase's additions. |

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
| cargo test --lib | 882 passed, 0 failed |
| cargo test --test phase_177_streaming_files_test | 9 passed, 0 failed |
| cargo test --test capability_test | 19 passed, 0 failed |
| cargo test --test doc_blocks_test | 30 passed, 0 failed |
| cargo test --test stdlib_gap_survey_test | 6 passed, 0 failed |
| cargo test --test stdlib_module_docs_test | 90 passed, 0 failed |
| cargo test --test stdlib_module_names_test | 24 passed, 0 failed |
| cargo test --test stdlib_modules_test | 136 passed, 0 failed |
| cargo test --test libraries_policy_test | 6 passed, 0 failed |
| RBOPS_PREFLIGHT=1 ../rbops/verify.sh phase-177 | pass — PREFLIGHT CLEAN; 11 rust tests, 11 edge, 16 failure assertions |

## Invariants touched
- None. The language grammar, `.rb` extension, `end` blocks, `set x to`, `say`,
  `Value` variants and existing error variants are unchanged.
- New behaviour: `files.open_lines` / `files.next_line` / `files.close` stream
  lines with O(line length) memory; `files.lines` now shares the same line
  reader/decoder while preserving its previous results and error message.

## Known gaps / follow-ups
- Readers are handles in a single global registry and are not thread-isolated;
  cross-thread concurrent reading of the same handle is serialized by the
  registry mutex, matching the existing FFI handle pattern.
- The streaming reader exposes line iteration only; chunked byte reads are left
  for a future phase if a binary consumer needs them.
