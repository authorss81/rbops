#!/usr/bin/env bash
# =============================================================================
# rbops/dispatch.sh — the self-dispatcher.
#
#   dispatch.sh select           pick the next eligible phase, print its id
#   dispatch.sh run <phase>      implement + gate + record state
#   dispatch.sh review <phase>   reviewer pass, then re-gate
#   dispatch.sh tick             select + run + review + retrigger
#   dispatch.sh audit            phase-generating audit loop
#
# Unlike the llops design it borrows its shape from, this NEVER greps the git
# tree for directories. Ordering, dependencies and severity come from
# rbops/phases.json, which is validated, diffable and reviewable.
# =============================================================================
set -uo pipefail

SELF="${BASH_SOURCE[0]}"
# The pipeline repo (this one) holds phases/, the manifest and the log; the
# PROJECT is the thing being changed. They are different checkouts and confusing
# them is the single most expensive bug available here: the agent edits whatever
# directory it happens to be in, and its work is then thrown away.
#
# ORDER MATTERS. RBOPS_ROOT must be assigned before anything that reads it;
# under `set -u` a forward reference aborts the script on line one of use.
# `cd && pwd` normalises away any `..`. It is overridable so the dispatcher can
# be exercised against a fixture pipeline root.
RBOPS_ROOT="${RBOPS_ROOT:-$(cd "$(dirname "$SELF")/.." && pwd)}"
# BASH_SOURCE[0] here is dispatch.sh ITSELF. Using it as the gate path made the
# "run the gate" call re-run the dispatcher, print its help banner and exit 2,
# which the dispatcher read as GATE FAILED — every phase failed in milliseconds
# for a reason that had nothing to do with the code.
VERIFY="$RBOPS_ROOT/rbops/verify.sh"
PHASES="${RBOPS_PHASES:-$RBOPS_ROOT/rbops/phases.json}"
PHASE_ROOT="$RBOPS_ROOT/phases"
LOG_DIR="${RBOPS_LOG_DIR:-$RBOPS_ROOT/logs}"
PROJECT_DIR="${RBOPS_PROJECT_DIR:-.}"
# Honour $JQ so a native Linux jq can be substituted when testing outside CI.
# A Windows jq.exe under WSL emits CRLF and its nested invocations slurp the
# parent pipe, which silently truncates the phase loop to one iteration.
JQ="${JQ:-jq}"

# Model chains, ranked. Overridable, comma-separated, first entry is primary.
IMPL_MODELS="${RBOPS_IMPL_MODELS:-opencode/deepseek-v4.1-flash-free,opencode/big-pickle,opencode/glm-5.3-flash-free,opencode/tidepool-alpha-free,opencode/beam-free}"
REVIEW_MODELS="${RBOPS_REVIEW_MODELS:-opencode/deepseek-v4.1-flash-free,opencode/big-pickle,opencode/tidepool-alpha-free,opencode/glm-5.3-flash-free}"
AUDIT_MODELS="${RBOPS_AUDIT_MODELS:-opencode/deepseek-v4.1-flash-free,opencode/tidepool-alpha-free,opencode/big-pickle,opencode/glm-5.3-flash-free,opencode/beam-free}"

MAX_ATTEMPTS="${RBOPS_MAX_ATTEMPTS:-3}"
MAX_DEFERRALS="${RBOPS_MAX_DEFERRALS:-5}"
CHECKPOINT_SECS="${RBOPS_CHECKPOINT_SECS:-300}"

# The project config opencode resolves the reviewer's agent block out of, and
# the permission keys that could widen a reviewer if they were not denied.
#
# The review request NAMES this file and the keys it denies. It used to name
# neither, and said instead that the checkout has no config at all — a story
# that was true when it was written and false the moment the project shipped
# its own opencode.json. A request that tells the reviewer the wrong thing
# about the tree it is judging is worse than one that says nothing.
PROJECT_CONFIG="opencode.json"
REVIEWER_WIDENING_KEYS="edit bash task todowrite skill lsp question webfetch websearch doom_loop external_directory"

log()  { printf '%s [dispatch] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die()  { printf '%s [dispatch] FATAL %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; exit 2; }

# Advisory lock. CI enforces one-phase-at-a-time with a `concurrency` group;
# `mkdir` is atomic, so this also protects a developer running two ticks from
# one machine. A stale lock (older than 6h, i.e. a runner that was killed) is
# reclaimed rather than blocking the pipeline forever.
LOCK_DIR="${RBOPS_LOCK:-/tmp/rbops-pipeline.lock}"
release_lock() { rm -rf "$LOCK_DIR" 2>/dev/null || true; }
# The lock records BOTH the owning pid and when it was taken. Liveness answers
# "is a run still going", age answers "is this pid merely being reused".
lock_take() { echo $$ > "$LOCK_DIR/pid" 2>/dev/null || true
              date +%s > "$LOCK_DIR/born" 2>/dev/null || true
              trap 'release_lock' EXIT INT TERM; }
lock_age()  { local b; b="$(cat "$LOCK_DIR/born" 2>/dev/null || echo 0)"; echo $(( $(date +%s) - b )); }
owner_alive() {
  local p; p="$(cat "$LOCK_DIR/pid" 2>/dev/null || echo 0)"
  [ "$p" -gt 0 ] 2>/dev/null || return 1
  kill -0 "$p" 2>/dev/null
}
acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    lock_take
    return 0
  fi

  # Reclaim when the recorded owner is gone. A section killed by `timeout` leaves
  # the lock behind, and without this the NEXT invocation dies with exit 2 and no
  # useful message - which is exactly what the smoke suite caught in CI.
  if ! owner_alive; then
    log "reclaiming lock from a dead owner (age $(lock_age)s)"
    rm -rf "$LOCK_DIR"; mkdir -p "$LOCK_DIR" 2>/dev/null || true
    lock_take
    return 0
  fi

  # Owner is alive, but it may have been killed long ago and its pid reused.
  local age; age="$(lock_age)"
  if [ "$age" -gt 21600 ]; then
    log "reclaiming stale lock (${age}s old)"
    rm -rf "$LOCK_DIR"; mkdir -p "$LOCK_DIR" 2>/dev/null || true
    lock_take
    return 0
  fi

  die "another rbops run holds $LOCK_DIR (pid $(cat "$LOCK_DIR/pid" 2>/dev/null || echo '?'), age ${age}s). Wait, or remove it if no run is active."
}

need_jq() { command -v "$JQ" >/dev/null 2>&1 || die "jq is required (set JQ=/path/to/jq)"; }
# Preflight, shared by every mutating command.
#
# toolchain_ok prints the reason on stdout and returns 3 when the machine cannot
# invoke a model. It NEVER dies: a missing CLI or key is an operator problem,
# not a phase problem, and `die` (exit 2, no marker) made a runner without
# opencode look like a crash instead of a blocked phase.
toolchain_ok() {
  command -v opencode >/dev/null 2>&1 || { printf 'opencode CLI not on PATH'; return 3; }
  return 0
}

# env_check is the phase-aware wrapper: same verdict, plus a marker and a log
# line naming the phase, so the dispatcher, the workflow and the auditor can
# all see why it stopped.
env_check() {
  local phase="$1" reason
  if ! reason="$(toolchain_ok)"; then
    touch "$(marker "$phase" .blocked)"
    log "$phase BLOCKED — $reason"
    case "$reason" in
      "OPENCODE_API_KEY is not set")
        local hint
        hint="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || true)"
        [ -n "$hint" ] || hint="<owner>/rbops"
        log "  fix: gh secret set OPENCODE_API_KEY --repo $hint" ;;
    esac
    return 3
  fi
  # Cheap auth probe. Do not waste a phase on a bad key.
  if ! opencode models >/dev/null 2>&1; then
    touch "$(marker "$phase" .blocked)"
    log "$phase BLOCKED — opencode auth probe failed (bad or exhausted key)"
    return 3
  fi
  return 0
}

# ---------------------------------------------------------------- phase state
# Paths are anchored to the pipeline repo, and git operations are anchored to the
# project, so the script behaves identically no matter where it is invoked from.
marker() { printf '%s/phases/%s/%s' "$RBOPS_ROOT" "$1" "$2"; }
has()    { [ -f "$(marker "$1" "$2")" ]; }
# Run a command inside the project checkout.
in_project() { ( cd "$PROJECT_DIR" && "$@" ); }
bump()   { # bump <phase> <file>
  local f; f="$(marker "$1" "$2")"
  local n=0; [ -f "$f" ] && n="$(tr -cd '0-9' < "$f")"
  mkdir -p "$(dirname "$f")"; printf '%s' "$((n+1))" > "$f"
}
read_n() { local f; f="$(marker "$1" "$2")"; [ -f "$f" ] && tr -cd '0-9' < "$f" || printf '0'; }
# A marker whose VALUE is not a number (the base commit of a phase). read_n
# strips every non-digit, which would turn a SHA into noise, so this reads the
# first line verbatim.
read_line() { local f; f="$(marker "$1" "$2")"; [ -f "$f" ] && head -1 "$f" || printf ''; }

# ------------------------------------------------------- the reviewer's config
# The file opencode would read for the reviewer's agent block: the PROJECT's
# own config, at the checkout root. opencode merges the project config over
# the global one, per key, so this file is the one the agent block is read
# from — not the global file, and not the pipeline repo's own.
project_config_path() { printf '%s/%s' "$PROJECT_DIR" "$PROJECT_CONFIG"; }

# The mode the reviewer's agent block declares, read out of that file.
reviewer_config_mode() {
  local cfg; cfg="$(project_config_path)"
  [ -f "$cfg" ] || { printf 'none'; return 0; }
  "$JQ" -r '.agent.reviewer.mode // "unset"' "$cfg" 2>/dev/null || printf 'unreadable'
}

