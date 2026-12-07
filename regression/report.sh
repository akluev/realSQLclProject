#!/usr/bin/env bash
# Build the regression reports from tests.json, configurations.json and the saved results:
#   regression/results/<configuration>/README.md  one per configuration with results:
#     what needs attention in its latest SQLcl version, open issues, the test-by-version matrix
#   regression/results/README.md                  the index of all configurations
# Tests that depend on the APEX export mode have one row per mode.
# Usage: regression/report.sh
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"
require_tools

configs="$REG_ROOT/configurations.json"
[[ -f $configs ]] || die "missing $configs"
date=$(date '+%Y-%m-%d')

# One report per configuration
reported=()
for config in $(jq -r '.[].id' "$configs"); do
  versions=$(config_versions "$config")
  [[ -n $versions ]] || continue
  files=()
  for v in $versions; do files+=("$REG_ROOT/results/$config/$v/results.json"); done
  latest=$(tail -1 <<<"$versions")
  jq -rn --slurpfile tests "$REG_ROOT/tests.json" --slurpfile configs "$configs" \
    --arg config "$config" --arg versions "$(paste -sd' ' - <<<"$versions")" \
    --arg latest "$latest" --arg date "$date" '
def sevrank: {"P0": 0, "P1": 1, "P2": 2, "P3": 3}[.] // 9;
def cell: {"OK": "PASS", "STILL FAILING": "FAIL", "NEW ISSUE": "**FAIL: new**",
           "REGRESSION": "**FAIL: regression**", "FIXED": "**PASS: fixed**",
           "N/A": "n/a", "ERROR": "ERROR"}[.] // .;
