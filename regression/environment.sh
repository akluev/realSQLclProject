#!/usr/bin/env bash
# Show the APEX, ORDS and database versions of the test database and the configuration in
# configurations.json they select (the one run.sh will test and write results for).
# Usage: regression/environment.sh [<sqlcl-version>]   (default: the sql or sql.exe on PATH)
set -euo pipefail
source "$(dirname "$0")/lib/common.sh"

require_tools
load_config
[[ -z ${1:-} ]] || use_sqlcl "$1"
command -v "$SQL" >/dev/null || die "$SQL is not on PATH; pass a SQLcl version label"

log=$(mktemp)
trap 'rm -f "$log"' EXIT
select_configuration "$log"

tag="missing (build the baseline first)"
if git -C "$TEST_REPO" rev-parse -q --verify "refs/tags/$BASELINE_TAG" >/dev/null; then
  tag="$(git -C "$TEST_REPO" rev-parse --short "$BASELINE_TAG^{commit}")"
fi
cat <<EOF
APEX:          $ENV_APEX
ORDS:          ${ENV_ORDS:-unknown (ords_metadata.ords_schema_version not readable)}
Database:      $ENV_DB
Configuration: $CONFIG_ID ($CONFIG_LABEL), $CONFIG_STATUS
Test project:  branch $BASE_BRANCH, tag $BASELINE_TAG: $tag
SQLcl tested:  $CONFIG_SQLCL (at least $CONFIG_SQLCL_MIN)
EOF