# The keys the reviewer's agent block denies, read out of that file.
#
# Both of opencode's permission shapes are read: a bare action ("deny") and an
# object of pattern -> action ({"**": "deny"}). The second is the same deny
# spelled another way only when every pattern in it denies AND one of them is
# a catch-all ("*" or "**"): a narrow pattern ("*.md") denies the paths it
# matches and leaves every other path to the rules above it, so it is not a
# deny of the key.
reviewer_denied_keys() {
  local cfg; cfg="$(project_config_path)"
  [ -f "$cfg" ] || { printf 'none'; return 0; }
  "$JQ" -r '
    (.agent.reviewer.permission // {}) as $p
    | [ $p | to_entries[]
        | select(
            (.value == "deny")
            or ((.value | type) == "object"
                and (.value | length) > 0
                and (.value | to_entries | map(.value) | all(. == "deny"))
                and ((.value | has("*")) or (.value | has("**"))))
          )
        | .key ]
    | join(", ")
  ' "$cfg" 2>/dev/null || printf 'none'
}

# Refuse to start a review whose reviewer would not be read-only.
#
# The failure mode this exists to catch is SILENT: opencode falls back to
# default_agent: build — whose edit and bash are allow — and the review runs
# anyway, and its verdict is trusted. So the mode and every key that could
# widen the reviewer are resolved out of the very file opencode would read,
# and a review that would not be read-only does not start.
#
# "deny" means the bare action, or the object form of it that covers
# everything ({"**": "deny"}). A narrow object — {"*.md": "deny"} — is NOT a
# deny: opencode evaluates the last matching rule, so every path the pattern
# does not match falls through to the rules above it, and the global config's
# "external_directory": {"**": "allow"} is one of them.
assert_reviewer_read_only() {
  local phase="$1" cfg key val rc=0 mode
  cfg="$(project_config_path)"
  if [ ! -f "$cfg" ]; then
    log "$phase REVIEW REFUSED — no project config at $cfg: the reviewer would resolve to nothing and fall back to the default agent"
    return 1
  fi
  mode="$(reviewer_config_mode)"
  if [ "$mode" != "primary" ]; then
    log "$phase REVIEW REFUSED — agent.reviewer.mode is '$mode' in $cfg: only 'primary' binds --agent reviewer"
    rc=1
  fi
  for key in $REVIEWER_WIDENING_KEYS; do
    val="$("$JQ" -r --arg k "$key" '
      (.agent.reviewer.permission[$k] // null) as $v
      | if $v == null then "unset"
        elif ($v | type) == "string" then $v
        elif ($v | type) == "object" then
          (if ($v | length) == 0 then "allow"
           elif ($v | to_entries | map(.value) | all(. == "deny")) then
             (if ($v | has("*")) or ($v | has("**")) then "deny" else "narrow-deny" end)
           else "allow" end)
        else "invalid" end
    ' "$cfg" 2>/dev/null)"
    [ -n "$val" ] || val="unreadable"
    if [ "$val" != "deny" ]; then
      if [ "$val" = "narrow-deny" ]; then
        log "$phase REVIEW REFUSED — agent.reviewer.permission.$key is '$val' in $cfg: a narrow pattern denies only the paths it matches, and every other path falls through to the rules above it"
      else
        log "$phase REVIEW REFUSED — agent.reviewer.permission.$key is '$val' in $cfg: it must deny"
      fi
      rc=1
    fi
  done
  [ "$rc" -eq 0 ] && log "$phase reviewer resolves read-only out of $cfg"
  return "$rc"
}
# Every deferral path funnels through here so none can loop forever: each
# deferral bumps the counter, and at MAX_DEFERRALS the phase blocks for a
# human instead of retrying forever. (The two review-path defers once bypassed
# this — no counter, no cap — so a dead model chain during review could pin
# the queue indefinitely while every tick re-picked the same phase.)
# Returns 42 (defer) or 3 (blocked at cap); callers propagate with `return $?`.
defer_phase() { # defer_phase <phase> <reason>
  local phase="$1" reason="$2" d
  rm -f "$(marker "$phase" .failed)" "$(marker "$phase" .done)"
  bump "$phase" .deferred_attempts
  d="$(read_n "$phase" .deferred_attempts)"
  if [ "$d" -ge "$MAX_DEFERRALS" ]; then
    touch "$(marker "$phase" .blocked)"
    log "$phase BLOCKED after $d deferrals — $reason; this needs a human"
    return 3
  fi
  touch "$(marker "$phase" .deferred)"
  log "$phase DEFERRED ($d/$MAX_DEFERRALS) — $reason; no attempt consumed, retry next tick"
  return 42
}
# Emit stdin capped at $1 bytes, with an honest marker when truncated.
# run_agent passes the whole prompt as ONE argv string, and one string over
# 128KB (MAX_ARG_STRLEN) fails execve with E2BIG regardless of the total size.
# The review context bundles full diffs, so a large phase blows past that; the
# markers below are what keep a truncation visible instead of silent.
emit_capped() { # emit_capped <bytes> <label>
  local cap="$1" label="$2" tmp total
  tmp="$(mktemp)"
  cat > "$tmp"
  total="$(wc -c < "$tmp")"
  if [ "$total" -le "$cap" ]; then
    cat "$tmp"
  else
    head -c "$cap" "$tmp"
    printf '\n[... truncated: %s of %s bytes shown for %s — full tree available in the clone ...]\n' "$cap" "$total" "$label"
  fi
  rm -f "$tmp"
}
# Normalize formatting before judging. `cargo fmt` is deterministic and
# semantic-neutral: it cannot change what the code does, only how it looks.
# An unformatted tree used to fail the whole gate on `cargo fmt --check` —
# phase-020 burned a 50-minute model run plus a 2.5-hour job on exactly that,
# with a leftover scratch file on top. Formatting here does not weaken the
# gate: verify.sh still runs `fmt --check`, which now verifies a normalized
# tree instead of discovering the agent skipped a step. Logged visibly so the
# REPORT's gate table stays honest about who ran what.
normalize_tree() {
  if in_project cargo fmt --all -- --check >/dev/null 2>&1; then
    log "normalize: tree already formatted — no-op"
  elif in_project cargo fmt --all >/dev/null 2>&1; then
    log "normalize: cargo fmt reformatted the tree (agent left it unformatted)"
  else
    log "normalize: cargo fmt failed — leaving tree as the agent left it"
  fi
}

# ------------------------------------------------------------------- selection
# Priority:  1) .deferred (retry, cheapest continuity)
#            2) lowest-id phase whose deps are all .done and which is not
#               .done/.blocked  — dependency order comes from the manifest,
#               not from numeric luck
#            3) empty  => the queue is drained
cmd_select() {
  need_jq
  if [ -f "$RBOPS_ROOT/phases/.stop" ]; then log "phases/.stop present — pipeline halted"; printf '\n'; return; fi

  # Portability: `tr -d '\r'` guards against a Windows jq.exe under WSL, whose
  # CRLF output would otherwise produce a phase id of "phase-001\r" and create a
  # directory with a carriage return in its name.
  local p
  # A phase that keeps getting picked but never progresses must not pin the
  # queue: every tick would re-select it while ready work waits. Deferrals
  # already terminate at .blocked, but that takes up to MAX_DEFERRALS cycles —
  # meanwhile each retry re-runs a full implement+gate for zero progress.
  # Past this many consecutive deferrals the phase YIELDS priority: it stays
  # eligible and is still picked when nothing else can run, and any real
  # progress clears the counters (gate pass wipes .deferred/.deferred_attempts).
  local yield_at="${RBOPS_DEFER_YIELD_AT:-3}"
  case "$yield_at" in ''|*[!0-9]*) yield_at=3;; esac
  # Priority hierarchy (enforced automatically from both explicit .priority and
  # title/finding markers so no nightly regression or ledger defect can ever be
  # starved behind normal roadmap phases):
  #   Tier -1: Nighttime / nightly sweep regressions (F-NIGHTLY-*, COMPILER_REGRESSION)
  #   Tier  0: Out-of-scope / [BLOCKED_BY_CORE] / ledger defects (F-NNN-NN, PKG-00X, SYS-00X)
  #   Tier  1: Normal queued phases (lowest numeric id first)
  local ordered_ids
  ordered_ids="$( "$JQ" -r '
    .phases
    | map(. + {
        _txt: ((.title // "") + " " + (.finding // "")),
        _tier: (
          if (.priority == "regression")
             or (((.title // "") + " " + (.finding // "")) | test("F-NIGHTLY-|COMPILER_REGRESSION|nightly sweep"; "i"))
          then -1
          elif (.priority == "unblock" or .priority == "out_of_scope")
               or (((.title // "") + " " + (.finding // "")) | test("\\[BLOCKED_BY_CORE\\]|OUT_OF_SCOPE_FINDINGS_LEDGER|F-[0-9]{3}-[0-9]{2}|PKG-00[1-6]|SYS-00[5-7]"))
          then 0
          else 1
          end
        ),
        _sub: (if ((.title // "") | test("MEM-001")) then 0 else 1 end),
        _num: ((.id | ltrimstr("phase-")) | tonumber)
      })
    | sort_by([._tier, ._sub, ._num])
    | .[].id
  ' "$PHASES" 2>/dev/null | tr -d '\r' )"

  # 1. resume a deferral — unless it has already yielded priority
  p="$( printf '%s\n' "$ordered_ids" \
       | while read -r id; do
           [ -n "$id" ] || continue
           is_manual "$id" && continue
           has "$id" .deferred || continue
           [ "$(read_n "$id" .deferred_attempts)" -lt "$yield_at" ] || continue
           echo "$id"; break
         done)"
  if [ -n "$p" ]; then log "resuming deferred: $p"; printf '%s\n' "$p"; return; fi

  # 2. first ready phase by priority tier (unblock/blocker -> critical -> roadmap)
  p="$( printf '%s\n' "$ordered_ids" | while read -r id; do
        [ -n "$id" ] || continue
        has "$id" .done     && continue
        has "$id" .blocked  && continue
        has "$id" .starved  && continue
        is_manual "$id" && continue
        # Yielded: deferred too many times in a row without progress. Skip for
        # now so other ready work proceeds; step 3 below still picks it when
        # nothing else can run.
        [ "$(read_n "$id" .deferred_attempts)" -ge "$yield_at" ] && continue
        local unmet=0 dep
        for dep in $( "$JQ" -r --arg p "$id" '.phases[]|select(.id==$p)|.depends_on[]?' "$PHASES" | tr -d '\r'); do
          has "$dep" .done || unmet=1
        done
        [ "$unmet" -eq 0 ] && { echo "$id"; break; }
      done)"
  if [ -n "$p" ]; then
    # Skipping a blocked phase keeps throughput, but it must never be SILENT.
    # A lower-id phase that is blocked or repeatedly deferred is a hole in the
    # plan; anyone reading "selected: phase-004" must not assume 001 is fine.
    local skipped
    skipped="$( printf '%s\n' "$ordered_ids" \
      | while read -r id; do
          [ -n "$id" ] || continue
          if [ "$id" = "$p" ]; then break; fi
          has "$id" .blocked  && { echo "$id:blocked"; continue; }
          d="$(read_n "$id" .deferred_attempts)"
          [ "$d" -ge "$yield_at" ] && { echo "$id:yielded($d)"; continue; }
          [ "$d" -gt 0 ] && echo "$id:deferred($d)"
        done)"
    if [ -n "$skipped" ]; then
      log "WARNING: $p selected while earlier phases are not done:"
      printf '%s\n' "$skipped" | sed 's/^/          - /'
      log "  these are stalled. Dispatching stop will halt the pipeline."
    fi
    log "selected: $p"
    printf '%s\n' "$p"
    return
  fi

  # 3. everything eligible yielded priority — fall back to the first phase that
  # can run at all. The yield only reorders; it never starves. Without this the
  # queue would idle while yielded work exists.
  p="$( printf '%s\n' "$ordered_ids" | while read -r id; do
        [ -n "$id" ] || continue
        has "$id" .done     && continue
        has "$id" .blocked  && continue
        has "$id" .starved  && continue
        # Manual phases are excluded here too, not just in steps 1 and 2. The
        # yield reorders, it does not re-enable work an agent cannot do: falling
        # back to a manual phase would hand it to an agent that has no business
        # touching this repo, which is the waste this guard exists to prevent.
        is_manual "$id" && continue
        local unmet=0 dep
        for dep in $( "$JQ" -r --arg p "$id" '.phases[]|select(.id==$p)|.depends_on[]?' "$PHASES" | tr -d '\r'); do
          has "$dep" .done || unmet=1
        done
        [ "$unmet" -eq 0 ] && { echo "$id"; break; }
      done)"
  if [ -n "$p" ]; then
    log "all eligible phases yielded priority — running $p anyway (nothing else can proceed)"
    log "selected: $p"
    printf '%s\n' "$p"
    return
  fi

  # 4. queue drained
  local blocked
  blocked="$(ls -d "$PHASE_ROOT"/*/.blocked 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${blocked:-0}" -gt 0 ]; then
    log "WARNING: $blocked phase(s) blocked and need human intervention:"
    ls -d "$PHASE_ROOT"/*/.blocked 2>/dev/null | sed 's|.*/||;s|/.blocked||' | sed 's/^/          - /'
  fi
  log "queue drained"
  printf '\n'
}

# ------------------------------------------------------------------- key pool
# Every model on the free tier draws on the same account quota, so an exhausted
# key fails every model in the chain identically. Without a pool the whole job
# spends one full idle cap per model on the same dead key and the phase is
# retried by the next cron tick with the same key - which is exactly the loop
# that kept phase-155 from ever finishing. Rotation is cheap and bounded.
rotate_key() {
  local pool="${RBOPS_KEY_POOL:-}"
  [ -n "$pool" ] || return 1
  local pick
  # The key currently in use counts as already tried, so a rotation can never
  # hand back the key the call just died on.
  if [ -n "${OPENCODE_API_KEY:-}" ]; then
    case " ${_RBOPS_TRIED:-} " in
      *" $OPENCODE_API_KEY "*) ;;
      *) _RBOPS_TRIED="${_RBOPS_TRIED:-} $OPENCODE_API_KEY" ;;
    esac
  fi
  # Walk the pool in order and never reuse a key already found exhausted in
  # this job. Picking "the first key that is not the current one" would bounce
  # between the first two entries forever and never reach a working third key.
  while IFS= read -r pick; do
    pick="$(printf '%s' "$pick" | tr -d ' \r')"
    [ -n "$pick" ] || continue
    [ "$pick" = "${OPENCODE_API_KEY:-}" ] && continue
    case " ${_RBOPS_TRIED:-} " in *" $pick "*) continue ;; esac
    _RBOPS_TRIED="${_RBOPS_TRIED:-} $pick"
    export OPENCODE_API_KEY="$pick"
    log "rotated OPENCODE_API_KEY (…${pick: -6}) after an exhausted key"
    return 0
  done <<EOF
$(printf '%s' "$pool" | tr ',' '\n')
EOF
  return 1
}

# Narrow classifier: the key/account is spent. Deliberately excludes generic
# 5xx/stream errors, which are transient and must not consume a rotation.
key_exhausted() {
  grep -qiE 'free usage limit|balance is empty|insufficient[ _-]?quota|quota exceeded|HTTP[ /]?429|too many requests|rate[ _-]?limit' "${1:--}"
}

# ------------------------------------------------------------------- execution
# Runs the implementer agent against a chain of models, advancing on
# infrastructure failure only. A real work error is kept, never swallowed.
# RBOPS_PROMPT_FILE: the phase context (AGENTS.md + PROMPT.md) is passed as the
# POSITIONAL message, never on stdin. `opencode run [message..]` does not read
# stdin, so the `< ctx` idiom used by llops-android silently produces
# "You must provide a message or a command" and a zero-byte no-op.
run_agent() {
  local models="$1"; shift
  local logfile="$1"; shift
  local prompt_file="${1:-}"; shift || true
  : > "$logfile"
  local m code pre post growth msg IFS=,
  # The real limit is MAX_ARG_STRLEN: one argv string over 128KB fails execve
  # with E2BIG no matter how small the total is. A comment here once claimed a
  # positional message was safe up to ~2MB (ARG_MAX); that confused the total
  # with the per-string limit, and every review of a large phase died with
  # "/usr/bin/timeout: Argument list too long". Guard far below it so a runaway
  # ctx fails loudly, not obscurely.
  msg=""
  if [ -n "$prompt_file" ] && [ -f "$prompt_file" ]; then
    msg="$(cat "$prompt_file")"
  fi
  # A model killed before it could have started fixing did no work at all.
  #
  # 45 minutes is the floor: long enough for a model to read the finding, look
  # at the code and start editing, and short enough that a model which is going
  # to die has usually died before this. A model killed LATER than this had time
  # to work, and whatever it produced is kept - the case that matters is the one
  # where the runner cancelled the run and the model never got going.
  # The role decides whether "the tree is unchanged" means anything. The
  # reviewer is READ-ONLY and is SUPPOSED to change nothing; the auditor works
  # in the pipeline repo, not the project. Only the build agent - the one that
  # owes the phase a change - can be judged by the tree.
  local role="${RBOPS_AGENT_ROLE:-build}"
  local run_dir="."
  local fwd_args=()
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "--dir" ] && [ "$#" -ge 2 ]; then
      run_dir="$2"
      shift 2
    else
      fwd_args+=("$1")
      shift
    fi
  done
  local no_work_seconds="${RBOPS_NO_WORK_SECONDS:-2700}"
  local call_timeout="${RBOPS_MODEL_TIMEOUT:-3000}"
  local idle_cap="${RBOPS_IDLE_TIMEOUT:-1200}"
  # Read-only reviews and audits finish in 2-12m normally, but slow deepseek
  # turns should not be cut off while actively streaming. Grant 60m (3600s)
  # total, while killing ONLY if zero bytes/tree changes occur for idle_cap.
  if [ "$role" = "review" ] || [ "$role" = "audit" ]; then
    local review_cap="${RBOPS_REVIEW_TIMEOUT:-3600}"
    idle_cap="${RBOPS_REVIEW_IDLE_TIMEOUT:-720}"
    case "$call_timeout" in
      ''|*[!0-9]*) ;;
      *) [ "$call_timeout" -gt "$review_cap" ] && call_timeout="$review_cap" ;;
    esac
  fi
  local nowork_count=0 nowork_note="" prev_model="" prev_elapsed=0
  # The chain is a comma-separated queue so a quota abort can put the SAME model
  # back at its head after rotating the key (3 rotations), instead of silently
  # treating an exhausted key as a bad model and advancing past good ones.
  local queue="$models" rotations=0
  while [ -n "$queue" ]; do
    case "$queue" in
      *,*) m="${queue%%,*}"; queue="${queue#*,}" ;;
      *)   m="$queue"; queue="" ;;
    esac
    m="$(printf '%s' "$m" | tr -d ' \r')"
    [ -n "$m" ] || continue
    log "model → $m"
    pre="$(wc -c < "$logfile")"
    local call_started call_elapsed call_msg tree_before tree_after ag_pid=0 stalled=0 quota_stalled=0
    call_started="$(date +%s)"
    tree_before="$(tree_fingerprint)"
    if [ -n "$msg" ]; then
      # The next model is told what happened to the one before it. Without that,
      # a model launched to replace a dead one spends its first minutes looking
      # for work that was never done, and then reports on work it did not do.
      call_msg="$msg"
      [ -n "$nowork_note" ] && call_msg="$nowork_note
