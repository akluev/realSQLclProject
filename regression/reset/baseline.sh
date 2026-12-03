#!/usr/bin/env bash
# Move the baseline tag of the configuration the test database selects (configurations.json)
# to a new baseline, after a baseline change was merged into the configuration's branch, then
# reset the test project to it. For a new configuration this creates its tag.
# Usage: regression/reset/baseline.sh [<commit>] [<sqlcl-version>]   (default: tip of the branch)
set -euo pipefail
source "$(dirname "$0")/../lib/common.sh"

target_commit=${1:-}
sqlcl_version=${2:-}

require_tools
load_config
[[ -z $sqlcl_version ]] || use_sqlcl "$sqlcl_version"
command -v "$SQL" >/dev/null || die "$SQL is not on PATH; pass a SQLcl version label"
env_log=$(mktemp)
select_configuration "$env_log"
rm -f "$env_log"
target=${target_commit:-$BASE_BRANCH}

old=$(git -C "$TEST_REPO" rev-parse --short "$BASELINE_TAG^{commit}" 2>/dev/null || echo none)
new=$(git -C "$TEST_REPO" rev-parse --short "$target^{commit}") || die "no commit $target in $TEST_REPO"
git -C "$TEST_REPO" merge-base --is-ancestor "$new" "$BASE_BRANCH" \
  || die "$target is not on $BASE_BRANCH; merge the baseline change first"
git -C "$TEST_REPO" tag -f "$BASELINE_TAG" "$new" >/dev/null
echo "Configuration $CONFIG_ID: $BASELINE_TAG moved: $old -> $new"

exec bash "$(dirname "$0")/reset.sh" $sqlcl_version
