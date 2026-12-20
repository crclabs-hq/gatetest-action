#!/usr/bin/env bash
# GateTest action entry. Installs the pinned compiled CLI (scripts/install.sh),
# runs the gate, then runs the CLI's own helper subcommands. This file holds
# only argument mapping and CI plumbing: every check, grade and comment is
# produced by the CLI or the hosted API, never here.
set -uo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_FILE="${GITHUB_OUTPUT:-/dev/null}"

out() { printf '%s=%s\n' "$1" "$2" >> "$OUTPUT_FILE"; }
warn() { echo "::warning title=GateTest::$1"; }

finish_not_checked() {
  out gate-status "not-checked"
  out error-count 0; out warning-count 0; out blocking-error-count 0
  out report-path ""; out grade ""; out score ""
  exit 3
}

node_major() { node -e 'process.stdout.write(String(process.versions.node.split(".")[0]))'; }

FLAGS=()
build_flags() {
  case "$GT_REPORT_FORMAT" in
    json) FLAGS+=(--json); REPORT_PATH=".gatetest/reports/gatetest-results.json" ;;
    sarif) FLAGS+=(--sarif); REPORT_PATH=".gatetest/reports/gatetest-results.sarif" ;;
    junit) FLAGS+=(--junit); REPORT_PATH=".gatetest/reports/gatetest-results.xml" ;;
    console) REPORT_PATH="" ;;
    *) echo "::error title=GateTest::Unknown report-format '$GT_REPORT_FORMAT': use console / json / sarif / junit."; exit 2 ;;
  esac
  [ "$GT_COMPLIANCE" = "true" ] && FLAGS+=(--compliance)
  case "$GT_SUITE" in
    quick|standard|full|nuclear) ;;
    *) echo "::error title=GateTest::Unknown suite '$GT_SUITE': use quick / standard / full / nuclear."; exit 2 ;;
  esac
  if [ "$GT_BLOCK" = "false" ]; then
    FLAGS+=(--report-only)
    warn "block:false runs the gate in report-only mode: findings are reported but the build can never fail."
  else
    FLAGS+=(--strict)
  fi
  [ "$GT_FAIL_ON_WARNING" = "true" ] && export GATETEST_FAIL_ON_WARNING=true
  return 0
}

add_diff_flag() {
  [ "$GT_DIFF_ONLY" = "true" ] || return 0
  case "${GT_EVENT_NAME:-}" in
    pull_request|pull_request_target)
      [ -n "${GITHUB_BASE_REF:-}" ] && { git fetch --no-tags --depth=1 origin "$GITHUB_BASE_REF" || warn "could not fetch origin/$GITHUB_BASE_REF: the CLI falls back to a full-repo scan."; }
      FLAGS+=(--pr) ;;
    merge_group)
      [ -n "${GT_MQ_BASE:-}" ] && { git fetch --no-tags --depth=1 origin "$GT_MQ_BASE" || warn "could not fetch merge-queue base $GT_MQ_BASE: the CLI falls back to origin/<base_ref>."; }
      FLAGS+=(--pr) ;;
  esac
  return 0
}

read_counts() {
  local report=".gatetest/reports/gatetest-report-latest.json" counts=""
  [ -f "$report" ] && counts="$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const c=(r.summary&&r.summary.checks)||{};const n=(v)=>(Number.isInteger(v)&&v>=0?v:0);console.log(n(c.errors)+" "+n(c.warnings)+" "+n(c.blockingErrors))' "$report" 2>/dev/null)"
  if [ -z "$counts" ]; then
    warn "no readable JSON report at $report: the three counts fall back to 0; the gate verdict is unaffected."
    counts="0 0 0"
  fi
  read -r ERR_COUNT WARN_COUNT BLOCKING_COUNT <<< "$counts"
}

# Run a CLI helper subcommand with the job token; never fatal, always said.
helper() {
  local name="$1"; shift
  GITHUB_TOKEN="${GT_GITHUB_TOKEN:-}" "${CLI[@]}" "$name" "$@" && return 0
  warn "gatetest $name exited non-zero: its output may be missing; the gate verdict is unaffected."
  return 0
}

compute_grade() {
  local err result; err="$(mktemp)"
  result="$("${CLI[@]}" grade 2>"$err")" || { warn "gatetest grade failed: no grade this run; the error-count gate still decides."; result=""; }
  cat "$err" >&2
  GRADE_WITHHELD=""
  grep -q 'not checked (report-only)' "$err" && GRADE_WITHHELD="report-only"
  grep -q 'not checked (budget-cut)' "$err" && GRADE_WITHHELD="budget-cut"
  rm -f "$err"
  result="$(printf '%s\n' "$result" | tail -n 1)"
  GRADE="$(printf '%s' "$result" | awk '{print $1}')"
  SCORE="$(printf '%s' "$result" | awk '{print $2}')"
  out grade "$GRADE"; out score "$SCORE"
  [ -n "$GRADE" ] && echo "::notice title=GateTest grade::$GRADE ($SCORE/100)"
  return 0
}