$msg"
      local pfile="" msg_bytes
      msg_bytes="$(printf '%s' "$call_msg" | wc -c)"
      if [ "$msg_bytes" -gt 95000 ]; then
        pfile="$PROJECT_DIR/.rbops_prompt.$$.txt"
        printf '%s' "$call_msg" > "$pfile"
        call_msg="Read and execute the full task instructions stored in ${pfile}."
      fi
      (cd "$run_dir" && exec timeout "$call_timeout" opencode run --print-logs --log-level warn --model "$m" "${fwd_args[@]}" "$call_msg") >>"$logfile" 2>&1 &
      ag_pid=$!
    else
      (cd "$run_dir" && exec timeout "$call_timeout" opencode run --print-logs --log-level warn --model "$m" "${fwd_args[@]}") >>"$logfile" 2>&1 &
      ag_pid=$!
    fi
    # Quick probe loop first so sub-second stub runs in smoke tests do not wait 15s.
    local _q
    for _q in 1 2 3 4 5; do
      kill -0 "$ag_pid" 2>/dev/null || break
      sleep 0.1
    done
    local last_activity last_bytes last_tree cur_bytes cur_tree now_ts idle_for eff_idle
    local first_byte_idle="${RBOPS_FIRST_BYTE_IDLE:-600}"
    last_activity="$(date +%s)"
    last_bytes="$(wc -c < "$logfile" 2>/dev/null || echo 0)"
    last_tree="$tree_before"
    while kill -0 "$ag_pid" 2>/dev/null; do
      sleep 15
      kill -0 "$ag_pid" 2>/dev/null || break
      # An exhausted free-tier key makes the CLI retry internally for the whole
      # idle cap (~20-30 min). Detect the limit on the first tick and abort so
      # the chain moves on in seconds instead of burning half an hour. The
      # existing infra_failure classification then advances or rotates exactly
      # as it does for any other 429.
      if tail -c "+$((pre + 1))" "$logfile" 2>/dev/null | grep -qiE \
          '(Free usage limit reached|free usage limit|balance is empty|insufficient quota|quota exceeded|429 Too Many Requests|rate limit exceeded)'; then
        log "model $m reported an exhausted key (quota/rate limit) — aborting the call instead of waiting out the idle cap"
        quota_stalled=1
        kill -TERM "$ag_pid" 2>/dev/null || true
        sleep 2
        kill -KILL "$ag_pid" 2>/dev/null || true
        break
      fi
      now_ts="$(date +%s)"
      cur_bytes="$(wc -c < "$logfile" 2>/dev/null || echo 0)"
      cur_tree="$last_tree"
      [ "$role" = "build" ] && cur_tree="$(tree_fingerprint)"
      if [ "$cur_bytes" != "$last_bytes" ] || [ "$cur_tree" != "$last_tree" ]; then
        last_bytes="$cur_bytes"
        last_tree="$cur_tree"
        last_activity="$now_ts"
      elif [ "$idle_cap" -gt 0 ] 2>/dev/null; then
        eff_idle="$idle_cap"
        if [ "$((cur_bytes - pre))" -le "${RBOPS_BANNER_BYTES:-128}" ] && [ "$cur_tree" = "$tree_before" ] && [ "$first_byte_idle" -gt 0 ] 2>/dev/null && [ "$first_byte_idle" -lt "$eff_idle" ]; then
          eff_idle="$first_byte_idle"
        fi
        idle_for=$(( now_ts - last_activity ))
        if [ "$idle_for" -ge "$eff_idle" ]; then
          stalled=1
          log "model $m stalled (0 bytes output and no tree changes for ${idle_for}s >= ${eff_idle}s) — terminating"
          kill -TERM "$ag_pid" 2>/dev/null || true
          sleep 2
          kill -KILL "$ag_pid" 2>/dev/null || true
          break
        fi
      fi
    done
    wait "$ag_pid" 2>/dev/null
    code=$?
    [ -z "${pfile:-}" ] || rm -f "$pfile"
    [ "$stalled" -eq 1 ] && [ "$code" -eq 0 ] && code=124
    call_elapsed=$(( $(date +%s) - call_started ))
    tree_after="$(tree_fingerprint)"
    post="$(wc -c < "$logfile")"; growth=$((post-pre))
    # An exhausted key is neither a bad model nor "no work": the model never got
    # to try. Rotate and retry the SAME model up to three times, then let the
    # chain advance. This branch must come before the no-work classification,
    # otherwise a quota abort counts as "killed before starting", two of them
    # block the phase for a human, and a spent key blocks work instead of
    # costing seconds.
    if [ "$quota_stalled" -eq 1 ] || tail -c "+$((pre + 1))" "$logfile" 2>/dev/null | key_exhausted -; then
      log "quota/rate limit hit on $m — terminating turn immediately to respawn on a fresh VM (no key/model fallback)"
      return 1
    fi
    # Two independent questions, and either one being yes means NO WORK.
    #
    # The tree is the better question. A model that owes the phase a change and
    # leaves the tree byte-for-byte as it found it has done nothing, whatever it
    # said and whatever the clock says. Phase-062's fix round 3 was exactly that:
    # it read for ten minutes, narrated at length, exited 0, and changed
    # nothing - and the pipeline spent a review round and then BLOCKED the phase
    # over a model that had not touched the work at all.
    #
    # The clock is only needed for the case the tree cannot answer: a model
    # killed EARLY that left something behind, which is work that is not
    # finished.
    #
    # A killed model: 124 is `timeout`, 137 SIGKILL, 141 SIGPIPE, 143 SIGTERM.
    # The runner cancelling a job is a SIGTERM, and a `timeout` firing is a 124.
    local no_work=0 wrote_something=1
    [ "$tree_before" = "$tree_after" ] && wrote_something=0
    #
    # The tree only judges a model that RAN. A model that never got to try -
    # a rate limit, a revoked free tier, a dead model id, or an API stream
    # that hung before emitting anything (`stalled=1` with `growth < 200`) -
    # also leaves the tree untouched; calling that "no work" turns a hung
    # API endpoint into a blocked phase after two models instead of trying
    # the remaining models in the chain or deferring cleanly.
    if [ "$stalled" -eq 1 ] && [ "$wrote_something" -eq 0 ] && { [ "$growth" -lt 200 ] || infra_failure "$logfile"; }; then
      log "model $m stalled before producing any usable work (${growth} bytes) — treating as unusable model"
    elif [ "$role" = "build" ] && [ "$wrote_something" -eq 0 ] \
       && [ "$code" -eq 0 ] && [ "$growth" -ge "${RBOPS_MIN_OUTPUT:-500}" ]; then
      if [ "${RBOPS_ALLOW_CLEAN_RESUME:-0}" = "1" ]; then
        log "model $m verified inherited resumed work and left tree ready to gate (${growth} bytes)"
      else
        no_work=1
        log "model $m ran and changed nothing - the tree is exactly as it found it - so it did NO WORK"
      fi
    elif [ "$code" -eq 143 ]; then
      log "model $m interrupted by SIGTERM (runner shutdown/cancel) — aborting chain without .blocked"
      return 143
    elif [ "$code" -eq 124 ] || [ "$code" -eq 137 ] || [ "$code" -eq 141 ]; then
      if [ "$call_elapsed" -lt "$no_work_seconds" ]; then
        no_work=1
        log "model $m was killed after ${call_elapsed}s - before it could have started fixing (${no_work_seconds}s) - so it did NO WORK"
      else
        log "model $m was killed after ${call_elapsed}s - it had time to work, keeping what it produced"
        return "$code"
      fi
    fi
    if [ "$no_work" -eq 1 ]; then
      nowork_count=$((nowork_count+1))
      prev_model="$m"; prev_elapsed="$call_elapsed"
      if [ "$wrote_something" -eq 0 ]; then
        nowork_note="## THE PREVIOUS ATTEMPT DID NO WORK
The model before you ($prev_model) ran for ${prev_elapsed} seconds and wrote NOTHING at all -
the working tree is exactly as it was before it started - so there is no work of its to
continue and no half-finished attempt to pick up. It may have said a great deal while doing
it. You were launched to REPLACE it, not to resume it.

Start from the finding itself. Do not go looking for work the previous attempt left
behind, and do not report anything as done that you have not done and seen for yourself."
      else
        nowork_note="## THE PREVIOUS ATTEMPT DID NOT FINISH
The model before you ($prev_model) was killed after ${prev_elapsed} seconds, before it could
have finished what it was doing. It left changes behind, but they are partial and
unverified - treat them as a hint, not as work. You were launched to REPLACE it and to
finish the finding, not to resume its attempt.

Read what it left before you change it, and do not report anything as done that you have
not done and seen for yourself."
      fi
      if [ "$nowork_count" -ge 2 ]; then
        log "two models in a row did no work - $nowork_count attempts did nothing - blocking the phase"
        return 76
      fi
      log "dispatching the next model in the chain instead"
      continue
    fi
    # A model can exit 0 having produced nothing — an unknown model id, a free
    # tier that has been revoked, or a CLI that gives up quietly. Accepting exit
    # 0 as success is how a phase "passes" with zero work done, so require BOTH
    # a zero exit AND real output before believing it.
    if [ "$code" -eq 0 ] && [ "$growth" -ge "${RBOPS_MIN_OUTPUT:-500}" ]; then
      log "model ok: $m (${growth} bytes)"; return 0
    fi
    if [ "$code" -eq 0 ]; then
      log "model $m exited 0 but produced only ${growth} bytes — advancing chain"
      tail -4 "$logfile" | sed 's/^/    | /'
      continue
    fi
    if infra_failure "$logfile" || [ "$growth" -lt 200 ]; then
      log "model unusable ($m, exit $code) — advancing chain"
      tail -4 "$logfile" | sed 's/^/    | /'
      continue
    fi
    log "model failed with a real work error ($m, exit $code) — keeping result"
    return "$code"
  done
  log "every model in the chain was unusable — infra problem, not a phase problem"
  return 75          # EX_TEMPFAIL: retry later, do NOT count a phase attempt
}

# Strict classifiers. The bare word "retry" must NOT match, or normal agent
# prose about retrying a build would falsely defer a phase.
infra_failure() {
  grep -qiE 'HTTP[ /]?(429|5[0-9][0-9])|too many requests|rate[ _-]?limit|insufficient[ _-]?quota|quota exceeded|free usage limit|FreeTierError|Upstream request failed|model not found|unknown model|invalid model|no such model|overloaded|upstream error|ECONNRESET|ETIMEDOUT|stream.*(closed|failed)|UnknownError|unexpected server error' "$1"
}

# A fingerprint of the project's working tree: what is changed, what is
# staged, what is committed, and what is untracked. Two fingerprints that differ
# mean the tree is not what it was.
#
# HEAD is part of it because an agent is allowed to commit its own work, and a
# committed fix leaves every file byte-identical - only the commit is new. A
# check that watched file contents alone would call that "nothing happened".
tree_fingerprint() {
  in_project bash -c '
    git rev-parse HEAD 2>/dev/null
    git status --porcelain 2>/dev/null
    git diff HEAD 2>/dev/null
    git ls-files --others --exclude-standard 2>/dev/null | while read -r f; do
      if [ -f "$f" ]; then printf "%s " "$f"; cksum < "$f" 2>/dev/null; fi
    done
  ' 2>/dev/null | cksum
}

# Push work-in-progress every CHECKPOINT_SECS so a timeout or cancellation
# never loses a partial phase.
#
# stdout/stderr MUST be redirected away from the caller. A background job that
# inherits the pipe keeps it open for as long as it sleeps, so `$(dispatch.sh
# ...)` and `dispatch.sh ... | tee` block until the 300s sleep expires — the
# phase appears to hang even though the work finished in seconds.
checkpoint_loop() {
  local phase="$1"
  while sleep "$CHECKPOINT_SECS"; do
    # Everything here is git inside the PROJECT, so the checkpoint captures the
    # agent's work rather than the untouched pipeline repo.
    # Use a temporary GIT_INDEX_FILE so background checkpoints NEVER mutate or
    # reset the live .git/index (which would wipe `git add -N` intent-to-add
    # entries and hide new test files from verify.sh during long cargo test runs).
    in_project bash -c '
      tmp_idx="$(mktemp)"
      cp -f .git/index "$tmp_idx" 2>/dev/null || true
      export GIT_INDEX_FILE="$tmp_idx"
      trap '\''rm -f "$tmp_idx"'\'' EXIT
      tree=$(git add -A >/dev/null 2>&1; git write-tree 2>/dev/null) || exit 0
      commit=$(git commit-tree "$tree" -p HEAD -m "rbops: '"$phase"' checkpoint $(date -u +%s)" 2>/dev/null) || exit 0
      git push -f origin "$commit:refs/heads/rbops-wip/'"$phase"'" >/dev/null 2>&1 || true
    ' || true
  done
}

