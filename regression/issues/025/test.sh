#!/usr/bin/env bash
# 025: a changeset whose `apex import` fails must fail the deployment and must not be recorded as
# run. Checked with a custom changeset (project stage add-custom) that imports a folder that does
# not exist: the APEX mode, the application and the workspaces do not matter.
# Deploys into the database: run.sh resets before and after this test.
source "$(dirname "$0")/../../lib/common.sh"

work="$RUN_DIR/025"
mkdir -p "$work"
isolate_branch 025
trap leave_branch EXIT

name=reg_025_apex_import.sql
echo "project stage add-custom -file-name $name -changelog MAIN" | sqlcl_script "$work/add-custom.log" \
  || error "project stage add-custom failed, see $work/add-custom.log"
custom=$(find "$TEST_REPO/dist/releases" -path "*_custom/$name" | head -1)
[[ -n $custom ]] || error "project stage add-custom wrote no $name: $(first_error "$work/add-custom.log")"
printf '\napex import -input reg_025_does_not_exist -ws %s\n' "$APEX_WORKSPACE" >>"$custom"
commit_all "Custom changeset: apex import of a folder that does not exist" || true

recorded() { sql_value "select count(*) from databasechangelog where filename like '%reg_025_apex_import%'"; }
[[ $(recorded) == 0 ]] || error "DATABASECHANGELOG records $name before the deploy: the reset did not run?"

log="$work/deploy-1.log"
project_deploy "$log"
problem=$(deploy_problem "$log")
grep -q "reg_025_apex_import" "$log" || error "the deploy did not run the custom changeset, see $log"
[[ -n $problem ]] || error "apex import of a folder that does not exist printed no error, see $log"

if [[ $(recorded) != 0 ]]; then
  success=$(grep -c 'Update has been successful' "$log" || true)
  ((success)) && fail "apex import failed ($problem), yet Liquibase reported 'Update has been successful' and DATABASECHANGELOG records the changeset as run"
  fail "apex import failed ($problem), yet DATABASECHANGELOG records the changeset as run"
fi

# not recorded: a second deploy must try it again
project_deploy "$work/deploy-2.log"
grep -q "reg_025_apex_import" "$work/deploy-2.log" \
  || fail "the failed changeset is not in DATABASECHANGELOG, but a second deploy did not run it again"
pass "apex import failed ($problem); the changeset was not recorded and a second deploy ran it again"
