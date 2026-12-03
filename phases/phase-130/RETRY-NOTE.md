The prior gate failures on `phase-130` were ONLY caused by a pre-existing broken citation on `main` (`tests/stdlib_gap_survey_test.rs:286`: `SURVEY.md:177` cited `src/stdlib.rs:1881` instead of `1888`).
That defect is ALREADY FIXED on `main` (`d62421e`). Do not touch `SURVEY.md`.
Verify the inherited `phase-130` `docs/BYTECODE.md`, `src/bytecode/mod.rs`, `NATIVE.md`, and `tests/bytecode_docs_test.rs` changes pass `cargo fmt --all -- --check`, `cargo clippy --all-targets -- -D warnings`, targeted bytecode docs tests, and `RBOPS_PREFLIGHT=1 ../rbops/verify.sh phase-130`.