# A phase with "manual": true cannot be landed by an agent: it needs an
# edit under rbops/, and AGENTS.md hard rule 1 forbids an agent to make
# one. Such a phase is applied by a human and marked .done. Without this
# check the pipeline dispatches it anyway, the agent works in the redblue
# checkout where there is no rbops/ directory to edit, must_touch can never
# be satisfied, and the phase defers forever.
#
# Phase-111 spun on exactly this: 4 attempts, zero work, every one doomed
# before it started. Dispatch had no notion of `manual` at all - the flag
# was only ever read by humans reading the manifest.
is_manual() {
  [ "$("$JQ" -r --arg p "$1" '.phases[]|select(.id==$p)|.manual // false' "$PHASES" 2>/dev/null)" = "true" ]
}

start_checkpoint_loop() {
  local phase="$1"
  checkpoint_loop "$phase" >>"${LOG_DIR}/${phase}.checkpoint.log" 2>&1 &
  CHECK_PID=$!
}

stop_checkpoint_loop() {
  [ -n "${CHECK_PID:-}" ] || return 0
  kill "$CHECK_PID" 2>/dev/null || true
  wait "$CHECK_PID" 2>/dev/null || true
  CHECK_PID=""
}

cmd_run() {
  local phase="${1:?phase required}"
  need_jq
  mkdir -p "$PHASE_ROOT/$phase" "$LOG_DIR"
  local prompt="$PHASE_ROOT/$phase/PROMPT.md"
  [ -f "$prompt" ] || die "no PROMPT.md for $phase — an undeclared prompt is not a phase"

  if has "$phase" .done; then log "$phase already .done"; return 0; fi
  if [ -f "$RBOPS_ROOT/phases/.stop" ]; then log "halted by phases/.stop"; return 0; fi

  # Capture the base BEFORE any resume merge, so the gate judges the phase's
  # END STATE. Work inherited from a previous attempt must count toward the
  # diff and the test quota, or a retry is punished for the tree it was given.
  local base; base="$(in_project git rev-parse HEAD)"

  # The review runs in a separate process, usually in a later job, so the base
  # it diffs against has to be written down. `cmd_review` used to re-derive it
  # from HEAD at review time, by which point the pipeline had committed the
  # phase's work: `git diff base..HEAD` was empty and the reviewer was handed
  # an empty change set for every phase whose work had been committed.
  printf '%s\n' "$base" > "$(marker "$phase" .base)"

  # Two kinds of preserved work exist, and they are NOT equal:
  #
  #   rbops-recovery/<phase>  a COMPLETE attempt that the gate evaluated and
  #                           rejected. Its tests ran. Its tree is coherent.
  #   rbops-wip/<phase>       whatever a TIMED-OUT attempt had written. Partial
  #                           by definition, and may not even compile.
  #
  # Recovery must therefore win. A stale WIP checkpoint outranking a complete
  # attempt made a retry inherit a broken tree: clippy failing, one test, and a
  # #[ignore] the interrupted run had added. The agent dutifully built on it
  # and the phase got worse than starting clean.
  local resumed=0
  # Which preserved work to inherit: the NEWER of the two refs.
  #
  # Recovery wins on QUALITY - a complete attempt the gate evaluated beats a
  # half-written one, and a stale WIP checkpoint outranking a complete attempt
  # once made a retry inherit a broken tree. But it used to win on AGE too,
  # which is wrong: a checkpoint written five minutes ago was ignored in
  # favour of a branch from an earlier attempt.
  #
  # phase-084 lost the same fix round six times to the 300-minute job cap. The
  # work was checkpointed every 300 seconds - once the review phase was
  # covered - and then not used, because recovery was preferred whatever its
  # date.
  #
  # So: take the newer, and let the preflight judge it. The preflight already
  # runs on whatever is inherited, and an inherited diff that does not pass it
  # has its gaps handed to the agent rather than being thrown away.
  local newer_ref=""
  local rec_ts=0 wip_ts=0
  if in_project git rev-parse --verify -q "origin/rbops-recovery/$phase" >/dev/null 2>&1; then
    rec_ts="$(in_project git log -1 --format=%ct "origin/rbops-recovery/$phase" 2>/dev/null || echo 0)"
  fi
  if in_project git rev-parse --verify -q "origin/rbops-wip/$phase" >/dev/null 2>&1; then
    wip_ts="$(in_project git log -1 --format=%ct "origin/rbops-wip/$phase" 2>/dev/null || echo 0)"
  fi
  if [ "$wip_ts" -gt "$rec_ts" ] && [ "$wip_ts" -gt 0 ]; then
    newer_ref="wip"
    log "$phase has newer preserved work on rbops-wip ($wip_ts) than on rbops-recovery ($rec_ts) - taking the newer"
  else
    newer_ref="recovery"
  fi
  if [ "$newer_ref" = "wip" ]; then
    # The ORIGINAL wording and the ORIGINAL commit subject. The subject is what
    # the acknowledgement audit looks for, and the log line is what the smoke
    # suite reads - a WIP resume that says something else is a WIP resume the
    # audit and the suite do not recognise.
    log "squashing WIP checkpoint for $phase (newer preserved work, squashed onto main)"
    if in_project git merge --squash --no-edit -X theirs "origin/rbops-wip/$phase" >/dev/null 2>&1; then
      in_project git commit -q -m "resume $phase: adopt WIP checkpoint" >/dev/null 2>&1 || true
      touch "$(marker "$phase" .checkpoint)"
      resumed=1
    elif [ -n "$(in_project git diff --name-only --diff-filter=U 2>/dev/null)" ]; then
      # Conflicted, and the conflict is in the WORK rather than in the commit
      # history: the checkpoint was taken against a main that has since moved.
      # Hand it to the agent rather than throwing the work away - phase-019's
      # recovery held a 5629-line bytecode VM, and starting clean would mean
      # re-deriving all of it. The gate still decides whether the resolved tree
      # is any good.
      log "resumed from the newer preserved work (rbops-wip/$phase) WITH UNRESOLVED CONFLICTS"
      in_project git diff --name-only --diff-filter=U 2>/dev/null | sed 's/^/    conflict: /' | sed -n '1,10p'
      touch "$(marker "$phase" .recovered)"
      touch "$(marker "$phase" .conflict)"
      resumed=1
    else
      in_project git merge --abort 2>/dev/null || true
      in_project git reset -q --hard HEAD 2>/dev/null || true
      log "the newer preserved work would not apply cleanly - continuing from main"
    fi
  elif in_project git rev-parse --verify -q "origin/rbops-recovery/$phase" >/dev/null 2>&1; then
    # --squash, never a real merge. A real `git merge` records BOTH parents, and
    # when the preserved work came from a WIP checkpoint that branch's history is
    # full of `rbops: phase-NNN checkpoint <ts>` commits. Merging it into the
    # project clone's `main` made those checkpoints ancestors of main, and the
    # next successful push shipped them: six of them are in redblue's history
    # today, carrying unreviewed code. A squash stages the same content and
    # commits it with main as the only parent, so the work is adopted and the
    # checkpoint ancestry never reaches main.
    #
    # --squash also covers the fast-forward case, so this is one path, not two.
    if in_project git merge --squash --no-edit "origin/rbops-recovery/$phase" >/dev/null 2>&1; then
      in_project git commit -q -m "resume $phase: adopt preserved work" >/dev/null 2>&1 || true
      log "resumed from previous attempt (rbops-recovery/$phase, squashed onto main)"
      touch "$(marker "$phase" .recovered)"
      resumed=1
    elif [ -n "$(in_project git diff --name-only --diff-filter=U 2>/dev/null)" ]; then
      # Conflicted. Hand the resolution to the agent rather than throwing the
      # work away: phase-019's recovery held a 5629-line bytecode VM, and
      # starting clean would mean re-deriving all of it. The gate still decides
      # whether the resolved tree is any good.
      log "resumed from previous attempt (rbops-recovery/$phase) WITH UNRESOLVED CONFLICTS"
      in_project git diff --name-only --diff-filter=U 2>/dev/null | sed 's/^/    conflict: /' | sed -n '1,10p'
      touch "$(marker "$phase" .recovered)"
      touch "$(marker "$phase" .conflict)"
      resumed=1
    else
      in_project git merge --abort 2>/dev/null || true
      in_project git reset -q --hard HEAD 2>/dev/null || true
      # The merge was clean this time, so this attempt did not start with
      # unresolved conflicts. The marker says exactly that, and leaving it
      # would divert every later gate failure away from the attempt budget.
      rm -f "$(marker "$phase" .conflict)"
      log "recovery branch present but not usable — starting clean"
    fi
  fi
  if [ "$resumed" -eq 0 ] \
     && in_project git rev-parse --verify -q "origin/rbops-wip/$phase" >/dev/null 2>&1; then
    log "squashing WIP checkpoint for $phase (partial work from a timeout)"
    # --squash here too, for the same reason: rbops-wip/* is nothing but
    # checkpoint commits, and merging it for real is what put six of them into
    # redblue main.
    if in_project git merge --squash --no-edit -X theirs "origin/rbops-wip/$phase" >/dev/null 2>&1; then
      in_project git commit -q -m "resume $phase: adopt WIP checkpoint" >/dev/null 2>&1 || true
      touch "$(marker "$phase" .checkpoint)"
      resumed=1
    else
      in_project git merge --abort 2>/dev/null || true
      in_project git reset -q --hard HEAD 2>/dev/null || true
      log "WIP checkpoint would not apply cleanly — continuing from main"
    fi
  fi

  # =============================================================================
  # PREFLIGHT — the cheap half of the gate, asked BEFORE the model call.
  #
  # Phases 037 and 048 each burned three ~5-hour runs, 24 agent-hours total, and
  # both were CORRECT work refused by a detector: `eval_err` then `label()`,
  # neither recognised by the failure-assert regex. The agent cannot fix that
  # (hard rule 1: it may not touch rbops/). So the question is asked here instead
  # of five hours later, against the tree the agent is about to inherit.
  #
  # It runs ONLY when there is inherited work to judge. A first attempt has no
  # diff yet and nothing to refuse — preflighting that defers every new phase
  # before the agent ever runs, which smoke §3 and §8 both caught.
  #
  # Two outcomes, deliberately different:
  #
  #   * Nothing to judge yet (clean tree, no preserved work) — silent. Every
  #     phase's first attempt looks like this and a warning would be noise.
  #   * A defect the AGENT CANNOT fix (a gate detector, or a manifest that
  #     contradicts its own goal) — hard stop, attempt NOT consumed, .deferred.
  #     The reason is logged so a human sees it in seconds instead of 5 hours.
  #     The full gate still runs after the agent; preflight is an early warning,
  #     never a substitute.
  #
  # Inherited-work blindness is the specific thing this catches: a recovery
  # branch holding a perfect diff, refused only because the gate cannot read it.
  # =============================================================================
  local pf_out pf_rc=0
  if [ "$resumed" -eq 1 ]; then
    pf_out="$(RBOPS_PREFLIGHT=1 RBOPS_PROJECT_DIR="$PROJECT_DIR" RBOPS_PHASES="$PHASES" \
                    RBOPS_BASE_REF="$base" "$VERIFY" "$phase" 2>&1)" || pf_rc=$?
    if [ "$pf_rc" -eq 3 ]; then
      log "$phase PREFLIGHT INCOMPLETE — inherited diff does not yet pass gate; passing gaps to agent"
      printf '%s\n' "$pf_out" | grep -E 'FAIL' | sed 's/^/          /' | sed -n '1,8p'
    elif [ "$pf_rc" -eq 0 ]; then
      log "$phase preflight clean (rc=0)"
      if [ ! -f "$(marker "$phase" .conflict)" ] && [ ! -f "$(marker "$phase" RETRY-NOTE.md)" ] \
         && [ -f "$PROJECT_DIR/phases/$phase/REPORT.md" ]; then
        log "$phase resumed work already includes REPORT.md — checking full verify gate before invoking model"
        normalize_tree
        set -o pipefail
        RBOPS_PROJECT_DIR="$PROJECT_DIR" RBOPS_PHASES="$PHASES" RBOPS_BASE_REF="$base" \
          "$VERIFY" "$phase" 2>&1 | tee "$LOG_DIR/$phase.gateout"
        local resume_vrc=${PIPESTATUS[0]}
        set +o pipefail
        if [ "$resume_vrc" -eq 0 ]; then
          log "$phase resumed work already passes the full verify gate — skipping agent and going straight to review"
          rm -f "$(marker "$phase" .failed)" "$(marker "$phase" .deferred)" "$(marker "$phase" .deferred_attempts)" \
                "$(marker "$phase" .conflict)" "$(marker "$phase" .seen_findings)" "$LOG_DIR/$phase.gateout"
          return 0
        fi
        log "$phase resumed work still fails full verify gate (rc=$resume_vrc) — dispatching model to fix"
      fi
    else
      log "$phase preflight inconclusive (rc=$pf_rc) — continuing to the agent"
    fi
  fi

  # --- STALE FINDING -------------------------------------------------------
  # A phase whose finding is ALREADY FALSE costs a model call to discover that,
  # every single time, and the agent is right to change nothing — which the gate
  # then refuses as an empty diff. Phase-051 spent 21 minutes proving its
  # seven-file S3 finding was stale: the work had been committed weeks earlier by
  # six separate `resume phase-NNN` commits, and `054e0d6 rbops: phase-022` was on
  # main. It would have repeated forever.
  #
  # The signature is cheap to see and needs no model: a phase that has already
  # been attempted (`.attempts` > 0) or resumed (`.recovered`), whose PROJECT tree
  # is CLEAN, has no diff to make. That is not "the agent did nothing" — it is
  # "there is nothing left for this phase to do". A first attempt with a clean
  # tree is the ordinary start of a phase, so it is NOT flagged.
  #
  # This does not decide the finding is stale; it stops a loop. The gate still
  # decides the work, and a human closes the phase — which is exactly what
  # happened to 051, and it took ten minutes instead of twenty per retry.
  #
  # Routed through defer_phase, not a bare touch, so it shares that counter's
  # MAX_DEFERRALS bound: a phase whose tree is legitimately clean mid-retry still
  # gets its attempts, and only a genuinely stuck one reaches .blocked.
  # A resumed attempt is EXCLUDED, and that exclusion is load-bearing. Resuming
  # squashes the preserved work into a commit, so the tree is CLEAN afterwards by
  # construction — a clean tree after a resume says "the work was adopted", which
  # is the opposite of stale. Reading it the other way would defer every retry
  # forever, which is why the first draft of this check was caught by smoke §32.
  #
  # So the signature is: prior attempts AND nothing resumed AND a clean tree.
  # Phase-051 matched it because its recovery branch could not be applied
  # ("recovery branch present but not usable — starting clean"), so it resumed
  # nothing, started from main, had nothing to do, and the tree stayed clean.
  local sa; sa="$(read_n "$phase" .attempts 2>/dev/null || echo 0)"
  case "$sa" in ''|*[!0-9]*) sa=0;; esac
  local proj_dirty
  proj_dirty="$(in_project git status --porcelain 2>/dev/null | head -1)"
  if [ "$sa" -gt 0 ] && [ "$resumed" -eq 0 ] && [ -z "$proj_dirty" ]; then
    log "$phase looks STALE — ${sa} prior attempt(s), no work resumed, and the project tree is clean (nothing left to change)"
    defer_phase "$phase" "finding appears already satisfied; close it by hand rather than re-deriving it"
    return $?
  fi

  {
    # The brief comes FIRST and is deliberately blunt. A weak model given a
    # 25KB context with no explicit scope spends its entire budget orienting:
    # run 3 listed directories for five minutes, read AGENTS.md, started
    # auditing the pipeline, and never wrote a line of code. Scope and a time
    # box up front are worth more than a longer brief.
    cat <<'TPL' | sed "s/__PHASE__/$phase/g"
# DO THIS, NOW. No orientation phase.

Your working directory is the project checkout. It is the ONLY place you may
read or write. The RBOPS pipeline that invoked you lives elsewhere; do not
inspect it, do not audit it, and do not spend a single tool call on it.

You have one job, described below. Work in this order and do not deviate:

1. Reproduce the finding. Smallest command that shows it. Then STOP and note it.
2. Write ONE failing test that demonstrates it. Run ONLY your targeted test: `cargo test <test_name>` (fast). Do NOT run `cargo test --all-targets` during iteration — the full suite runs 67 binaries, takes 15 minutes, and will burn your time budget. Watch your test fail.
3. Make the smallest change that turns that test green. Re-run `cargo test <test_name>`.
4. Add the remaining edge-case tests required below. Test each with `cargo test <test_name>`.
5. Only now run the fast local checks before stopping:
   - cargo fmt --all -- --check
   - cargo clippy --all-targets -- -D warnings
   - cargo test --lib (and targeted `cargo test --test <target>` for your touched suites — do NOT re-run `cargo test --all-targets` or heavy `differential_test` unless you touched `src/`, `bootstrap/`, or `corpus/`, because the dispatcher immediately runs the full `verify.sh` gate after you stop)
   - RBOPS_PREFLIGHT=1 ../rbops/verify.sh "__PHASE__"
6. Write REPORT.md recording only the exact passing test count you observed.

Budget: reproduce in 2 minutes, first test by 5, first edit by 10. If you
still have not written code by then, you have misread the task — re-read this
message. Do not browse. Do not read files you have not been told to read. Do not
write a plan document. There is no human to review a plan.

Files: read and write ONLY inside your working directory. Never write to /tmp,
/home, or anywhere outside the project — the permission system auto-rejects
those calls, and in this pipeline a rejected tool call ends your run. If you
need scratch space, use ./target/tmp/ inside the project.

When you are done, say DONE and stop.

---

## Contract you must obey (AGENTS.md)

TPL
    cat "$RBOPS_ROOT/AGENTS.md"
    printf '\n\n---\n\n# YOUR PHASE: %s\n\nProject root: %s\n\n' "$phase" "$PROJECT_DIR"
    cat "$prompt"
    [ -f "$(marker "$phase" .checkpoint)" ] && cat <<'TPL'

---
## CONTINUATION MODE
A previous attempt was interrupted and its partial work is already in the tree.
DO NOT restart. Inspect what exists, continue from it, finish the phase.
TPL
    if [ "$resumed" -eq 1 ] && [ -n "$pf_out" ] && printf '%s\n' "$pf_out" | grep -q 'FAIL'; then
      cat <<TPL

---
## PREFLIGHT GAPS — fix these first
Preflight checked the inherited work against the gate and found:
$(printf '%s\n' "$pf_out" | grep -E 'FAIL' | sed 's/^/  - /')

Add what is missing (tests, failure assertions, report) so the gate passes at the end.
TPL
    fi
    # Tell the agent what it inherited and, crucially, why the previous attempt
    # failed — otherwise it repeats the same failure. The prior REPORT.md names
    # the failing checks; the gate output below is quoted from the last run.
    if [ -f "$(marker "$phase" .recovered)" ]; then
      if [ -f "$(marker "$phase" .conflict)" ]; then
        cat <<TPL

---
## RESUMED WORK, WITH UNRESOLVED MERGE CONFLICTS — fix these first
Your tree is the previous attempt's work merged onto newer \`main\`, and the merge
did not resolve cleanly. Files containing conflict markers (\`<<<<<\`, \`=======\`,
\`>>>>>>>\`) are already on disk:

$(in_project git diff --name-only --diff-filter=U 2>/dev/null | sed 's/^/  - /')

Before anything else:
1. Open each conflicted file and resolve every marker.
2. Keep BOTH intents. \`main\` has moved since the attempt was parked - usually a
   new phase landed - so its version may contain work the attempt never saw.
   Do not resolve by taking one side wholesale.
3. If the conflicted file is a LIST of entries rather than code, every entry
   from BOTH sides must survive. The one this pipeline keeps hitting is the
   acknowledgement table in tests/unreviewed_work_ack_test.rs: taking one side
   whole drops acknowledgements for commits that are still on main, and the
   audit then refuses the NEXT phase for naming a commit it does contain.
4. Then continue and finish the phase as described below.

The gate decides whether the resolved tree is acceptable. A conflict left
unresolved will fail it.
TPL
      fi
      cat <<TPL

---
## RESUMED WORK — read this before touching anything
A previous attempt's work is already merged into your tree. DO NOT start over
and DO NOT rewrite it from scratch. Your job is to finish what is missing:

1. Run the four gates FIRST, before changing anything, to see the current state.
2. Read phases/$phase/REPORT.md from the previous attempt (harvested below if
   present) to see what it claimed and what the gate actually said.
3. Fix exactly what failed. Add what is missing. Do not remove working code.
TPL
      if [ -f "$RBOPS_ROOT/phases/$phase/REPORT.md" ]; then
        printf '\n### Previous REPORT.md (do not trust its gate claims — verify them)\n\n```\n'
        # Capped: a long-lived phase accumulates a long report (phase-025's
        # reached 91KB), and quoting all of it pushed the whole prompt over the
        # 100KB argv budget — the run deferred without ever calling the model.
        # The agent needs the shape and the latest claims, not the full history.
        emit_capped 15000 "previous REPORT.md for $phase" < "$RBOPS_ROOT/phases/$phase/REPORT.md"
        printf '\n```\n'
      else
        # phase-019 spent three attempts and ~30 minutes re-running an 8-minute
        # model to produce 5629 lines of bytecode VM with 461 green tests, and
        # failed all three times for exactly one reason: it never wrote
        # REPORT.md, so the gate refused a phase with no report. The work was
        # preserved and fine; only the paperwork was missing. Without this line
        # the resumed agent gets "fix exactly what failed" and no report to read,
        # so it cannot know the failure was paperwork rather than code.
        printf '\n### THE PRIOR ATTEMPT HAD NO REPORT.md — that alone failed the phase\n\n'
        printf 'The gate rejects a phase with no REPORT.md, whatever else it achieves.\n'
        printf 'Your code may already be correct and complete. Do NOT rewrite it.\n\n'
        printf 'Your first and cheapest job is to WRITE %s/phases/%s/REPORT.md\n' "$PROJECT_DIR" "$phase"
        printf 'describing the work already in the tree, following AGENTS.md section 4\n'
        printf 'exactly: the "What changed", "Tests added", "Gates" and\n'
        printf '"Known gaps / follow-ups" sections, with real evidence rows.\n'
        printf 'Report the test counts you actually observe. Do not claim a gate you\n'
        printf 'did not run. Only then consider whether the work itself needs changes.\n'
      fi
      # The gate's own verdict from the attempt that just failed. This is the one
      # input that cannot be wrong: it is not a claim about the work, it IS the
      # work's score. Without it the agent gets the previous report (which claims
      # success), a warning not to trust it, and no substitute — which is how
      # phase-082 spent three attempts and ~4.5 hours rediscovering that the gate
      # wanted an edge_* test.
      if [ -s "$LOG_DIR/$phase.gateout" ]; then
        local clean_gate
        clean_gate="$(sed 's/\x1b\[[0-9;]*m//g' "$LOG_DIR/$phase.gateout" 2>/dev/null \
          | grep -vE '^(<<<<<<<|=======|>>>>>>>)' || true)"
        if printf '%s\n' "$clean_gate" | grep -qE '^ *(FAIL|VERIFY FAIL)'; then
          printf '\n### WHAT THE GATE ACTUALLY SAID — this is the real failure\n\n'
          printf 'The lines below are the gate output from the attempt you are resuming.\n'
          printf 'They are the authoritative failure reason. Fix what they name. Do not\n'
          printf 're-derive it, and do not assume the previous REPORT.md describes the\n'
          printf 'problem — it did not.\n\n```\n'
          printf '%s\n' "$clean_gate" \
            | grep -E '^ *(FAIL|WARN)|^test .* FAILED$|panicked at|assertion|left:|right:|remedy:|error(\[.*\])?:|VERIFY FAIL' \
            | head -45 | sed 's/^/  /'
          printf '```\n'
        fi
      fi
      # A human-ordered retry carries a RETRY-NOTE.md. Phase-037 proved why it
      # must be IN the context rather than beside it: the note said the manifest
      # had been corrected, but nothing reads it, so the retry never saw it and
      # re-asserted the previous REPORT.md's stale complaint about criteria that
      # no longer exist. The REPORT warning above says not to trust gate claims;
      # a manifest-defect complaint reads as context rather than a claim, so it
      # slips through. The human note outranks the old report: when they
      # disagree, the note and your own PROMPT.md are authoritative.
      if [ -f "$RBOPS_ROOT/phases/$phase/RETRY-NOTE.md" ]; then
        printf '\n### HUMAN RETRY NOTE — read this before the old REPORT below\n\n'
        printf 'A human ordered this retry and wrote why. When this note, your\n'
        printf 'PROMPT.md and the old REPORT below disagree, this note and your\n'
        printf 'PROMPT.md outrank the old report.```\n'
        emit_capped 8000 "RETRY-NOTE.md for $phase" < "$RBOPS_ROOT/phases/$phase/RETRY-NOTE.md"
        printf '\n```\n'
      fi
    fi
  } > "$LOG_DIR/$phase.ctx"
  cat "$LOG_DIR/$phase.ctx" > "$LOG_DIR/$phase.prompt"   # audit record

  # env_check FIRST: it returns 3 with a marker and a reason for both a missing
  # CLI and a missing key. A hard die here (exit 2, no marker) is how a runner
  # without opencode once looked like a crash rather than a blocked phase.
  env_check "$phase" || return 3
  [ -d "$PROJECT_DIR" ] || { log "FATAL: project dir '$PROJECT_DIR' does not exist"; return 2; }
  CHECK_PID=""
  start_checkpoint_loop "$phase"
  local code
  # --dir points the agent at the PROJECT checkout. Without it the agent runs in
  # the rbops repo, spends its whole budget looking for src/testing/harness.rs,
  # edits nothing, and its output is discarded.
# The attempt clock starts HERE, not at the top of the run: checkout, cache warm
# and select are real minutes that are not the agent's, and charging them to the
# budget is how a watchdog fires on an attempt that has barely begun.
RBOPS_ATTEMPT_START="$(date +%s)"
if [ "${resumed:-0}" -eq 1 ] && { [ "$(in_project git rev-parse HEAD 2>/dev/null || echo "")" != "$base" ] || [ -n "$(in_project git status --porcelain 2>/dev/null)" ]; }; then
  export RBOPS_ALLOW_CLEAN_RESUME=1
else
  unset RBOPS_ALLOW_CLEAN_RESUME
fi
run_agent "$IMPL_MODELS" "$LOG_DIR/$phase.log" "$LOG_DIR/$phase.ctx" \
    --dir "$PROJECT_DIR" --agent build --title "rbops-${phase}"
code=$?
unset RBOPS_ALLOW_CLEAN_RESUME
stop_checkpoint_loop
  if [ "$code" = "76" ]; then
    # Two models in a row were killed before either could start fixing. The
    # phase is not making progress and will not make progress on a third
    # attempt of the same shape, so it is blocked for a human rather than
    # retried. No attempt is consumed: nothing was attempted.
    log "$phase BLOCKED - two models in a row were killed before they could start working"
    tail -6 "$LOG_DIR/$phase.log" | sed 's/^/    | /'
    rm -f "$(marker "$phase" .deferred)" "$(marker "$phase" .deferred_attempts)" \
          "$(marker "$phase" .failed)" "$(marker "$phase" .watchdog)"
    touch "$(marker "$phase" .blocked)"
    return 3
  fi

# --- progress watchdog ------------------------------------------------------
# An attempt can burn its whole budget and produce nothing, and the pipeline
# learns that only at the end. Phase-053 read src/repl/ for 90 minutes and was
# killed with a 0-byte patch. Phase-082 shipped correct code and wrote no tests
# at all, failing the gate's mandatory quota three times over ~4.5 hours.
#
# This runs AFTER the agent exits, against the attempt's own base commit, and
# only ends the attempt when there is nothing to gate. It never shortens a
# budget: a phase that wrote its tests early keeps every remaining minute. If it
# cannot read the project it says so and stays out of it, because a watchdog
# that kills good work is worse than no watchdog.
#
# Diffed against $base and NOT against the worktree, because the agent is
# allowed to commit its own work — a clean worktree after a commit is a finished
# attempt, not an idle one.
if [ ! -f "$RBOPS_ROOT/phases/.stop" ]; then
  # This MUST match RBOPS_MODEL_TIMEOUT in the workflow. It was hardcoded to
  # 5400 while the model call ran 10800, which meant the watchdog was measuring
  # the attempt against a budget two-thirds of the real one and would have fired
  # at 63 minutes of a 180-minute attempt - killing work that was still going.
  # Defaults to the same 10800 the workflow sets.
  budget="${RBOPS_ATTEMPT_BUDGET_SECONDS:-10800}"
  # When the attempt began. Recorded immediately before the agent call so the
  # watchdog measures the attempt and not the run: select, checkout and warm-cache
  # are all real time that is not the agent's.
  elapsed=$(( $(date +%s) - ${RBOPS_ATTEMPT_START:-$(date +%s)} ))
  [ "$elapsed" -lt 0 ] && elapsed=0
  wd_out="$(RBOPS_PROJECT_DIR="$PROJECT_DIR" bash "$RBOPS_ROOT/rbops/progress_watchdog.sh" \
              "$phase" "$base" "$elapsed" "$budget" 2>&1)"
  wd_rc=$?
  case "${wd_rc:-0}" in 0|10) ;; *) wd_rc=0 ;; esac
  [ -n "$wd_out" ] && printf '%s\n' "$wd_out" | sed 's/^/  | /'
  if [ "$wd_rc" -eq 10 ]; then
    log "$phase attempt ended early by the progress watchdog — nothing to gate; no attempt consumed"
    # Deliberately NOT .deferred: nothing was attempted, so this is not a
    # deferral and must not consume the deferral budget either. The phase keeps
    # its state and the next tick re-dispatches it fresh.
    rm -f "$(marker "$phase" .failed)" "$(marker "$phase" .deferred)" \
          "$(marker "$phase" .deferred_attempts)"
    touch "$(marker "$phase" .watchdog)"
    return 1
  fi
  rm -f "$(marker "$phase" .watchdog)"
