#!/usr/bin/env bash
# Run the SQLcl regression tests against one SQLcl version.
# Usage: regression/run.sh <sqlcl-version> [--mode readable|apexlang] [issue-id ...]
#   e.g. regression/run.sh 26.1                  all active tests, both APEX modes
#        regression/run.sh 26.2 002              one test, in every mode it has
#        regression/run.sh 26.3 --mode apexlang  only the APEXlang-mode pass
# The test database selects the configuration (configurations.json: APEX, ORDS and database
# version ranges), which names the test project's branch and baseline tag and the SQLcl
# versions it tests.
# The database is reset once; tests run in passes, one per APEX export mode, each on its own
# branch from BASELINE_TAG (see the isolation note below):
#   readable  the baseline as it is: tests without "modes", and those with modes.readable
#   apexlang  baseline + apex.apexlang=true: tests with modes.apexlang
# Results: regression/results/<configuration>/<version>/results.md and results.json
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

[[ $# -ge 1 ]] || die "usage: $0 <sqlcl-version> [--mode readable|apexlang] [issue-id ...]"
label=$1; shift
modes=$APEX_MODES
partial=false
if [[ ${1:-} == --mode ]]; then
  [[ -n ${2:-} && " $APEX_MODES " == *" $2 "* ]] || die "--mode must be one of: $APEX_MODES"
  modes=$2 partial=true
  shift 2
fi
(($#)) && partial=true
require_tools
load_config
use_sqlcl "$label"

# Configuration: selected by the APEX, ORDS and database versions of the test database
env_log=$(mktemp)
select_configuration "$env_log"
require_sqlcl_in_configuration
require_baseline_tag

CONFIG_DIR="$REG_ROOT/results/$CONFIG_ID"
OUT_DIR="$CONFIG_DIR/$SQLCL_VERSION"
LOG_ROOT="$OUT_DIR/logs"
[[ $partial == true ]] || rm -rf "$LOG_ROOT"
mkdir -p "$LOG_ROOT"
mv "$env_log" "$LOG_ROOT/environment.log"
echo "SQLcl $SQLCL_VERSION, configuration $CONFIG_ID (APEX $ENV_APEX, ORDS ${ENV_ORDS:-unknown}, database $ENV_DB)"
echo "Test repo $TEST_REPO, branch $BASE_BRANCH at $BASELINE_TAG, APEX modes: $modes"
run_start=$SECONDS

# Prior version: the newest results/<configuration>/<version> below this one, in the same
# configuration only. Each test's outcome compares its result with the result the same test
# (and mode) had there. The first version of a configuration has none, so its failures are
# NEW ISSUE even when an earlier configuration had them too.
prior_version=$(config_versions "$CONFIG_ID" | { cat; echo "$SQLCL_VERSION"; } | sort -uV \
  | awk -v v="$SQLCL_VERSION" '$0 == v { print p; exit } { p = $0 }')
prior_results='{}'
if [[ -n $prior_version ]]; then
  prior_results=$(jq -c 'reduce .results[] as $r ({}; .["\($r.id)/\($r.mode // "")"] = $r.result)' \
    "$CONFIG_DIR/$prior_version/results.json")
  echo "Prior version: $prior_version"
else
  echo "Prior version: none (first version of configuration $CONFIG_ID)"
fi

repo() { git -C "$TEST_REPO" "$@"; }

[[ -z $(repo status --porcelain) ]] || die "test repo has uncommitted changes: $TEST_REPO"

# Pre-test state: reset/reset.sh (git + database), or the project's own RESET_CMD,
# run in the test project with the SQLcl version under test on PATH.
# stdin is an empty pipe: SQLcl crashes at startup (yet exits 0) when stdin is the
# Windows NUL device, as it is for many agents and schedulers.
reset_baseline() {
  local log=$1 reset
  if [[ -n ${RESET_CMD:-} ]]; then
    repo checkout -q "$BASE_BRANCH"
    reset=(eval "$RESET_CMD")
  else
    reset=(bash "$REG_ROOT/reset/reset.sh")
  fi
  echo "Resetting baseline: ${RESET_CMD:-reset/reset.sh}"
  if ! : | (cd "$TEST_REPO" && "${reset[@]}") 2>&1 | tee "$log" | sed 's/^/  | /'; then
    die "reset failed, see $log"
  fi
  ! grep -q 'Exception' "$log" || die "reset threw a Java exception, see $log"
  [[ $(repo rev-parse HEAD) == $(repo rev-parse "$BASELINE_TAG^{commit}") ]] \
    || die "reset did not put $BASE_BRANCH on $BASELINE_TAG"
  [[ -z $(repo status --porcelain) ]] || die "test repo not clean after reset"
  [[ $(sql_value "select 'ready' from dual") == ready ]] \
    || die "cannot query as $SQLCL_CONN after reset, see $RUN_DIR/sql_value.log"
  dirty=false
}

# Isolation is by branch: every pass and every isolated test starts from its own branch, and
# an export with -o writes only the objects it names, so leftovers elsewhere in the database
# do not matter. The database is reset once per run, and again only before a test with
# "resetBefore": true (e.g. a full schema export) when another test ran since the last reset.
# app_intact: the baseline application is still installed as it was (tests that change it
# restore it in their trap); if not, the next test gets a reset.
app_intact() {
  [[ $(apex_page_count "${APEX_SPARE_PAGE:-100}") == 1 ]]
}

# Test branches. Only the latest run of a version (in a configuration) keeps its branches.
# After each test, what it left behind is committed there as evidence.
repo branch --list "regression-$CONFIG_ID-$SQLCL_VERSION-*" --format='%(refname:short)' \
  | xargs -r git -C "$TEST_REPO" branch -q -D
RUN_BRANCH="regression-$CONFIG_ID-$SQLCL_VERSION-$(date +%Y%m%d-%H%M%S)"
commit_evidence() {
  [[ $(repo branch --show-current) == "$TEST_BRANCH" ]] || repo checkout -q -f "$TEST_BRANCH"
  repo add -A
  repo commit -q -m "$1" >/dev/null || true
}
finish_branch() {
  commit_evidence "Regression run SQLcl $SQLCL_VERSION (interrupted)"
  repo checkout -q "$BASE_BRANCH"
}

if (($#)); then ids=$(printf '%s\n' "$@" | jq -R . | jq -sc .); else ids='[]'; fi
rows="$LOG_ROOT/rows.txt"
: >"$rows"

export RUN_DIR=$LOG_ROOT
reset_baseline "$LOG_ROOT/reset.log"

for mode in $modes; do
  # Tests of this pass, in area order; a test with modes gets that mode's fields
  tests=$(jq -r --argjson ids "$ids" --arg mode "$mode" '
    def rank: {"project": 1, "export": 2, "stage": 3, "apex": 4, "deploy": 5}[.area] // 9;
    map(select(.active and (($ids | length) == 0 or (.id as $i | $ids | index($i) != null))))
    | map(if .modes then (if .modes[$mode] then . + .modes[$mode] + {mode: $mode} else empty end)
          elif $mode == "readable" then . + {mode: ""}
          else empty end)
    | sort_by(rank, .id)[]
    | [.id, .mode, .area, .kind // "bug", .severity // "", .testFrom // "", .introducedIn // "",
       .fixedIn // "", .script // "", .title, .forumUrl // .articleUrl // "",
       (.resetBefore // false | tostring), (.resetAfter // false | tostring)] | join("\u001f")
  ' "$REG_ROOT/tests.json")
  [[ -n $tests ]] || continue

  echo "== APEX mode: $mode"
  export RUN_DIR="$LOG_ROOT/$mode"
  mkdir -p "$RUN_DIR"
  rm -f "$RUN_DIR/apex-export.done"
  unset MODE_BASE

  # Each pass on its own branch from BASELINE_TAG; no database reset between passes
  [[ -z $(repo status --porcelain) ]] || die "test repo not clean before the $mode pass"
  export TEST_BRANCH=$RUN_BRANCH
  [[ $mode == readable ]] || TEST_BRANCH="$RUN_BRANCH-$mode"
  repo checkout -q -b "$TEST_BRANCH" "$BASELINE_TAG"
  trap finish_branch EXIT

  # The mode's own baseline: a commit on BASELINE_TAG with only the mode's settings
  mode_note=
  if [[ $mode == readable ]]; then
    set_apex_mode readable || die "the baseline sets apex.apexlang=true; readable mode needs it unset"
  elif set_apex_mode "$mode" "$RUN_DIR/mode.log"; then
    commit_all "APEX mode $mode: apex.apexlang=true"
    export MODE_BASE
    MODE_BASE=$(repo rev-parse HEAD)
  else
    mode_note="apex.apexlang not supported by SQLcl $SQLCL_VERSION"
    repo checkout -q -- .
    echo "  $mode_note: tests of this mode are not run"
  fi

  # Fields are separated by \x1f: unlike tab, read keeps empty fields between non-blank separators
  while IFS=$'\x1f' read -r id tmode area kind severity test_from introduced fixed script title url reset_before reset_after; do
    workaround_result= seconds=
    # Before introducedIn: not run, unless testFrom says the behaviour existed and worked then
    applies=true
    if [[ -n $introduced ]] && ! ver_ge "$SQLCL_VERSION" "$introduced"; then
      [[ -n $test_from ]] && ver_ge "$SQLCL_VERSION" "$test_from" || applies=false
    fi
    prior=$(jq -r --arg k "$id/$tmode" '.[$k] // ""' <<<"$prior_results")

    if [[ -n $mode_note ]]; then
      result=SKIP comment=$mode_note
    elif [[ $applies == false ]]; then
      result=SKIP comment="introduced in $introduced"
    elif [[ -z $script ]]; then
      result=MANUAL comment="no script: run the prompt in tests.json by hand"
    else
      if [[ $reset_before == true && $dirty == true ]]; then
        echo "     reset before $id (resetBefore)"
        commit_evidence "Before the reset for test $id"
        reset_baseline "$RUN_DIR/reset-$id.log"
        repo checkout -q -f "$TEST_BRANCH"
      fi
      printf '%-4s %-8s %-6s %-3s running: %s\n' "$id" "${tmode:-–}" "$area" "$severity" "$title"
      export COMMENT_FILE="$RUN_DIR/$id.comment" WORKAROUND_FILE="$RUN_DIR/$id.workaround" APEX_MODE=$mode
      rm -f "$COMMENT_FILE" "$WORKAROUND_FILE"
      # The test's output goes to its log and, indented, to the screen while it runs
      set +e
      test_start=$SECONDS
      bash "$REG_ROOT/$script" 2>&1 </dev/null | tee "$RUN_DIR/$id.log" | sed -u 's/^/     | /'
      rc=${PIPESTATUS[0]}
      seconds=$((SECONDS - test_start))
      set -e
      [[ ! -s $WORKAROUND_FILE ]] || workaround_result=$(tr -d '\r' <"$WORKAROUND_FILE" | head -1)
      if [[ -s $COMMENT_FILE ]]; then
        comment=$(tr -d '\r' <"$COMMENT_FILE" | awk 'NR > 1 { printf "; " } { printf "%s", $0 }')
      else
        comment=$(tail -1 "$RUN_DIR/$id.log" | tr -d '\r')
      fi
      case $rc in 0) result=PASS ;; 1) result=FAIL ;; *) result=ERROR ;; esac
      commit_evidence "Test $id${tmode:+ ($tmode)}: $result"
      dirty=true
      # A test that deploys ("resetAfter": true) leaves the database changed: reset straight away
      if [[ $reset_after == true ]]; then
        echo "     reset after $id (resetAfter)"
        reset_baseline "$RUN_DIR/reset-after-$id.log"
        repo checkout -q -f "$TEST_BRANCH"
      elif [[ -n $tmode ]] && ! app_intact; then
        comment+="; WARNING: application $APEX_APP_ID not as in the baseline after the test (page ${APEX_SPARE_PAGE:-100} missing), database reset"
        reset_baseline "$RUN_DIR/reset-after-$id.log"
        repo checkout -q -f "$TEST_BRANCH"
      fi
    fi

    # Outcome from the prior version's result; a prior SKIP, MANUAL or ERROR counts as none
    case "$prior/$result" in
      */SKIP)      outcome="N/A" ;;
      */MANUAL)    outcome="MANUAL" ;;
      */ERROR)     outcome="ERROR" ;;
      PASS/PASS)   outcome="OK" ;;
      PASS/FAIL)   outcome="REGRESSION" ;;
      FAIL/FAIL)   outcome="STILL FAILING" ;;
      FAIL/PASS)   outcome="FIXED" ;;
      */PASS)      outcome="OK" ;;
      */FAIL)      outcome="NEW ISSUE" ;;
    esac
    printf '%-4s %-8s %-6s %-3s %-5s %-13s %5s %s%s\n' "$id" "${tmode:-–}" "$area" "$severity" "$result" "$outcome" \
      "${seconds:+${seconds}s}" "$comment" "${workaround_result:+ [workaround $workaround_result]}"
    printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\n' "$id" "$tmode" "$area" "$kind" \
      "$severity" "$title" "$url" "$prior" "$result" "$outcome" "$comment" "$workaround_result" "$seconds" >>"$rows"
  done <<<"$tests"

  trap - EXIT
  repo checkout -q "$BASE_BRANCH"