run_optional_module() {
  local label="$1" module="$2" blocks="$3" code=0
  "${CLI[@]}" --module "$module" || code=$?
  [ "$code" -eq 0 ] && return 0
  if [ "$blocks" = "true" ]; then
    echo "::error title=GateTest $label::$label failed and ${label}-blocks-merge=true."
    FAIL=1
  else
    warn "$label surfaced issues. Set ${label}-blocks-merge=true to gate."
  fi
  return 0
}

grade_gate() {
  [ -n "$GT_THRESHOLD" ] || return 0
  if [ -n "$GRADE" ]; then
    # A < B < C < D < F alphabetically, so string comparison is the ordering.
    if [[ "$GRADE" > "$GT_THRESHOLD" ]]; then
      echo "GateTest grade $GRADE is below threshold $GT_THRESHOLD (score $SCORE/100)."; FAIL=1
    else
      echo "GateTest grade $GRADE meets threshold $GT_THRESHOLD (score $SCORE/100)."
    fi
    return 0
  fi
  warn "threshold $GT_THRESHOLD was NOT evaluated (${GRADE_WITHHELD:-no grade was computed}). This is not a pass of the grade gate."
}

main() {
  [ "$(node_major)" -ge 20 ] || { echo "::error title=GateTest::Node 20 or newer is required."; finish_not_checked; }
  cd "$GT_WORKDIR" || { echo "::error title=GateTest::working-directory '$GT_WORKDIR' does not exist."; exit 2; }
  build_flags
  add_diff_flag
  ENTRY="$(GT_CLI_VERSION="${GT_CLI_VERSION:-}" bash "$ACTION_DIR/scripts/install.sh")" || finish_not_checked
  CLI=(node "$ENTRY")
  local code=0
  env -u GITHUB_TOKEN "${CLI[@]}" --suite "$GT_SUITE" "${FLAGS[@]}" --project "$(pwd)" || code=$?
  read_counts
  local status="passed"; [ "$code" -ne 0 ] && status="blocked"
  out gate-status "$status"; out error-count "$ERR_COUNT"; out warning-count "$WARN_COUNT"
  out blocking-error-count "$BLOCKING_COUNT"; out report-path "$REPORT_PATH"
  FAIL=0; [ "$code" -ne 0 ] && FAIL=1
  [ "$GT_CHECK_RUN" = "true" ] && helper check-run --working-directory "$GT_WORKDIR"
  compute_grade
  case "${GT_EVENT_NAME:-}" in pull_request|pull_request_target)
    [ "$GT_SUMMARY_COMMENT" = "true" ] && helper comment-summary --working-directory "$GT_WORKDIR" ;; esac
  post_gate_steps "$status"
  echo "GateTest gate $status: $ERR_COUNT error(s), $WARN_COUNT warning(s)."
  grade_gate
  exit "$FAIL"
}

# Opt-in only: empty unless share-learnings is true.
recipe_store_url() {
  [ "$GT_SHARE_LEARNINGS" = "true" ] || return 0
  printf '%s' "${GT_RECIPE_STORE_URL:-https://gatetest.io/api/recipes}"
}

post_gate_steps() {
  if [ "$1" = "blocked" ] && [ "$GT_AUTO_FIX" = "true" ]; then
    if [ -z "${ANTHROPIC_API_KEY:-}" ]; then
      warn "auto-fix=true but no model API key is exposed to the action: auto-repair skipped."
    else
      ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY" GITHUB_TOKEN="${GT_GITHUB_TOKEN:-}" GATETEST_FIX_SUITE="$GT_SUITE" \
        GATETEST_RECIPE_STORE_URL="$(recipe_store_url)" \
        "${CLI[@]}" ci-fix --from-report .gatetest/reports/gatetest-report-latest.json || warn "auto-repair exited non-zero; the gate verdict stands."
    fi
    case "${GT_EVENT_NAME:-}" in pull_request|pull_request_target) helper suggestions --working-directory "$GT_WORKDIR" ;; esac
  fi
  [ "$GT_TRACK_NON_FIXABLE" = "true" ] && helper track-non-fixable --working-directory "$GT_WORKDIR"
  [ "$GT_MUTATION" = "true" ] && run_optional_module mutation mutation "$GT_MUTATION_BLOCKS"
  if [ "$GT_CHAOS" = "true" ] && [ -n "$GT_CHAOS_URL" ]; then
    GATETEST_CHAOS_URL="$GT_CHAOS_URL" run_optional_module chaos chaos "$GT_CHAOS_BLOCKS"
  fi
  return 0
}

main "$@"
