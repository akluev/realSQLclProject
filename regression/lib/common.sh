#!/usr/bin/env bash
# Shared helpers for run.sh and the issue tests (issues/<id>/test.sh).
# Issue tests end with pass/fail/error (exit 0/1/2); the message is the result comment,
# written to COMMENT_FILE (set by run.sh) so cleanup output after it does not replace it.

REG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { echo "ERROR: $*" >&2; exit 2; }

# require_tools: stop at once when a command the suite relies on is missing
require_tools() {
  local tool missing=()
  for tool in git jq sed awk grep find sort tar tr paste cut wc xargs; do
    type -P "$tool" >/dev/null || missing+=("$tool")   # -P: executables only, not the jq wrapper
  done
  ((${#missing[@]} == 0)) || die "missing required command(s): ${missing[*]}"
  printf '1.10\n1.9\n' | sort -V >/dev/null 2>&1 || die "sort does not support -V (version sort)"
}

# jq without the carriage returns that Windows builds put at the end of every line
jq() { command jq "$@" | tr -d '\r'; }

# The first verdict wins: a helper failing later in an EXIT trap must not replace it
comment() { echo "$*"; [[ -z ${COMMENT_FILE:-} || -s $COMMENT_FILE ]] || echo "$*" >"$COMMENT_FILE"; }
pass()  { comment "$*"; exit 0; }
fail()  { comment "$*"; exit 1; }
error() { comment "$*"; exit 2; }
# workaround <works|"does not work"> <detail>: the test's check of the issue's workaround. Reported
# in its own column; the verdict comes only from the documented command.
workaround() {
  echo "workaround $1: $2"
  [[ -z ${WORKAROUND_FILE:-} ]] || echo "$1: $2" >"$WORKAROUND_FILE"
}
# apex_export_workaround <log>: the documented workaround for the APEX export bugs (001-003):
# apex export -f into f<id> after project export. It overwrites the shared export
# (export_apex_app), so the next test that needs it exports again.
apex_export_workaround() {
  rm -f "$RUN_DIR/apex-export.done"
  echo "apex export -applicationid $APEX_APP_ID -exptype APEXLANG -dir $(apex_app_path) -f" \
    | sqlcl_script "$1"
}
# warn: add a note to the comment, e.g. from cleanup that runs after the verdict
warn()  { echo "WARNING: $*" >&2; [[ -z ${COMMENT_FILE:-} ]] || echo "WARNING: $*" >>"$COMMENT_FILE"; }

load_config() {
  local cfg="${REG_CONFIG:-$REG_ROOT/config.sh}"
  [[ -f $cfg ]] || die "missing $cfg (copy config.example.sh and edit it)"
  local selected_branch=${BASE_BRANCH:-} selected_tag=${BASELINE_TAG:-}
  # shellcheck source=/dev/null
  source "$cfg"
  local v
  for v in TEST_REPO SQLCL_CONN APEX_SCHEMA APEX_WORKSPACE APEX_APP_ID; do
    [[ -n ${!v:-} ]] || die "$v is not set in $cfg"
    export "${v?}"
  done
  # The branch and baseline tag come from the configuration the database selects (kept when a
  # parent script, such as run.sh calling reset.sh, has selected it already)
  if [[ -n ${CONFIG_ID:-} ]]; then
    BASE_BRANCH=$selected_branch BASELINE_TAG=$selected_tag
  elif [[ -n ${BASE_BRANCH:-}${BASELINE_TAG:-} ]]; then
    echo "NOTE: BASE_BRANCH and BASELINE_TAG in $cfg are ignored: each configuration in configurations.json names its own" >&2
    unset BASE_BRANCH BASELINE_TAG
  fi
  for v in SCHEMA_CONN APEX_SPARE_PAGE APEX_TITLE_PAGE RESET_CMD KEEP_TEST_BRANCHES SHOW_SQLCL_OUTPUT; do
    [[ -z ${!v:-} ]] || export "${v?}"
  done
}

# SQL: the SQLcl launcher. On Windows (Git Bash, MSYS, Cygwin) the native sql.exe, as Windows
# users run it; the bash launcher bin/sql has Git Bash quirks of its own (e.g. a winpty bridge
# that refuses piped stdin).
SQL=sql
case $(uname) in
  MINGW* | MSYS* | CYGWIN*) SQL=sql.exe ;;
esac

# use_sqlcl <version-label>: put that SQLcl first on PATH and set SQLCL_VERSION (e.g. 26.1.2)
use_sqlcl() {
  local var="SQLCL_HOME_${1//./_}"
  local home="${!var:-}"
  [[ -n $home && -x $home/bin/$SQL ]] || die "no SQLcl for $1: set $var in config.sh ($home/bin/$SQL)"
  export PATH="$home/bin:$PATH"
  SQLCL_RELEASE="$("$SQL" -V | tr -d '\r')"
  SQLCL_VERSION="$(sed -n 's/.*Release \([0-9.]*\).*/\1/p' <<<"$SQLCL_RELEASE")"
  SQLCL_VERSION="${SQLCL_VERSION%.0}"
  [[ $SQLCL_VERSION == "$1" || $SQLCL_VERSION == "$1".* ]] \
    || die "$home is SQLcl $SQLCL_VERSION, not $1"
  export SQLCL_RELEASE SQLCL_VERSION
}

# base_ref: the commit tests treat as the baseline. In APEXlang mode run.sh sets MODE_BASE to
# a commit on BASELINE_TAG that only adds apex.apexlang=true; otherwise BASELINE_TAG.
base_ref() { echo "${MODE_BASE:-$BASELINE_TAG}"; }

# APEX export modes. Tests with "modes" in tests.json run once per mode (APEX_MODE):
#   readable  apex.apexlang not set (the baseline)
#   apexlang  apex.apexlang=true
APEX_MODES="readable apexlang"

# set_apex_mode <mode> <log>: configure the test project for an APEX mode; false when this
# SQLcl does not support it (26.1 has no apex.apexlang setting)
set_apex_mode() {
  local cfg="$TEST_REPO/.dbtools/project.config.json"
  case $1 in
    readable) ! grep -q "\"apexlang\" *: *true" "$cfg" ;;
    apexlang)
      echo "project config set -name apex.apexlang -value true" | sqlcl_script "$2" || return 1
      grep -q "\"apexlang\" *: *true" "$cfg" ;;
    *) return 1 ;;
  esac
}