done
[[ -s $rows ]] || die "no matching active tests"

# The test branches hold each test's evidence; delete them unless KEEP_TEST_BRANCHES=true
branch_note="$RUN_BRANCH*"
if [[ ${KEEP_TEST_BRANCHES:-false} != true ]]; then
  repo branch --list "$RUN_BRANCH" "$RUN_BRANCH-*" --format='%(refname:short)' \
    | xargs -r git -C "$TEST_REPO" branch -q -D
  branch_note="$RUN_BRANCH* (deleted after the run)"
fi

# Results. A partial run (selected tests or one mode) replaces only its rows in results.json.
baseline=$(repo rev-parse --short "$BASELINE_TAG^{commit}")
run_date=$(date '+%Y-%m-%d %H:%M')
new=$(jq -Rn --arg date "$run_date" '[inputs | split("\u001f")
  | {id: .[0], mode: .[1], area: .[2], kind: .[3], severity: .[4], title: .[5], url: .[6],
     prior: .[7], result: .[8], outcome: .[9], comment: .[10], workaround: (.[11] // ""),
     seconds: (.[12] // "" | if . == "" then null else tonumber end), date: $date}]' <"$rows")
old='[]'
# Only rows of this configuration are kept: a results.json without it predates the configuration
if [[ $partial == true && -f $OUT_DIR/results.json ]] \
  && [[ $(jq -r '.configuration // ""' "$OUT_DIR/results.json") == "$CONFIG_ID" ]]; then
  old=$(jq '.results' "$OUT_DIR/results.json")
fi
jq -n --argjson old "$old" --argjson new "$new" --arg sqlcl "$SQLCL_RELEASE" \
  --arg version "$SQLCL_VERSION" --arg date "$run_date" --arg prior "$prior_version" \
  --argjson seconds $((SECONDS - run_start)) --arg partial "$partial" \
  --arg baseline "$BASELINE_TAG ($baseline)" --arg branch "$branch_note" \
  --arg config "$CONFIG_ID" --arg label "$CONFIG_LABEL" \
  --arg apex "$ENV_APEX" --arg ords "$ENV_ORDS" --arg db "$ENV_DB" '
  def key: "\(.id)/\(.mode // "")";
  ($new | map(key)) as $keys
  | { sqlcl: $sqlcl, version: $version, configuration: $config, configurationLabel: $label,
      environment: {apex: $apex, ords: $ords, db: $db},
      date: $date, priorVersion: $prior,
      runSeconds: $seconds, partialRun: ($partial == "true"), baseline: $baseline, testBranch: $branch,
      results: ($old | map(select(key as $k | $keys | index($k) | not))) + $new
               | sort_by(.id, .mode // "") }
' >"$OUT_DIR/results.json"
write_results_md "$OUT_DIR"

echo "Results: $OUT_DIR/results.md"
