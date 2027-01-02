# Phase 326 — Add Welford online statistics & linear algebra decompositions

## What changed
| File | Lines | What |
|---|---|---|
| src/statistics.rs | +443 −13 | Added `Welford` / `OnlineBivariate` accumulators, overflow-safe scaling, `covariance`, `spearman`, `z_scores`, and `linear_regression`; wired `mean_of`/`variance_of`/standard deviation to the stable accumulator (F-048-03). |
| src/matrix.rs | +1066 −0 | Added `dot`, `norm`, `rank`, `trace`, `det`, `inv`, `solve`, `lu`, `qr`, `cholesky`, `svd`, and `eigvals` (symmetric Jacobi plus non-symmetric Hessenberg QR fallback), with validation and finite-result checks. |
| src/stdlib.rs | +112 −0 | Registered the 4 new math and 12 new matrix module-only builtins, their flat names, `MODULE_MEMBERS`, builtin names and signatures. |
| src/runtime.rs | +2 −1 | Allowed `.L` / `.U` properties on matrix values returned by `matrix.cholesky`. |
| src/capability.rs | +16 −0 | Listed the new pure builtins in the capability table. |
| tests/stats_linalg_test.rs | new file | New 7-test integration suite exercising both the tree-walking interpreter and bytecode VM. |
| tests/stdlib_module_docs_test.rs | +87 −0 | Added answerable rows for the 16 new builtins. |
| SPEC.md, README.md, SURVEY.md | +78 / +20 / 72 diff | Documented the new statistics and linear algebra surface and updated survey counts/citations. |
| docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md | 1 row | Marked `F-048-03` `[RESOLVED]` with the phase reference and pinning test. |
| tests/doc_blocks_{runs,fragments,known_fail}.txt | 24 / 3 / 2 keys | Re-keyed SPEC.md fenced blocks shifted by documentation additions. |

## Tests added
| Test | Edge class covered |
|---|---|
| `welford_mean_and_variance_handle_extreme_and_shifted_streams` | numeric boundary / huge and shifted finite values |
| `statistics_covariance_spearman_z_scores_and_regression_match_definitions` | happy paths and tie/average-rank definitions |
| `matrix_dot_norm_rank_trace_det_inv_and_solve` | matrix operations, tiny-pivot determinant and solver residual |
| `matrix_decompositions_reconstruct_operators` | LU, QR, Cholesky, SVD reconstruction invariants |
| `matrix_eigvals_returns_sorted_real_eigenvalues` | symmetric Jacobi and non-symmetric QR fallback |
| `edge_decompositions_handle_rectangular_zero_and_rank_deficient_matrices` | empty/zero, rectangular, rank-deficient, singular LU |
| `edge_statistics_and_matrix_operations_refuse_bad_input` | empty lists, type mismatch, singular/non-square/invalid-size inputs, complex eigenvalues (2x2 and 3x3), over-limit eigvals/SVD work, non-finite guards and both-engine refusal parity |
| `edge_jacobi_refuses_when_sweeps_are_exhausted` (unit) | Jacobi non-convergence refusal |
| `edge_qr_eigvals_refuse_when_iterations_are_exhausted` (unit) | shifted-QR non-convergence refusal |

Edge matrix notes: `unicode`, `nesting_recursion`, `duplicate_missing_keys`, and `resource_limit` are N/A for these numeric list/matrix kernels (no text or nested-record inputs; matrices are flat fixed-size `Vec<f64>` and size limits are enforced and covered under `edge_*` invalid-size checks). `malformed_input` is covered by malformed matrix shapes and non-list/non-number arguments.

## Gates
| Gate | Result |
|---|---|
| `cargo fmt --all -- --check` | pass |
| `cargo clippy --all-targets -- -D warnings` | pass |
| `cargo test --lib` | 1241 passed, 0 failed |
| targeted integration suites | 232 passed, 0 failed (`stats_linalg_test` 7, `matrix_test` 23, `statistics_decimal_test` 34, `stdlib_module_docs_test` 90, `stdlib_module_names_test` 24, `stdlib_gap_survey_test` 9, `doc_blocks_test` 30, `stdlib_signature_docs_test` 15) |
| `RBOPS_PREFLIGHT=1 ../rbops/verify.sh "phase-326"` | clean (`PREFLIGHT CLEAN — phase-326`; diff/report/test-policy checks pass) |
| examples and modules sweep | all `examples/*.rb` and `modules/*.rb` ran successfully with `target/debug/rb` |

## Invariants touched
- None of the language keywords, statement forms, file extensions, or `Value` variants changed.
- New `Runtime` failures are catchable errors, never panics or stored infinities/NaNs.
- `Welford` is exported from `src/statistics.rs`; existing `mean`/`variance`/`standard_deviation` error strings and behaviours are preserved.
- New math and matrix functions remain available in both flat and dotted spellings and behave identically on the tree-walker and bytecode VM.

## Known gaps / follow-ups
- Non-symmetric `matrix.eigvals` answers real eigenvalues via a Hessenberg shifted-QR fallback and refuses matrices with complex-conjugate eigenvalues or non-convergence with a catchable `Runtime` error; a complex eigenvalue representation is outside this phase's real-valued surface. Symmetric Jacobi and SVD also refuse non-convergence instead of returning partial results.
- Iterative decompositions (`matrix.eigvals` and `matrix.svd`) budget their sweep/iteration ceiling against the same 500,000,000 multiply-add limit as `matrix.matmul`; therefore `matrix.eigvals` is bounded to about 135 rows and SVD Jacobi to about 170 columns, with the exact limit named in the refusal message.
- `matrix.cholesky` returns the lower factor as its matrix value and additionally exposes `.L` and `.U` on the matrix object; the `.L`/`.U` pair is a convenience view rather than a separate record shape.