# ver_ge <a> <b>: true when version a >= version b
ver_ge() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$2" ]]; }

# ver_in_range <version> <min> <max>: min <= version <= max. max is compared on its own
# components only, so max 26.2 includes every 26.2.x; an empty min or max is unbounded.
ver_in_range() {
  ver_ge "$1" "$2" || return 1
  [[ -n $3 ]] || return 0
  local parts=${3//[^.]/}
  ver_ge "$3" "$(cut -d. -f1-$((${#parts} + 1)) <<<"$1")"
}

# Configurations (configurations.json): the APEX, ORDS and database versions a set of results
# belongs to, each with its own test-project branch and baseline tag, and the SQLcl versions
# tested against it. The database run.sh connects to selects the configuration.

# detect_environment <log>: ENV_APEX, ENV_ORDS and ENV_DB of the database SQLCL_CONN connects
# to, e.g. 26.2.1, 26.3.1, 23.26.1.0.0. All three are required.
detect_environment() {
  local log=$1
  printf '%s\n' "set heading off feedback off pagesize 0 linesize 300" \
    "select 'APEX|' || version_no from apex_release;" \
    "select 'ORDS|' || version from ords_metadata.ords_schema_version;" \
    "select 'DB|' || version_full from product_component_version where rownum = 1;" \
    | sqlcl_script "$log" || true   # a failed query leaves its version empty, checked below
  env_field() { grep "^$1|" "$log" | head -1 | cut -d'|' -f2 | tr -d '\r '; }
  ENV_APEX=$(env_field APEX)
  ENV_ORDS=$(env_field ORDS | sed 's/\.r[0-9]*$//')   # 26.3.1.r3031615 -> 26.3.1
  ENV_DB=$(env_field DB)
  [[ -n $ENV_APEX && -n $ENV_ORDS && -n $ENV_DB ]] \
    || die "cannot read the APEX (apex_release), ORDS (ords_metadata.ords_schema_version) and database (product_component_version) versions as $SQLCL_CONN: $(grep -m1 -E 'ORA-|SP2-|Error' "$log" | tr -d '\r')"
  export ENV_APEX ENV_ORDS ENV_DB
}

# select_configuration <log>: detect the environment and pick the one configuration whose APEX,
# ORDS and database ranges contain it. Sets CONFIG_ID, CONFIG_LABEL, CONFIG_STATUS,
# CONFIG_SQLCL_MIN, CONFIG_SQLCL (space-separated), BASE_BRANCH and BASELINE_TAG.
select_configuration() {
  local file="$REG_ROOT/configurations.json" id amin amax omin omax dmin dmax matches=()
  [[ -f $file ]] || die "missing $file"
  detect_environment "$1"
  while IFS=$'\x1f' read -r id amin amax omin omax dmin dmax; do
    ver_in_range "$ENV_APEX" "$amin" "$amax" || continue
    ver_in_range "$ENV_ORDS" "$omin" "$omax" || continue
    ver_in_range "$ENV_DB" "$dmin" "$dmax" || continue
    matches+=("$id")
  done < <(jq -r '.[] | [.id, .apex.min, .apex.max, .ords.min, .ords.max, .db.min, .db.max]
                  | map(. // "") | join("\u001f")' "$file")
  local env="APEX $ENV_APEX, ORDS $ENV_ORDS, database $ENV_DB"
  ((${#matches[@]})) || die "$env: no configuration in configurations.json covers it; add one (see the sqlcl-regression skill)"
  ((${#matches[@]} == 1)) || die "$env: more than one configuration covers it (${matches[*]}); make their ranges disjoint"
  CONFIG_ID=${matches[0]}
  IFS=$'\x1f' read -r CONFIG_LABEL CONFIG_STATUS CONFIG_SQLCL_MIN CONFIG_SQLCL BASE_BRANCH BASELINE_TAG < <(
    jq -r --arg id "$CONFIG_ID" '.[] | select(.id == $id)
      | [.label, .status, .sqlclMin // "", (.sqlcl // [] | join(" ")), .branch, .baselineTag]
      | map(. // "") | join("\u001f")' "$file")
  [[ -n $BASE_BRANCH && -n $BASELINE_TAG ]] || die "configuration $CONFIG_ID needs a branch and a baselineTag"
  export CONFIG_ID CONFIG_LABEL CONFIG_STATUS CONFIG_SQLCL_MIN CONFIG_SQLCL BASE_BRANCH BASELINE_TAG
}

# config_versions <configuration>: SQLcl versions with results in results/<configuration>/,
# ascending. Only results.json files that name that configuration count: results from before
# a configuration existed (or moved there by hand) are ignored until a run replaces them.
config_versions() {
  local f
  for f in "$REG_ROOT/results/$1"/*/results.json; do
    [[ -f $f ]] || continue
    if [[ $(jq -r '.configuration // ""' "$f") == "$1" ]]; then basename "$(dirname "$f")"; fi
  done | sort -V
}

# require_baseline_tag: stop unless the test project has the configuration's baseline tag, and
# the baseline's project.config.json names the configuration's branch as git.defaultBranch:
# project stage compares with that branch, so it must be the one reset puts on the tag
require_baseline_tag() {
  git -C "$TEST_REPO" rev-parse -q --verify "refs/tags/$BASELINE_TAG" >/dev/null \
    || die "the test project has no tag $BASELINE_TAG for configuration $CONFIG_ID: build its baseline first (reset/baseline.sh, see the sqlcl-regression skill)"
  local default
  default=$(git -C "$TEST_REPO" show "$BASELINE_TAG:.dbtools/project.config.json" | jq -r '.git.defaultBranch // ""')
  [[ $default == "$BASE_BRANCH" ]] \
    || die "configuration $CONFIG_ID uses branch $BASE_BRANCH, but .dbtools/project.config.json at $BASELINE_TAG has git.defaultBranch \"$default\": set it to $BASE_BRANCH in the baseline"
}

# require_sqlcl_in_configuration: stop unless SQLCL_VERSION is one the configuration tests
require_sqlcl_in_configuration() {
  [[ -z $CONFIG_SQLCL_MIN ]] || ver_ge "$SQLCL_VERSION" "$CONFIG_SQLCL_MIN" \
    || die "configuration $CONFIG_ID (APEX $ENV_APEX) needs SQLcl $CONFIG_SQLCL_MIN or later, not $SQLCL_VERSION"
  [[ " $CONFIG_SQLCL " == *" $SQLCL_VERSION "* ]] \
    || die "SQLcl $SQLCL_VERSION is not in the sqlcl list of configuration $CONFIG_ID ($CONFIG_SQLCL) in configurations.json; add it there to test it"
}

# sqlcl_script <log>: run SQLcl commands from stdin inside TEST_REPO, connected as SQLCL_CONN
# (connect as the schema instead with: as_schema sqlcl_script <log>)
# With SHOW_SQLCL_OUTPUT=true (config.sh) the output is also shown while it runs.
sqlcl_script() {
  local log=$1
  {
    echo "whenever sqlerror exit failure"
    echo "whenever oserror exit failure"
    echo "conn -name $SQLCL_CONN"
    cat
    echo "exit"
  } | if [[ ${SHOW_SQLCL_OUTPUT:-false} == true ]]; then
    # shown on stderr, so callers that capture stdout (sql_value) are not affected
    (set -o pipefail; cd "$TEST_REPO" && "$SQL" -S -nolog 2>&1 | tee "$log" | sed -u 's/^/  sqlcl> /' >&2)
  else
    (cd "$TEST_REPO" && "$SQL" -S -nolog) >"$log" 2>&1
  fi
}

# as_schema <command...>: run a helper connected as SCHEMA_CONN instead of SQLCL_CONN
as_schema() {
  [[ -n ${SCHEMA_CONN:-} ]] || error "SCHEMA_CONN is not set in config.sh"
  SQLCL_CONN=$SCHEMA_CONN "$@"
}

# drop_workaround <id> <repo-file>: remove the "--TEST-<id> BEGIN" ... "--TEST-<id> END" block
# the test project keeps in a file (e.g. project.filters), to see the bug without its workaround
drop_workaround() {
  local file="$TEST_REPO/$2"
  grep -q -- "--TEST-$1 BEGIN" "$file" || error "no --TEST-$1 block in $2"
  sed "/--TEST-$1 BEGIN/,/--TEST-$1 END/d" "$file" >"$file.tmp" && mv "$file.tmp" "$file"
}

# outside_apex_changes: src files changed or added since base_ref outside apex_apps
outside_apex_changes() {
  {
    git -C "$TEST_REPO" diff --name-only "$(base_ref)" -- src
    git -C "$TEST_REPO" ls-files --others --exclude-standard -- src
  } | grep -v "^src/database/$APEX_SCHEMA/apex_apps/" | sort -u
}

# apex_app_path: the application folder of the baseline export (readable mode)
apex_app_path() { echo "src/database/$APEX_SCHEMA/apex_apps/f$APEX_APP_ID"; }

# apex_apps_dir: absolute path of the apex_apps folder, where every mode exports to
apex_apps_dir() { echo "$TEST_REPO/src/database/$APEX_SCHEMA/apex_apps"; }

# exported_app_dir: absolute folder holding application.apx after an export; the layout
# depends on the SQLcl version and the APEX mode
exported_app_dir() {
  local app
  app=$(find "$(apex_apps_dir)" -name application.apx 2>/dev/null | head -1)
  [[ -n $app ]] && dirname "$app"
}

# apex_alias: the application alias in lower case, as used for export folders
apex_alias() {
  sql_value "select lower(alias) from apex_applications where application_id = $APEX_APP_ID"
}

# native_path <path>: path as SQLcl (Java) expects it; on Git Bash /c/x becomes C:/x
native_path() {
  if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi
}

# apex_import <apexlang-dir> <log>: apex validate + apex import into APEX_WORKSPACE.
# SQLcl exits 0 even when they fail, so success is read from the output.
apex_import() {
  local src log=$2
  src=$(native_path "$1")
  printf 'apex validate -input %s -ws %s\napex import -input %s -ws %s\n' \
    "$src" "$APEX_WORKSPACE" "$src" "$APEX_WORKSPACE" | sqlcl_script "$log" || return 1
  grep -q '^Validation successful' "$log" && grep -q '^Import successful' "$log"
}

# sql_value <query>: print the single value a query returns
sql_value() {
  local log="$RUN_DIR/sql_value.log"
  printf 'set heading off feedback off pagesize 0 verify off\n%s;\n' "$1" | sqlcl_script "$log" || return 1
  grep -v '^[[:space:]]*$' "$log" | tail -1 | tr -d '\r '
}

# baseline_app_files: files of the APEX app export at BASELINE_TAG (repo-relative paths)
baseline_app_files() {
  git -C "$TEST_REPO" ls-tree -r --name-only "$BASELINE_TAG" -- "$(apex_app_path)"
}

# fresh_apex_export <log>: `project export -o APEX.<id>` into an empty apex_apps folder.
# The old export is removed first: on a case-insensitive file system an
# overwrite keeps the old file-name case and would hide a lowercasing bug.
fresh_apex_export() {
  local log=$1 apps="$TEST_REPO/src/database/$APEX_SCHEMA/apex_apps"
  rm -rf "$apps"
  echo "project export -o APEX.$APEX_APP_ID" | sqlcl_script "$log" \
    || error "project export failed, see $log"
  [[ -n $(find "$apps" -name application.apx 2>/dev/null | head -1) ]] \
    || error "project export wrote no application.apx under apex_apps, see $log"
}

# export_apex_app: fresh_apex_export, done once per run and shared by the export tests
export_apex_app() {
  local marker="$RUN_DIR/apex-export.done"
  [[ -f $marker ]] && return 0
  fresh_apex_export "$RUN_DIR/apex-export.log"
  touch "$marker"
}

# restore_from_baseline <path>: make a repo path exactly as it is at base_ref
restore_from_baseline() {
  rm -rf "${TEST_REPO:?}/$1"
  if git -C "$TEST_REPO" cat-file -e "$(base_ref):$1" 2>/dev/null; then
    git -C "$TEST_REPO" checkout -q "$(base_ref)" -- "$1"
  fi
}

# restore_apex_app_dir: app export folder back to base_ref; later tests export again
restore_apex_app_dir() {
  restore_from_baseline "src/database/$APEX_SCHEMA/apex_apps"
  rm -f "$RUN_DIR/apex-export.done"
}

# keep_only_apex_export: undo everything an export wrote outside apex_apps
# (e.g. unrequested users), so a following stage sees only the application
keep_only_apex_export() {
  local apps="src/database/$APEX_SCHEMA/apex_apps" keep="$RUN_DIR/apex_apps.keep"
  rm -rf "$keep"
  mv "$TEST_REPO/$apps" "$keep"
  restore_from_baseline src
  rm -rf "${TEST_REPO:?}/$apps"
  mv "$keep" "$TEST_REPO/$apps"
}

# isolate_branch <id>: continue the test on its own branch from base_ref, so its
# commits and stage output do not leak into later tests. leave_branch (run it from an
# EXIT trap) commits what is left there as evidence and returns to the previous branch.
isolate_branch() {
  ISOLATED_FROM=$(git -C "$TEST_REPO" branch --show-current)
  ISOLATED_BRANCH="${TEST_BRANCH:-regression-manual}-$1"
  git -C "$TEST_REPO" branch -q -D "$ISOLATED_BRANCH" 2>/dev/null || true
  git -C "$TEST_REPO" checkout -q -b "$ISOLATED_BRANCH" "$(base_ref)"
}
leave_branch() {
  [[ -n ${ISOLATED_BRANCH:-} ]] || return 0
  git -C "$TEST_REPO" add -A
  git -C "$TEST_REPO" commit -q -m "Evidence" >/dev/null || true
  git -C "$TEST_REPO" checkout -q -f "$ISOLATED_FROM"
  ISOLATED_BRANCH=
}

# commit_all <message>: commit everything in the test repo (on an isolated branch)
commit_all() {
  git -C "$TEST_REPO" add -A
  git -C "$TEST_REPO" commit -q -m "$1" >/dev/null
}

# project_stage <log>: run project stage; true when it completed without an ERROR (SQLcl
# 26.1 prints "Stage processing completed" also after files it could not stage)
project_stage() {
  echo "project stage" | sqlcl_script "$1" || return 1
  grep -q 'Stage processing completed' "$1" && ! grep -q 'ERROR' "$1"
}

# project_deploy <log>: deploy the project the documented way, dist/install.sql run by the installer
# (cd dist; @install; cd ..). Only for tests whose subject is the deployment (area deploy, reset
# before and after). SQLcl and Liquibase may report success after a failure: decide from the database.
project_deploy() {
  printf 'cd dist\n@install\ncd ..\n' | sqlcl_script "$1" || true
}

# deploy_problem <log>: first error-like line of a deploy log, empty when there is none
deploy_problem() {
  sed 's/\x1b\[[0-9;]*m//g' "$1" | tr -d '\r' \
    | grep -m1 -E 'Multiple workspaces available|Could not find|ERROR|Error|ORA-|Failed to' | cut -c1-200 || true
}

# first_error <log>: first ERROR / Error / ORA- line of a log with the two lines after it
# (SQLcl puts the reason there, after "An error has occurred processing your request:"), for comments
first_error() {
  sed 's/\x1b\[[0-9;]*m//g' "$1" | tr -d '\r' \
    | awk '/ERROR|Error|ORA-|Failed to/ && !n { n = 3 } n && NF { printf "%s%s", (s++ ? " " : ""), $0; n-- } END { print "" }' \
    | sed 's/An error has occurred processing your request: *//' | cut -c1-300
}

# apex_includes: the include entries of dist/releases/apex/apex.changelog.xml, comma separated
apex_includes() {
  sed -n 's/^[[:space:]]*<include file="\([^"]*\)".*/\1/p' "$TEST_REPO/dist/releases/apex/apex.changelog.xml" \
    | paste -sd, - | sed 's/,/, /g'
}

# apex_controller: the apex.changelog.xml include stage should write for the application in the
# current APEX mode: f<id>/f<id>.xml (readable), <alias>/<alias>.xml (APEXlang)
apex_controller() {
  if [[ ${APEX_MODE:-readable} == apexlang ]]; then
    local alias
    alias=$(apex_alias)
    echo "$alias/$alias.xml"
  else
    echo "f$APEX_APP_ID/f$APEX_APP_ID.xml"
  fi
}

# apex_restage <workdir>: regenerate the application's deployment from scratch, the way Oracle
# documents the move to APEXlang, in the current APEX mode on the current (isolated) branch:
# remove the f<id> source and dist folders and its apex.changelog.xml entry, commit, project
# export the application, commit, project stage. Stage output is left uncommitted.
apex_restage() {
  local work=$1 changelog="$TEST_REPO/dist/releases/apex/apex.changelog.xml"
  rm -rf "${TEST_REPO:?}/$(apex_app_path)" "${TEST_REPO:?}/$(apex_app_path).sql" \
    "${TEST_REPO:?}/dist/releases/apex/f$APEX_APP_ID"
  grep -v "<include file=\"f$APEX_APP_ID/" "$changelog" >"$changelog.tmp" && mv "$changelog.tmp" "$changelog"
  commit_all "Remove f$APEX_APP_ID from source and dist (${APEX_MODE:-readable} mode)" \
    || error "nothing removed: the baseline has no f$APEX_APP_ID"
  echo "project export -o APEX.$APEX_APP_ID" | sqlcl_script "$work/export.log" \
    || error "project export failed, see $work/export.log"
  [[ -n $(exported_app_dir) ]] || error "project export wrote no application.apx: $(first_error "$work/export.log")"
  keep_only_apex_export
  commit_all "Application $APEX_APP_ID exported (${APEX_MODE:-readable} mode)" || error "export produced no change to commit"
  project_stage "$work/stage.log" || error "project stage failed: $(first_error "$work/stage.log")"
}

# baseline_apexlang_dir: repo-relative folder holding application.apx at BASELINE_TAG
baseline_apexlang_dir() {
  local app
  app=$(baseline_app_files | grep '/application\.apx$' | head -1)
  [[ -n $app ]] && dirname "$app"
}

# apex_page_count <page-id>: 1 when the page exists in the installed application, else 0
apex_page_count() {
  sql_value "select count(*) from apex_application_pages where application_id = $APEX_APP_ID and page_id = $1"
}

# baseline_apexlang_copy <dir>: extract the baseline APEXlang source of the app into dir
baseline_apexlang_copy() {
  local src
  src=$(baseline_apexlang_dir) || return 1
  rm -rf "$1"
  mkdir -p "$1"
  git -C "$TEST_REPO" archive --format=tar "$BASELINE_TAG:$src" | tar -x -C "$1"
}

# remove_page_in_apex <page-id> <workdir>: delete a page from the installed application
# (apex import of the baseline source without it). Gives export/stage a real app change.
remove_page_in_apex() {
  local page=$1 work=$2
  baseline_apexlang_copy "$work/app" || error "no application.apx in the baseline export"
  rm -f "$work/app/pages/"$(printf 'p%05d-*.apx' "$page")
  apex_import "$work/app" "$work/import.log" \
    || error "apex validate/import of the app without page $page failed, see $work/import.log"
  [[ $(apex_page_count "$page") == 0 ]] || error "page $page still installed after apex import"
}

# restore_apex_app <workdir>: re-import the baseline application (for EXIT traps)
restore_apex_app() {
  local work=$1
  baseline_apexlang_copy "$work/baseline-app" \
    && apex_import "$work/baseline-app" "$work/restore.log" \
    || warn "re-import of the baseline app failed, see $work/restore.log"
}

# write_results_md <out-dir>: results.md of one version from its results.json
write_results_md() {
  jq -r '
    def esc: gsub("\\|"; "\\|") | gsub("<"; "&lt;");
    def mmss: if . == null then "–" else "\(. / 60 | floor):\(. % 60 | tostring | if length < 2 then "0" + . else . end)" end;
    def count(f): [.results[] | select(f)] | length;
    (if (.priorVersion // "") == "" then "none (first version tested in this configuration)" else .priorVersion end) as $prior
    | "# SQLcl \(.version) regression results", "",
    "- \(.sqlcl)",
    (if .configuration then "- Configuration: `\(.configuration)` (\(.configurationLabel))\(if .environment then "; tested on APEX \(.environment.apex), ORDS \(.environment.ords), database \(.environment.db)" else "" end)" else empty end),
    "- Last run: \(.date), \(.runSeconds | mmss)\(if .partialRun then " (selected tests only)" else "" end); test time of all rows: \([.results[].seconds // 0] | add | mmss)",
    "- Prior version: \($prior)", "- Baseline: `\(.baseline)`, test branch `\(.testBranch)`", "",
    "## Summary", "",
    "| Passed | Failed | New issues | Regressions | Still failing | Fixed | Errors | N/A | Workaround works | Workaround does not work |",
    "|---|---|---|---|---|---|---|---|---|---|",
    "| \(count(.result == "PASS")) | \(count(.result == "FAIL")) | \(count(.outcome == "NEW ISSUE")) | \(count(.outcome == "REGRESSION")) | \(count(.outcome == "STILL FAILING")) | \(count(.outcome == "FIXED")) | \(count(.result == "ERROR")) | \(count(.outcome == "N/A")) | \(count((.workaround // "") | startswith("works"))) | \(count((.workaround // "") | startswith("does not work"))) |",
    "",
    "- Prior: result of the same test (and mode) in the prior SQLcl version of this configuration; empty when it was not run there",
    "- Outcome: OK (passed), NEW ISSUE (failed, no prior result), REGRESSION (passed in the prior version), STILL FAILING (failed there too), FIXED (failed there, passes now)",
    "- Mode: APEX export mode the test ran in (`readable`: apex.apexlang not set, `apexlang`: apex.apexlang=true, `–`: does not depend on it)",
    "- Workaround: result of the workaround check, for tests that make one; it never changes the outcome",
    "- Time: the test script, m:ss (resets not included)", "",
    "| ID | Mode | Severity | Area | Issue | Prior | Result | Outcome | Workaround | Comment | Time | Run |",
    "|---|---|---|---|---|---|---|---|---|---|---|---|",
    (.results | sort_by(.id, .mode // "")[]
     | ((.title | esc) as $t | (.url // .forumUrl // "") as $u
        | if $u != "" then "[\($t)](\($u))" else $t end) as $issue
     | (if .kind == "bug" then "" else " (\(.kind))" end) as $kind
     | "| \(.id) | \(if (.mode // "") == "" then "–" else .mode end) | \(.severity) | \(.area) | \($issue)\($kind) | \(.prior // "") | \(.result) | **\(.outcome)** | \((.workaround // "") | if . == "" then "–" else esc end) | \(.comment | esc) | \(.seconds | mmss) | \(.date // "") |")
  ' "$1/results.json" >"$1/results.md"
}