fi

# Harvest what the agent wrote. The agent's working directory is the PROJECT
# checkout, so anything it wrote to a relative path - REPORT.md, FINDINGS.md -
# lands in the project, not in the pipeline repo where the gate looks. Run 5
# produced a correct REPORT.md in redblue/phases/phase-001/ and the gate reported
# "a phase without a report cannot pass".
for artefact in REPORT.md FINDINGS.md; do
  if [ -f "$PROJECT_DIR/phases/$phase/$artefact" ]; then
    mkdir -p "$RBOPS_ROOT/phases/$phase"
    cp "$PROJECT_DIR/phases/$phase/$artefact" "$RBOPS_ROOT/phases/$phase/$artefact"
    log "harvested $artefact from the project"
  fi
done

  # --- classify -------------------------------------------------------------
  # A dead model chain (75) or an infra-shaped log is a RETRYABLE infra fault.
  # It must never be counted as a phase attempt: nothing was attempted, so
  # burning MAX_ATTEMPTS on it would block a phase that never even ran.
  if [ "$code" = "75" ] || { [ "$code" -ne 0 ] && infra_failure "$LOG_DIR/$phase.log"; }; then
    tail -6 "$LOG_DIR/$phase.log" | sed 's/^/    | /'
    defer_phase "$phase" "infra"
    return $?
  fi

  # --- THE GATE -------------------------------------------------------------
  normalize_tree
  log "running verify gate for $phase"
  # Capture the gate's own verdict to a file the NEXT attempt can read, while
  # still printing it. verify.sh writes both streams, and the diagnostic that
  # matters - the FAIL lines - is the part that gets lost: the next attempt
  # receives the previous REPORT.md (which claims success) plus a warning not to
  # trust it, and nothing about what actually failed. Phase-082 burned three
  # attempts and ~4.5 hours re-deriving a failure the gate had already named in
  # one line: "FAIL no test named edge_* - mandatory".
  #
  # tee, NOT `> file`. Redirecting alone captures the verdict but takes the
  # output off the console, and the run log IS how a human reads the gate -
  # smoke caught that immediately. Both consumers, one execution.
  set -o pipefail
  RBOPS_PROJECT_DIR="$PROJECT_DIR" RBOPS_PHASES="$PHASES" RBOPS_BASE_REF="$base" \
    "$VERIFY" "$phase" 2>&1 | tee "$LOG_DIR/$phase.gateout"
  code=${PIPESTATUS[0]}
  set +o pipefail
  if [ "$code" -ne 0 ]; then
    rm -f "$(marker "$phase" .done)" "$(marker "$phase" .checkpoint)"
    touch "$(marker "$phase" .failed)"
    # A phase resumed with UNRESOLVED CONFLICTS spent this attempt merging the
    # parked attempt onto a newer main, not on its own work: that work was
    # already done. A gate failure there is as likely to be a bad resolution as
    # a bad implementation, and neither should cost the phase one of its three
    # attempts - the phase would block on a merge technicality while its work
    # sat complete on a branch.
    #
    # It defers instead. That is the existing mechanism for "not now, and do not
    # count it": no attempt consumed, and bounded by MAX_DEFERRALS, so the
    # phase ends in a human rather than in a loop.
    if [ -f "$(marker "$phase" .conflict)" ]; then
      defer_phase "$phase" "the inherited work had to be merged onto a newer main and the gate refused the result"
      return $?
    fi
    local a; a="$(read_n "$phase" .attempts)"; bump "$phase" .attempts
    a="$(read_n "$phase" .attempts)"
    if [ "$a" -ge "$MAX_ATTEMPTS" ]; then
      touch "$(marker "$phase" .blocked)"
      log "$phase BLOCKED — gate failed $a/$MAX_ATTEMPTS times. A human must look."
      return 3
    fi
    log "$phase GATE FAILED (attempt $a/$MAX_ATTEMPTS)"
    return 1
  fi

  # gate passed — do NOT mark done yet, the reviewer must sign off first
  rm -f "$(marker "$phase" .failed)" "$(marker "$phase" .deferred)" "$(marker "$phase" .deferred_attempts)"
  # The conflict, if there was one, is resolved now: this attempt did not start
  # with one, so the marker must not outlive it.
  rm -f "$(marker "$phase" .conflict)"
  # The findings this phase has already had reported are only interesting while
  # the phase is being reviewed. Once it is done, the record of them is history.
  rm -f "$(marker "$phase" .seen_findings)"
  log "$phase passed the gate — awaiting review"
  # A green gate means there is no failure left to report, so the verdict file
  # must not survive into a future attempt for this phase. Left in place it
  # would inject a stale FAIL list into the context of whatever runs next.
  rm -f "$LOG_DIR/$phase.gateout"
  return 0
}