def esc: gsub("\\|"; "\\|") | gsub("<"; "&lt;");
def key: "\(.id)/\(.mode // "")";
def name: if .mode == "" then .id else "\(.id) (\(.mode))" end;
def link: (.forumUrl // .articleUrl) as $u
  | ((if .kind == "enhancement" then " (enhancement)" else "" end)
     + (if .active then "" else " (retired)" end)) as $k
  | (.title | esc) as $title
  | if $u then "[\($title)](\($u))\($k)" else "\($title)\($k)" end;
def range: if .min == .max then .min elif (.max // "") == "" then "\(.min) and later" else "\(.min) to \(.max)" end;
# one entry per test and APEX mode, with the mode fields applied ("" = mode-independent)
def variants: if .modes then . as $t | .modes | to_entries | sort_by(.key)[] | $t + .value + {mode: .key}
              else . + {mode: ""} end;

[inputs] as $runs
| ($configs[0][] | select(.id == $config)) as $c
| ($runs | map({key: .version, value: (.results | map({key: key, value: .}) | from_entries)})
         | from_entries) as $by
| ($versions | split(" ")) as $vs
# a test (and mode) is listed when it has a result in this configuration (a retired test keeps its
# rows where it ran), or when it is active and the configuration still runs
| ([$tests[0][] | variants | key as $k
    | select(([$vs[] | select($by[.][$k] != null)] | length > 0) or (.active and $c.status == "active"))]
   | sort_by(.id, .mode)) as $t
| $by[$latest] as $L
# newest version the test (and mode) failed on in this configuration
| def lastfailed: key as $k | [$vs[] | select($by[.][$k].result == "FAIL")] | last // "–";
  def current: .active or $c.status != "active";
  def items(o): [$t[] | select(current and $L[key].outcome == o)
                | "- \(name) \(.severity) \(link): \($L[key].comment | esc)"]
                | if length == 0 then ["- none"] else . end;
[
  "# SQLcl regression report: configuration `\($config)`",
  "",
  "\($c.label). APEX \($c.apex | range), ORDS \($c.ords | range), database \($c.db | range); \($c.status). [All configurations](../README.md).",
  "",
  "Generated \($date) from tests.json and the results of SQLcl \($vs | join(", ")) in this configuration. Each outcome compares with the prior SQLcl version of the same configuration; the first version has no prior, so its failures are new issues. Tests that depend on the APEX export mode are listed per mode: `readable` (apex.apexlang not set) and `apexlang` (apex.apexlang=true).",
  "",
  "## SQLcl \($latest): what needs attention",
  "",
  "**Regressions** (passed in the prior version, failing now):", "", items("REGRESSION")[], "",
  "**New issues** (failing, not tested in the prior version):", "", items("NEW ISSUE")[], "",
  "**Fixed** (failed in the prior version, passes now; check and set `fixedIn`):", "", items("FIXED")[], "",
  "**Errors** (test could not decide; check the logs):", "", items("ERROR")[], "",
  "## Open issues in SQLcl \($latest), by severity",
  "",
  "Severity: **P0** critical or blocker (the most severe), **P1** high, **P2** medium, **P3** low (the least severe). Most severe first.",
  "",
  "| Severity | ID | Mode | Area | Issue | Since | Workaround | Workaround tested |",
  "|---|---|---|---|---|---|---|---|",
  ([$t[] | select(current and $L[key].result == "FAIL")] | sort_by(.severity | sevrank)[]
   | "| \(.severity) | \(.id) | \(if .mode == "" then "–" else .mode end) | \(.area) | \(link) | \(.introducedIn // "?") | \((.workaround // "") | esc) | \(($L[key].workaround // "") | if . == "" then "–" else esc end) |"),
  "",
  "## Results by version",
  "",
  "| ID | Mode | Severity | Area | Issue | \($vs | map("[\(.)](\(.)/results.md)") | join(" | ")) | Last failed |",
  "|---|---|---|---|---|\($vs | map("---") | join("|"))|---|",
  ($t[] | . as $i
   | "| \(.id) | \(if .mode == "" then "–" else .mode end) | \(.severity) | \(.area) | \(link) | \($vs | map($by[.][$i | key].outcome // "" | cell) | join(" | ")) | \($i | lastfailed) |")
] | .[]
' "${files[@]}" >"$REG_ROOT/results/$config/README.md"
  reported+=("$config")
  echo "Report: $REG_ROOT/results/$config/README.md"
done
((${#reported[@]})) || die "no results yet; run regression/run.sh first"

# The index: newest configuration first, with the summary of its latest SQLcl version
rows=()
for config in $(jq -r 'reverse | .[].id' "$configs"); do
  versions=$(config_versions "$config")
  latest=$(tail -1 <<<"$versions")
  summary='{}'
  [[ -z $latest ]] || summary=$(jq -c --arg v "$latest" '
    def count(f): [.results[] | select(f)] | length;
    {latest: $v, passed: count(.result == "PASS"), failed: count(.result == "FAIL"),
     regressions: count(.outcome == "REGRESSION"), new: count(.outcome == "NEW ISSUE"),
     fixed: count(.outcome == "FIXED"), errors: count(.result == "ERROR")}' \
    "$REG_ROOT/results/$config/$latest/results.json")
  rows+=("$(jq -c --arg id "$config" --argjson s "$summary" \
    --arg tested "$(paste -sd' ' - <<<"$versions")" '.[] | select(.id == $id) + {summary: $s, tested: $tested}' "$configs")")
done

printf '%s\n' "${rows[@]}" | jq -rn --arg date "$date" '
def range: if .min == .max then .min elif (.max // "") == "" then "\(.min) and later" else "\(.min) to \(.max)" end;
[inputs] as $c
| [
  "# SQLcl regression results",
  "",
  "Generated \($date). Results are kept per **configuration**: the APEX, ORDS and database versions the tests ran against, since a new APEX or ORDS release changes what SQLcl exports and stages. The test database selects the configuration when a run starts ([configurations.json](../configurations.json)); each configuration lists the SQLcl versions tested against it, and outcomes compare only with the prior SQLcl version of the same configuration.",
  "",
  "| Configuration | APEX | ORDS | Database | SQLcl planned | Status | Latest tested | Passed | Failed | Regressions | New issues | Fixed | Errors |",
  "|---|---|---|---|---|---|---|---|---|---|---|---|---|",
  ($c[] | .summary as $s
   | "| \(if $s.latest then "[\(.id)](\(.id)/README.md)" else .id end) | \(.apex | range) | \(.ords | range) | \(.db | range) | \(.sqlcl | join(", ")) | \(.status) | \($s.latest // "not run yet") | \($s.passed // "") | \($s.failed // "") | \($s.regressions // "") | \($s.new // "") | \($s.fixed // "") | \($s.errors // "") |")
] | .[]
' >"$REG_ROOT/results/README.md"
echo "Report: $REG_ROOT/results/README.md"
