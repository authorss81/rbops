# RBOPS — Redblue Autonomous Ops

Automated development, verification, and release pipeline for the
[Redblue](https://github.com/authorss81/redblue) programming language.

It runs continuously on GitHub Actions: picks the highest-priority ready phase,
implements it, verifies it with strict automated gates, runs multi-round
adversarial code review, publishes SemVer releases, and keeps the finding ledger
synchronized.

---

## Language Specification & Syntax References

Before modifying the compiler, standard library, or ecosystem packages, consult
the canonical docs in [`authorss81/redblue`](https://github.com/authorss81/redblue):

- **Language overview & stdlib:** [`SPEC.md`](https://github.com/authorss81/redblue/blob/main/SPEC.md)
- **Formal grammar (plain-English `.rbl` syntax):** [`docs/GRAMMAR.md`](https://github.com/authorss81/redblue/blob/main/docs/GRAMMAR.md)
- **Bytecode format & VM instructions:** [`docs/BYTECODE.md`](https://github.com/authorss81/redblue/blob/main/docs/BYTECODE.md)
- **Hybrid 4-layer memory architecture (`MEM-001`):** [`docs/MEMORY_ARCHITECTURE.md`](https://github.com/authorss81/redblue/blob/main/docs/MEMORY_ARCHITECTURE.md)
- **Performance history & benchmarks:** [`docs/PERFORMANCE_HISTORY.md`](https://github.com/authorss81/redblue/blob/main/docs/PERFORMANCE_HISTORY.md)
- **Open defects & blockers ledger:** [`docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md`](https://github.com/authorss81/redblue/blob/main/docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md)
- **Package, app & GUI authoring guide:** [`docs/PACKAGE_CREATION_GUIDE.md`](https://github.com/authorss81/redblue/blob/main/docs/PACKAGE_CREATION_GUIDE.md)

The canonical source file extension is **`.rbl`** (`.redblue` and legacy `.rb`
remain supported by `rb`).

---

## Priority Hierarchy & Automatic Intake

Before `select` runs on every tick, the `intake` job runs automatically (also
backed by `rbops-tick.yml` every 30 minutes at `:17` and `:47`):

1. **GitHub Issues (`[BLOCKED_BY_CORE]` / `Nightly Corpus Regression:`):** queues
   upstream blockers from downstream ecosystem repos.
2. **Failing `authorss81/redblue` CI runs on `main`:** extracts failing test
   names, panics, or compile/clippy errors and opens a **Tier `-1`
   (`priority: "regression"`)** phase automatically (re-opens if a previously
   completed test regresses).
3. **Unqueued `[OPEN]` rows in `docs/OUT_OF_SCOPE_FINDINGS_LEDGER.md`:**
   creates a **Tier `0` (`priority: "out_of_scope"`)** phase for every unqueued
   `F-XXX-NN`, `MEM-XXX`, `PKG-XXX`, or `SYS-XXX` entry and generates its
   `PROMPT.md` via `rbops/gen-prompts.sh --check`.
4. **Automatic ledger reconciliation:** when **every** phase referencing a
   finding ID reaches `.done`, `intake` updates that row from `[OPEN]` to
   `` `[RESOLVED by <phase-id(s)>]` `` in `authorss81/redblue`.

`rbops/dispatch.sh select` strictly enforces three priority tiers:

| Tier | Priority Value | Work Included |
| :---: | :--- | :--- |
| **`-1`** | `regression` | Failing CI runs & nightly corpus regressions |
| **`0`** | `out_of_scope` / `unblock` | `[OPEN]` ledger findings & `[BLOCKED_BY_CORE]` ecosystem blockers (`MEM-001` first inside Tier `0`) |
| **`1`** | *(normal)* | Planned feature, compiler, stdlib, and performance phases |

---

## Layout

```text
rbops/
├── AGENTS.md                 engineering contract injected into every phase
├── opencode.json             model ranking and reviewer / auditor configuration
├── rbops/
│   ├── phases.json           single source of truth (346+ declared phases, DAG deps, gates)
│   ├── dispatch.sh           state machine, priority selector, retry & recovery logic
│   ├── verify.sh             verification gate (the sole authority on .done)
│   └── gen-prompts.sh        generates phases/<id>/PROMPT.md from rbops/phases.json
├── phases/phase-NNN/
│   ├── PROMPT.md             generated brief (verified by validate.yml)
│   └── REPORT.md             implementation summary verified against actual test counts
├── .github/workflows/
│   ├── rbops.yml             intake → select → work → review → release → retrigger
│   ├── rbops-tick.yml        30-minute safety-net cron (shares concurrency group)
│   ├── validate.yml          manifest JSON, DAG, and PROMPT.md consistency check
│   ├── smoke.yml             end-to-end pipeline wiring smoke suite (no model calls)
│   ├── nightly_full_test.yml scheduled full verification sweep
│   └── cleanup.yml           artifact and log retention pruning
└── docs/audits/              audit reports
```

---

## State Markers

State lives in git under `phases/phase-NNN/`:

| Marker | Meaning |
| :--- | :--- |
| `.done` | gate green **and** review signed off |
| `.failed` | gate failed; attempts tracked in `.attempts` |
| `.deferred` | transient infra failure (rate limit / outage); retried without consuming an attempt |
| `.blocked` | attempt limit or unresolved blocking review finding reached |
| `.checkpoint` | preserved partial work ready to resume |
| `phases/.stop` | global halt (`./rbops/dispatch.sh stop` / `resume`) |

---

## Local Commands

```bash
./rbops/dispatch.sh status        # table of phases and marker states
./rbops/dispatch.sh select        # next phase chosen by priority hierarchy
./rbops/dispatch.sh run phase-001
./rbops/dispatch.sh review phase-001
./rbops/verify.sh phase-001       # run verification gate directly
./rbops/gen-prompts.sh            # regenerate all PROMPT.md files
./rbops/gen-prompts.sh --check    # verify PROMPT.md matches phases.json
```

---

## Setup & Secrets

```bash
# Model pool keys (optional rotation slots)
gh secret set OPENCODE_API_KEY --repo authorss81/rbops

# Cross-repo read/write PAT for intake CI logs, ledger reconciliation, and pushes
gh secret set GH_PAT --repo authorss81/rbops

# SSH deploy key granting write access strictly to authorss81/redblue
powershell -File rbops/setup-deploy-key.ps1

# Verify pipeline integrity before dispatching work
gh workflow run validate.yml --repo authorss81/rbops
gh workflow run smoke.yml --repo authorss81/rbops
gh workflow run rbops.yml -f action=tick --repo authorss81/rbops
```

Halt and resume:

```bash
./rbops/dispatch.sh stop     # commits phases/.stop; every tick exits cleanly
./rbops/dispatch.sh resume   # removes phases/.stop
```

---

## Verification Gate & Release Discipline

`rbops/verify.sh` fails a phase if any of the following hold:

- Phase is undeclared in `rbops/phases.json` or has an incomplete dependency.
- `REPORT.md` is missing, stubbed, or over-claims test counts.
- Forbidden paths were modified (`.github/workflows/`, `rbops/`, `.opencode/agent/`).
- Gate-weakening constructs were added (`#[ignore]`, `// skip`, `allow(clippy::…)`).
- Required `must_touch` paths were not changed or minimum diff threshold was missed.
- `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, or `cargo test` fails.
- Required edge-case (`edge_*`) or failure-asserting tests are missing.
- `examples/` or `modules/` regressions occur.

### Concurrency & Releases

- `rbops.yml` and `rbops-tick.yml` share `concurrency: { group: rbops-pipeline, cancel-in-progress: false }` so two runs never edit `authorss81/redblue` `main` concurrently.
- Releases follow semantic versioning (`PATCH` for fixes, `MINOR` for features/stdlib/VM milestones, `MAJOR` at `1.0.0` once ecosystem stability gates pass). The repository is currently past **`v0.63.0`**, with completed self-hosting bootstrap (`S0–S3`), NaN-boxed scalars (`Value(u64)`), thread-local non-atomic `Rc` + Perceus reuse (`MEM-001` Layers 1–3), package lifecycle & discovery CLI (`rb install`/`add`/`remove`/`search`/`audit`/`pkg list`), and ongoing work on `MEM-001` Layer 4, native AOT/WASM backends, scoped imports (`PKG-005`), and `rb lsp`.

---

## Licence

MIT. See [LICENSE](LICENSE).