# One fingerprint per severity-tagged finding in a review log.
#
# The fingerprint is the finding's TEXT with every number replaced, so a finding
# that moved from line 412 to line 430 is still the same finding, while a
# different finding in the same file is a different fingerprint. Digits are
# what move: line numbers, counts, byte sizes.
finding_fingerprints() {   # finding_fingerprints <review-log>
  grep -E '^[[:space:]]*[0-9]+[.][[:space:]]*\[(BLOCKER|CRITICAL|MAJOR|MINOR|STYLE)\]' "$1" 2>/dev/null \
    | sed -E 's/[0-9]+/#/g; s/[[:space:]]+/ /g' \
    | while IFS= read -r line; do
        printf '%s' "$line" | cksum | awk '{print $1"-"$2}'
      done
}

# -------------------------------------------------------------------- reviewer
cmd_review() {
  local phase="${1:?phase required}"
  mkdir -p "$LOG_DIR"

  # `.stop` is honoured here too. `cmd_select` and `cmd_run` both check it, so a
  # halt during the implement step stopped the pipeline — but a halt that landed
  # while `cmd_review` was already looping did not, and the review went on
  # spending rounds (and model calls) against a tree nobody intends to ship. The
  # gate has already passed at this point, so nothing is lost by stopping: the
  # next tick re-enters review from round 1 on the same tree.
  if [ -f "$RBOPS_ROOT/phases/.stop" ]; then
    log "review halted by phases/.stop — $phase keeps its gate-passed tree for a later tick"
    stop_checkpoint_loop
    return 0
  fi

  # A review whose reviewer would not be read-only does not start. The refusal
  # names the key that would widen it, because the failure it prevents is
  # silent: opencode falls back to default_agent: build and the review runs
  # anyway, and its verdict is trusted.
  if ! assert_reviewer_read_only "$phase"; then
    touch "$(marker "$phase" .blocked)"
    log "$phase BLOCKED — the reviewer would not be read-only; a human must look"
    stop_checkpoint_loop
    return 3
  fi

  local base; base="$(in_project git rev-parse HEAD)"

  # The base the RUN recorded, when this history still has it. The run captures
  # it before any resume merge and writes it down; the review runs in a
  # separate process, often after the pipeline committed the phase's work, so
  # re-deriving the base from HEAD at review time produced an empty diff and a
  # reviewer with nothing to read.
  local recorded; recorded="$(read_line "$phase" .base)"
  if [ -n "$recorded" ] && in_project git cat-file -e "${recorded}^{commit}" 2>/dev/null; then
    base="$recorded"
    log "$phase review diffs against the base the run recorded: ${recorded:0:7}"
  fi
  local round=0

  # The fix rounds below edit the project, and this job can be killed while
  # they work: GitHub's job timeout does not run the steps after it, so the
  # tree those rounds built was never committed and never pushed. It was
  # simply lost, and the next attempt re-derived it.
  #
  # The checkpoint loop pushes the project tree to rbops-wip/<phase> every 300
  # seconds. It used to run only for the IMPLEMENT phase, which left the fix
  # rounds as the one stretch of a phase's work with nothing protecting it.
  # phase-084 lost the same fix round six times to the 300-minute job cap.
  start_checkpoint_loop "$phase"
  local checkpoint_stopped=0

  # Rounds 1..MAX may fix; round MAX+1 reviews ONLY. The loop used to end after
  # the last fix, so that fix was never reviewed: phase-025 blocked with a
  # fully-fixed, gate-green tree because no round 5 existed to confirm round
  # 4's fix. A verification-only round closes that gap without reopening the
  # loop — nothing after it can fix, so it can only approve or block.
  local max_fix="${RBOPS_MAX_REVIEW_ROUNDS:-3}" verify_round gate_green=1
  verify_round=$((max_fix + 1))
  while [ "$round" -lt "$verify_round" ]; do
    round=$((round+1))
    if [ "$round" -ge "$verify_round" ]; then
      log "verification-only review round $round for $phase (no fixes after this)"
    else
      log "review round $round for $phase"
    fi

    # The reviewer agent is read-only AND has no shell, so it cannot run
    # `git diff`. The change set has to be handed to it, and it must be the
    # COMPLETE change set: committed, unstaged and untracked. Reading only
    # `base..HEAD` hides any work the phase left uncommitted, which is exactly
    # the work most worth reviewing.
local rctx="$LOG_DIR/$phase.review.$round.ctx"
    {
      printf '# Review request - round %s of phase %s\n\n' "$round" "$phase"
      printf 'The gate is green. Your job is to find what is still wrong.\n'
      printf 'CRITICAL EFFICIENCY REQUIREMENT: You have a hard budget of at most 12 tool calls.\n'
      printf 'Do NOT explore unrelated modules. Gradually emit your findings as you inspect files.\n'
      printf 'You MUST finish and emit the final "REVIEW VERDICT:" line before ending your session.\n\n'
      printf 'The contract below is authoritative and is inlined here on purpose:\n'
      printf 'dispatch runs you with --dir pointing at the redblue checkout, which ships\n'
      printf 'its own opencode.json at the checkout root. opencode merges the project\n'
      printf 'config over the global one, so that file is the one your agent block is\n'
      printf 'read from. The reviewer agent is declared there with mode "%s" and\n' \
        "$(reviewer_config_mode)"
      printf 'with these keys denied: %s.\n' "$(reviewer_denied_keys)"
      printf 'Referring you to a config file or an .opencode/agent/*.md path meant you\n'
      printf 'ran with NO contract for every phase.\n\n'
      printf -- '---\n\n'
      cat "$RBOPS_ROOT/rbops/agents/reviewer.md" 2>/dev/null \
        || printf '!! THE REVIEWER CONTRACT IS MISSING. Treat this review as INVALID.\n'
      printf -- '\n---\n\n'
      printf '## Change set for phase %s\n\n' "$phase"
      printf '### File list (always complete — content below may be capped)\n\n```\n'
      in_project git diff --no-color --numstat "$base"..HEAD 2>/dev/null || printf '(none committed)\n'
      in_project git diff --no-color --numstat 2>/dev/null || printf '(none uncommitted)\n'
      printf '```\n\n## 1. Committed changes (%s..HEAD)\n\n```diff\n' "$base"
      in_project git diff --no-color "$base"..HEAD 2>/dev/null | emit_capped 30000 'committed diff' || printf '(none)\n'
      printf '```\n\n## 2. Uncommitted tracked changes\n\n```diff\n'
      in_project git diff --no-color 2>/dev/null | emit_capped 15000 'uncommitted diff' || printf '(none)\n'
      printf '```\n\n## 3. Untracked files (capped at 8KB each, 15KB total)\n\n'
      # The TOTAL cap is the one that matters: per-file caps alone are unbounded
      # (25 files x 8KB sailed past the 100KB argv budget and deferred a real
      # phase-025 review). Files past the budget are still listed by name — and
      # the file list above is always complete — so nothing is silently hidden.
      {
      # git collapses a wholly-untracked directory to ONE `?? dir/` line. Without
      # expansion the reviewer sees `(unreadable)` for every new file in a new
      # directory — exactly where a phase like bootstrap/ puts its work.
      in_project git status --porcelain 2>/dev/null | grep '^??' | sed 's/^?? //' | while read -r f; do
        if [ -d "$PROJECT_DIR/$f" ]; then
          find "$PROJECT_DIR/$f" -type f | sort | while read -r gf; do
            rel="${gf#$PROJECT_DIR/}"
            printf -- '--- %s\n```\n' "$rel"
            emit_capped 8000 "untracked file $rel" < "$gf"
            printf '```\n'
          done
        elif [ -f "$PROJECT_DIR/$f" ]; then
          printf -- '--- %s\n```\n' "$f"
          emit_capped 8000 "untracked file $f" < "$PROJECT_DIR/$f"
          printf '```\n'
        else
          printf -- '--- %s\n(unreadable)\n' "$f"
        fi
      done
      } | emit_capped 15000 'review section 3 (untracked files)'
      printf '\n## 4. The phase REPORT.md (capped)\n\n'
      if [ -f "$RBOPS_ROOT/phases/$phase/REPORT.md" ]; then
        emit_capped 10000 "phase $phase REPORT.md" < "$RBOPS_ROOT/phases/$phase/REPORT.md"
      else
        printf '(missing)\n'
      fi
    } > "$rctx"
    # Defense in depth: the section budgets above sum to ~80KB worst case, but
    # if that arithmetic ever drifts, say so LOUDLY here rather than discovering
    # it as another E2BIG. The 100KB argv guard remains the backstop.
    rctx_bytes="$(wc -c < "$rctx")"
    if [ "$rctx_bytes" -gt 90000 ]; then
      log "WARNING: review ctx for $phase is ${rctx_bytes} bytes — over the 90KB internal budget"
    fi

    RBOPS_AGENT_ROLE=review run_agent "$REVIEW_MODELS" "$LOG_DIR/$phase.review.$round.log" "$rctx" \
        --dir "$PROJECT_DIR" --agent reviewer --title "rbops-review-${phase}-${round}"

    local rc_round=$?
    if [ "$rc_round" = "75" ] || [ "$rc_round" = "76" ] || { [ "$rc_round" -ne 0 ] && infra_failure "$LOG_DIR/$phase.review.$round.log"; }; then
      log "review round $round: model chain unusable (exit $rc_round) — deferring, no attempt consumed"
      defer_phase "$phase" "model chain unusable in review round $round"
      local rc=$?
      stop_checkpoint_loop
      return "$rc"
    fi

    # --- parse the review -------------------------------------------------------
    # The rule is asymmetric ON PURPOSE. The old logic was: "no `[SEVERITY]` tag
    # found, therefore clean". That is not a review, it is an absence of one, and
    # it silently shipped phase-013, whose review contained six real defect
    # classes - a descending `for` range that never executes, an uncharged
    # recursion path that can overflow the Rust stack, env-coupled tests that fail
    # under REDBLUE_MAX_STEPS - all written as prose with no tags, so all of it was
    # discarded and the phase was marked done.
    #
    # A review that cannot be parsed must not be able to approve anything.
    local rlog="$LOG_DIR/$phase.review.$round.log"

    # An unverified BLOCKER is a claim, not a check, and the pipeline treats a
    # BLOCKER as "the phase cannot ship". A guess that stops a good phase costs
    # more than the defect it hypothesises: a fix pass, a re-review, and
    # sometimes the phase. Phase-062 was blocked on a BLOCKER claiming the
    # debugger could not stop the program, while a test in the repository
    # asserted that it could.
    #
    # So a BLOCKER without a VERIFIED marker is downgraded to MAJOR, IN THE LOG,
    # where a human reading the review can see that it happened. The log is the
    # record; rewriting it silently would leave the record lying about what the
    # reviewer said.
    #
    # MAJOR blocks exactly as BLOCKER does, so this changes the finding's
    # weight and not the phase's fate. That is the intent: an unverified claim
    # is still fixed, and still cannot be ignored, but it is no longer the
    # reviewer's strongest word.
    local unverified_blockers
    unverified_blockers="$(grep -E '\[BLOCKER\]' "$rlog" 2>/dev/null | grep -cv 'VERIFIED')"
    unverified_blockers="${unverified_blockers:-0}"
    if [ "$unverified_blockers" -gt 0 ]; then
      sed -i -E '/\[BLOCKER\]/ { /VERIFIED/! s/\[BLOCKER\]/[MAJOR]/; }' "$rlog" 2>/dev/null || true
      log "review round $round: $unverified_blockers BLOCKER(s) carried no VERIFIED marker - downgraded to MAJOR"
    fi

    local has_sev has_clean has_verdict blocking
    # NOTE: no `|| echo 0` here. `grep -c` already prints 0 on no match (and
    # exits 1 doing it), so `|| echo 0` would append a SECOND line and leave
    # "0\n0" in the variable, which breaks every `[ ... -gt 0 ]` below.
    has_sev="$(grep -coE '\[(BLOCKER|CRITICAL|MAJOR|MINOR|STYLE)\]|\*\*?(BLOCKER|CRITICAL|MAJOR|MINOR|STYLE)\*\*?|(^|[^A-Za-z])(BLOCKER|CRITICAL|MAJOR):' "$rlog" 2>/dev/null)"; has_sev="${has_sev:-0}"
    has_clean="$(grep -ciE 'FINDINGS: *none|REVIEW VERDICT: *CLEAN' "$rlog" 2>/dev/null)"; has_clean="${has_clean:-0}"
    has_verdict="$(grep -ciE '^[[:space:]]*REVIEW VERDICT: *(CLEAN|FINDINGS)' "$rlog" 2>/dev/null)"; has_verdict="${has_verdict:-0}"
    # MAJOR blocks, exactly as BLOCKER and CRITICAL do. AGENTS.md section 5 says
    # BLOCKER and MAJOR findings "are then fixed by a fresh implementer run, and
    # the full gate is run again", and section 5's reviewer contract says a phase
    # with open BLOCKER/MAJOR findings is not .done. This regex counted only
    # BLOCKER and CRITICAL, so a review whose only finding was tagged [MAJOR]
    # fell through to the `has_sev` branch below and shipped.
    #
    # That is not hypothetical: logs/phase-080.review.3.log ends with a [MAJOR] at
    # src/parser.rs:1813 and `REVIEW VERDICT: FINDINGS 1`, and `touch
    # phases/phase-080/.done` ran in the same minute.
    blocking="$(grep -coE '\[(BLOCKER|CRITICAL|MAJOR)\]|\*\*?(BLOCKER|CRITICAL|MAJOR)\*\*?|(^|[^A-Za-z])(BLOCKER|CRITICAL|MAJOR):' "$rlog" 2>/dev/null)"; blocking="${blocking:-0}"

    # A review that reports the SAME findings again, after the fix rounds had a
    # chance to fix them, is not converging. It is the cycle that never ends:
    # the reviewer says the same thing, the fix agent changes something else,
    # and the next round says the same thing again.
    #
    # This is measured, not counted. Persisting the round number across attempts
    # would be the obvious thing and it is WRONG: a phase whose review finds
    # something NEW each round is making progress, and cutting it off after N
    # rounds in total would block exactly the work that is going somewhere.
    # phase-084 found different findings in every round (1, 2, 1, 4, 1) and was
    # converging slowly; a round counter would have killed it.
    #
    # So what is remembered is WHICH findings have been reported, and the phase
    # is blocked only when a round brings nothing new. A round that brings
    # anything new is progress and the phase carries on, however many rounds
    # that takes.
    local seen_marker; seen_marker="$(marker "$phase" .seen_findings)"
    if [ "$blocking" -gt 0 ]; then
      local all_seen=1 any_finding=0 fp
      while IFS= read -r fp; do
        [ -n "$fp" ] || continue
        any_finding=1
        grep -qxF "$fp" "$seen_marker" 2>/dev/null || all_seen=0
      done <<< "$(finding_fingerprints "$rlog")"
      if [ "$any_finding" -eq 1 ] && [ "$all_seen" -eq 1 ]; then
        log "$phase BLOCKED - review round $round reported only findings the fix rounds have already seen: the review is not converging"
        touch "$(marker "$phase" .blocked)"
        stop_checkpoint_loop
        return 3
      fi
      finding_fingerprints "$rlog" >> "$seen_marker" 2>/dev/null || true
    fi

    if [ "$blocking" -gt 0 ]; then
      if [ "$round" -ge "$verify_round" ]; then
        bump "$phase" .attempts
        local va; va="$(read_n "$phase" .attempts)"
        if [ "$va" -ge "$MAX_ATTEMPTS" ]; then
          touch "$(marker "$phase" .blocked)"
          log "$phase BLOCKED - verification round still finds blocking findings (attempt $va/$MAX_ATTEMPTS)"
          stop_checkpoint_loop
          return 3
        fi
        log "$phase verification round still finds blocking findings (attempt $va/$MAX_ATTEMPTS) — retrying"
        stop_checkpoint_loop
        return 1
      fi
      log "review round $round: $blocking blocking finding(s) - fixing"
    elif [ "$has_clean" -gt 0 ]; then
      log "review round $round: explicit CLEAN verdict - shipping"
      break
    elif [ "$has_sev" -gt 0 ]; then
      log "review round $round: findings present, none blocking (MINOR/STYLE only) - shipping"
      break
    elif [ "$has_verdict" -gt 0 ]; then
      log "review round $round: verdict line present but no findings and no CLEAN - shipping"
      break
    else
      # No verdict, no severities, no clean marker. Either the model rambled, or
      # it never received the contract. Either way this is not a sign-off.
      log "review round $round INVALID - no verdict line, no severity tags, no clean marker"
      if [ "$round" -ge "$verify_round" ]; then
        log "$phase BLOCKED - reviewer never produced a parseable verdict in $round rounds"
        touch "$(marker "$phase" .blocked)"
        stop_checkpoint_loop
        return 3
      fi
      log "retrying review with an explicit re-request"
      continue
    fi

    # --- did the fix pass actually address the finding? ---------------------
    # A fix pass is another model run, and it can report a fix it did not make.
    # phase-015 burned three review rounds on one defect: the pass wrote
    # "| src/formatter.rs | +40 -10 | **run 3 (this round)** - the `catch`
    # BLOCKER" into its own summary while leaving the `if let Some(var)` arm
    # exactly as it was. The reviewer was right to re-report it every time.
    #
    # So verify mechanically: hash every file the blocking findings cite, run the
    # fix, hash again. If not one cited file changed, the pass did not attempt the
    # finding, and looping again just burns ~11 minutes to learn the same thing.
    # Block immediately with that reason instead.
    local cited; cited="$(mktemp)"
    grep -oE '[A-Za-z0-9_][A-Za-z0-9_./-]*\.(rs|rb|md|json|toml)' "$rlog" 2>/dev/null \
      | grep -vE '^(Cargo\.lock|Cargo\.toml)$' | sort -u > "$cited" || true
    local before after touched=0 f
    local before_tree after_tree
    before="$(mktemp)"; after="$(mktemp)"
    while read -r f; do
      [ -n "$f" ] || continue
      if [ -f "$PROJECT_DIR/$f" ]; then
        printf '%s %s\n' "$(cksum < "$PROJECT_DIR/$f" | awk '{print $1"-"$2}')" "$f" >> "$before"
      fi
    done < "$cited"
    if [ -s "$before" ]; then
      # Two different numbers, and the log reported the larger one under the
      # smaller one's name. `cited` is every file path the reviewer MENTIONED
      # anywhere - including in its own narration and in findings that are not
      # blocking - while the findings block names the files a fix has to touch.
      # A review naming 19 files and finding 3 read as "19 cited, 4 fixed" and
      # looked like the model was ignoring most of them.
      # A file is "named in the findings" when it appears on a line that
      # carries a severity. Not when it appears under a FINDINGS: heading:
      # a reviewer that writes one finding and no heading has still named a
      # file in a finding, and counting the heading would say zero.
      local mentioned only_findings
      mentioned="$(wc -l < "$cited")"
      only_findings="$(grep -E '\[(BLOCKER|CRITICAL|MAJOR|MINOR|STYLE)\]' "$rlog" 2>/dev/null \
        | grep -oE '[A-Za-z0-9_][A-Za-z0-9_./-]*\.(rs|rb|md|json|toml)' \
        | grep -vE '^(Cargo\.lock|Cargo\.toml)$' | sort -u | wc -l | tr -d ' ')"
      log "fix round $round: ${only_findings:-0} file(s) named in the findings, ${mentioned} mentioned by the reviewer"
    fi
    # Taken BEFORE the fix pass, so it can be compared with the one after it.
    before_tree="$(tree_fingerprint)"
    # Scope snapshot: how many lines does this fix round add to the phase?
    # A single BLOCKER fix that adds ~1000 lines is not a fix, it is a rewrite
    # wearing a fix's clothes — phase-020 grew +990/+1118 lines per round while
    # test count barely moved (+10 total). Visibility only, never a gate: a big
    # fix can be legitimate, but an ever-growing diff across rounds is how scope
    # creep hides inside a passing gate.
    local added_before
    added_before="$(in_project git diff --numstat "$base" 2>/dev/null | awk '{s+=$1} END{print s+0}')"

    log "applying review fixes"
    local fctx="$LOG_DIR/$phase.fix.$round.ctx"
    {
      printf '# Fix the review findings for phase %s (round %s)\n\n' "$phase" "$round"
      printf 'Read the reviewer output below and fix every BLOCKER, CRITICAL, and MAJOR finding.\n'
      printf 'Do not weaken any gate. Do not add #[ignore], `// skip`, or an'
      printf ' allow(clippy:: suppression. Do not delete a test.\n'
      printf 'Then run `cargo fmt --all -- --check`, `cargo clippy --all-targets -- -D warnings`, targeted tests (`cargo test --lib` and touched `cargo test --test <file>`), and `RBOPS_PREFLIGHT=1 ../rbops/verify.sh "%s"` — do NOT re-run `cargo test --all-targets` yourself (the dispatcher runs the full gate right after you finish).\n\n' "$phase"
      printf '## Reviewer output\n\n'
      if grep -qE '^FINDINGS:' "$LOG_DIR/$phase.review.$round.log" 2>/dev/null; then
        sed -n '/^FINDINGS:/,$p' "$LOG_DIR/$phase.review.$round.log" | emit_capped 60000 "reviewer findings"
      elif [ -f "$LOG_DIR/$phase.review.$round.log" ]; then
        tail -c 60000 "$LOG_DIR/$phase.review.$round.log"
      fi
    } > "$fctx"
    run_agent "$IMPL_MODELS" "$LOG_DIR/$phase.fix.$round.log" "$fctx" \
        --dir "$PROJECT_DIR" --agent build --title "rbops-fix-${phase}-${round}"
    local rc_fix=$?
    if [ "$rc_fix" = "75" ] || { [ "$rc_fix" -ne 0 ] && infra_failure "$LOG_DIR/$phase.fix.$round.log"; }; then
      log "fix round $round: model chain / infra quota failure — deferring"
      rm -f "$cited" "$before" "$after"
      defer_phase "$phase" "infra/quota failure in fix round $round"
      local rc=$?
      stop_checkpoint_loop
      return "$rc"
    fi

    while read -r f; do
      [ -n "$f" ] || continue
      if [ -f "$PROJECT_DIR/$f" ]; then
        printf '%s %s\n' "$(cksum < "$PROJECT_DIR/$f" | awk '{print $1"-"$2}')" "$f" >> "$after"
      fi
    done < "$cited"
    if [ -s "$before" ]; then
      touched="$(join -j 2 -o 1.1,2.1 <(sort -k2 "$before") <(sort -k2 "$after") 2>/dev/null \
                | awk '$1 != $2 {print $1}' | wc -l | tr -d ' ')"
      # Whether the WORKING TREE changed at all, and not only whether a cited
      # file changed. A fix that lands in a file the findings did not name is
      # still a fix, and a fix the agent committed leaves every file
      # byte-identical and only the HEAD different - both read as "no attempt"
      # to a check that watches file contents alone. Phase-062 was blocked by
      # exactly that: a fix pass that read for ten minutes and changed nothing,
      # next to a fix pass that changed a file the findings had not mentioned.
      after_tree="$(tree_fingerprint)"
      if [ "${touched:-0}" -eq 0 ] && [ "$before_tree" = "$after_tree" ]; then
        log "fix round $round DID NOT TOUCH any file cited by the findings:"
        sed 's/^/    /' "$cited" | sed -n '1,8p'
        log "the pass reported progress without editing the code under review — not retrying"
        rm -f "$cited" "$before" "$after"
        touch "$(marker "$phase" .blocked)"
        log "$phase BLOCKED - fix pass never addressed the findings"
        stop_checkpoint_loop
        return 3
      fi
      if [ "${touched:-0}" -eq 0 ]; then
        log "fix round $round: no cited file changed, but the working tree did - treating it as an attempt"
      else
        log "fix round $round: $touched cited file(s) actually changed"
      fi
    fi
    if [ "$rc_fix" = "76" ]; then
      if infra_failure "$LOG_DIR/$phase.fix.$round.log"; then
        log "fix round $round: exit 76 caused by infra/quota — deferring"
        rm -f "$cited" "$before" "$after"
        defer_phase "$phase" "infra/quota exit 76 in fix round $round"
        local rc=$?
        stop_checkpoint_loop
        return "$rc"
      fi
      log "fix round $round: models failed to finish fixes (exit 76) — blocking phase"
      rm -f "$cited" "$before" "$after"
      touch "$(marker "$phase" .blocked)"
      stop_checkpoint_loop
      return 3
    fi
    local added_after fix_delta
    added_after="$(in_project git diff --numstat "$base" 2>/dev/null | awk '{s+=$1} END{print s+0}')"
    fix_delta=$((added_after - added_before))
    if [ "$fix_delta" -gt 500 ]; then
      log "fix round $round added ${fix_delta} lines to the phase diff — disproportionate for a fix round? scope check only, not failing on this"
    fi
    rm -f "$cited" "$before" "$after"

    # Keep the pipeline's copy of REPORT.md / FINDINGS.md in sync with any
    # edits made during the fix round before re-gating and re-reviewing.
    for artefact in REPORT.md FINDINGS.md; do
      if [ -f "$PROJECT_DIR/phases/$phase/$artefact" ]; then
        mkdir -p "$RBOPS_ROOT/phases/$phase"
        cp "$PROJECT_DIR/phases/$phase/$artefact" "$RBOPS_ROOT/phases/$phase/$artefact"
        log "re-harvested $artefact after fix round $round"
      fi
    done

    # --- re-gate after fixes. Mandatory. -----------------------------------
    normalize_tree
    log "re-running verify gate after review fixes"
    set -o pipefail
    RBOPS_PROJECT_DIR="$PROJECT_DIR" RBOPS_PHASES="$PHASES" RBOPS_BASE_REF="$base" \
      "$VERIFY" "$phase" 2>&1 | tee "$LOG_DIR/$phase.gateout"
    local vrc=${PIPESTATUS[0]}
    set +o pipefail
    if [ "$vrc" -eq 0 ]; then
      gate_green=1
      log "gate still green after fixes"
    else
      gate_green=0
      log "gate red after fixes — review loop continues"
    fi
  done

if grep -qE '\[(BLOCKER|CRITICAL)\]|\*\*?(BLOCKER|CRITICAL)\*\*?|(^|[^A-Za-z])(BLOCKER|CRITICAL):' "$LOG_DIR/$phase.review.$round.log" 2>/dev/null; then
    touch "$(marker "$phase" .blocked)"
    log "$phase BLOCKED - blocking findings survive $round review round(s)"
    stop_checkpoint_loop
    return 3
  fi

  if [ "${gate_green:-1}" -ne 1 ]; then
    log "$phase gate is STILL RED after review fixes — refusing to mark .done or ship to main"
    rm -f "$(marker "$phase" .done)"
    touch "$(marker "$phase" .failed)"
    bump "$phase" .attempts
    local ga; ga="$(read_n "$phase" .attempts)"
    if [ "$ga" -ge "$MAX_ATTEMPTS" ]; then
      touch "$(marker "$phase" .blocked)"
      log "$phase BLOCKED — gate stayed red after review fixes (attempt $ga/$MAX_ATTEMPTS)"
      stop_checkpoint_loop
      return 3
    fi
    log "$phase GATE FAILED after review fixes (attempt $ga/$MAX_ATTEMPTS)"
    stop_checkpoint_loop
    return 1
  fi

  # `.done` is the ONLY completion signal cmd_select reads, so the moment it is
  # written the phase must be incapable of looking unfinished. Clearing the
  # failure markers here rather than in cmd_run is deliberate: a phase can reach
  # review with `.failed` still set (the gate clears it, but a resumed attempt
  # that fails again and then passes leaves the sequence easy to get wrong), and
  # phase-015 shipped to redblue twice with `.done` absent and `.failed` present,
  # so it was queued for a third attempt against work already merged.
  rm -f "$(marker "$phase" .failed)" "$(marker "$phase" .blocked)" "$(marker "$phase" .deferred)" \
        "$(marker "$phase" .deferred_attempts)" "$(marker "$phase" .checkpoint)"
  touch "$(marker "$phase" .done)"
  [ -f "$(marker "$phase" .done)" ] || { log "$phase FAILED to write .done"; return 3; }
  in_project git push -q origin "HEAD:refs/heads/rbops-wip/DELETE_${phase}" 2>/dev/null || true
  in_project git push -q origin ":refs/heads/rbops-wip/$phase" 2>/dev/null || true
  log "$phase DONE"

  # On the live path: the workflow calls select + run + review, never tick.
  maybe_audit
  stop_checkpoint_loop
  return 0
}

# ----------------------------------------------------------------------- audit
# The phase-generating loop. The auditor is the only writer of phases.json.
cmd_audit() {
  local reason
  if ! reason="$(toolchain_ok)"; then
    log "audit SKIPPED — $reason"
    return 3
  fi
  mkdir -p "$LOG_DIR"
  log "audit pass — generating new phases from measured evidence"
  # The auditor runs with --dir at the PIPELINE root, not the project. It is the
  # only component allowed to write rbops/phases.json, and the project checkout
  # lives one level down, so pointing it at redblue/ made its own write
  # impossible - it was told to append to a file outside its working directory,
  # which every other agent is forbidden to touch. From here it can read the
  # project at ./redblue and write exactly one file: rbops/phases.json.
  cat "$RBOPS_ROOT/rbops/agents/auditor.md" > "$LOG_DIR/audit.ctx"
  {
    printf '\n\n---\n\n# AUDIT REQUEST\n\n'
    printf 'The contract above is authoritative and inlined on purpose: dispatch runs\n'
    printf 'you with an explicit working directory, so `--agent auditor` cannot be\n'
    printf 'relied on to carry it.\n\n'
    printf 'Working directory: %s (the pipeline root)\n' "$RBOPS_ROOT"
    printf 'Project under audit: ./redblue  (READ-ONLY - do not modify it)\n'
    printf 'You may write exactly ONE file: rbops/phases.json\n\n'
    printf 'MEASURE the project, DIFF reality against its SPEC/ROADMAP, SAFETY-AUDIT\n'
    printf 'the pipeline, then APPEND evidence-backed phases to rbops/phases.json.\n'
    printf 'Every phase needs a real file:line. Do not invent work.\n'
  } >> "$LOG_DIR/audit.ctx"
  RBOPS_AGENT_ROLE=audit run_agent "$AUDIT_MODELS" "$LOG_DIR/audit.log" "$LOG_DIR/audit.ctx" \
      --dir "$RBOPS_ROOT" --title "rbops-audit"
  local code=$?
  if [ "$code" = "75" ]; then
    log "audit DEFERRED — model chain unusable"
    return 42
  fi
  if "$JQ" empty "$PHASES" 2>/dev/null; then
    log "phases.json still valid JSON after audit"
  else
    log "FATAL: audit corrupted phases.json — reverting"
    # Restore the manifest in the PIPELINE repo, which is where it lives.
    ( cd "$RBOPS_ROOT" && git checkout -- "$PHASES" ) 2>/dev/null || true
    return 1
  fi
  # an audit that invents phases with no evidence is a failed audit
  if [ "$code" -ne 0 ]; then log "audit agent exited $code"; return "$code"; fi
  if [ -x "$RBOPS_ROOT/rbops/gen-prompts.sh" ] || [ -f "$RBOPS_ROOT/rbops/gen-prompts.sh" ]; then
    JQ="$JQ" RBOPS_PHASES="$PHASES" bash "$RBOPS_ROOT/rbops/gen-prompts.sh" >/dev/null 2>&1 \
      && log "regenerated PROMPT.md files from updated phases.json" \
      || log "WARNING: gen-prompts.sh returned non-zero after audit"
  fi
  return 0
}

# --- periodic audit ---------------------------------------------------------
# Extracted from cmd_tick, where it was DEAD CODE: the workflow drives
# `select` + `run` and never calls `tick`, so the every-N-phases trigger had
# never fired once in the project's life. It is called from cmd_review now,
# which is on the live path.
maybe_audit() {
  local every done_n
  every="$("$JQ" -r '.audit.every_n_phases' "$PHASES" 2>/dev/null)"
  [ -n "$every" ] && [ "$every" -gt 0 ] 2>/dev/null || every=8
  done_n="$(ls -d "$PHASE_ROOT"/*/.done 2>/dev/null | wc -l | tr -d ' ')"
  [ "$done_n" -gt 0 ] || return 0
  if [ "$((done_n % every))" -eq 0 ]; then
    log "audit due — $done_n phases done (every $every)"
    cmd_audit || log "audit failed"
  fi
}

# ----------------------------------------------------------------------- tick
cmd_tick() {
  need_jq
  local phase; phase="$(cmd_select | tail -1)"
  if [ -z "$phase" ]; then log "idle"; return 0; fi

  local rc=0
  cmd_run "$phase"    || rc=$?
  case "$rc" in
    0)  cmd_review "$phase" || rc=$? ;;
    42) log "deferred — retrigger will retry" ;;
    3)  log "blocked — retrigger will surface it" ;;
    *)  log "run failed ($rc)" ;;
  esac

  # queue drained and nothing blocked => stop chaining, save minutes
  if [ -z "$(cmd_select | tail -1)" ]; then log "queue drained — no retrigger"; return 0; fi

  if [ "${RBOPS_RETRIGGER:-1}" = "1" ] && [ -n "${GITHUB_TOKEN:-}" ]; then
    sleep "${RBOPS_BACKOFF:-10}"
    gh api -X POST -H "Accept: application/vnd.github+json" \
      "/repos/${GITHUB_REPOSITORY}/dispatches" \
      -f "event_type=rbops_tick" \
      -f "client_payload[phase]=${phase}" \
      -f "client_payload[rc]=${rc}" >/dev/null 2>&1 \
      || log "re-dispatch failed — the cron safety net will retry"
  fi
  return "$rc"
}

case "${1:-}" in
  select) cmd_select ;;
  run)    shift; acquire_lock; cmd_run "$@" ;;
  review) shift; acquire_lock; cmd_review "$@" ;;
  audit)  acquire_lock; cmd_audit ;;
  tick)   acquire_lock; cmd_tick ;;
  stop)   mkdir -p "$RBOPS_ROOT/phases"; touch "$RBOPS_ROOT/phases/.stop"; log "HALTED — remove phases/.stop to resume" ;;
  resume) rm -f "$RBOPS_ROOT/phases/.stop"; log "RESUMED" ;;
  status) need_jq
          # Sort numerically: manifest order is a convenience for humans, and the
  # dispatcher must not jump the queue when a phase is appended.
  "$JQ" -r '.phases[].id' "$PHASES" | tr -d '\r' | sort -t- -k2 -n | while read -r id; do
            st="pending"
            for m in .done .failed .deferred .blocked; do has "$id" "$m" && st="${m#.}"; done
            printf '%-12s %-9s %-9s %s\n' "$id" \
              "$( "$JQ" -r --arg p "$id" '.phases[]|select(.id==$p)|.severity' "$PHASES")" "$st" \
              "$( "$JQ" -r --arg p "$id" '.phases[]|select(.id==$p)|.title' "$PHASES")"
          done ;;
  *) sed -n '2,20p' "$0"; exit 2 ;;
esac
