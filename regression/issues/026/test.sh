#!/usr/bin/env bash
# 026: with the schema in more than one workspace, deploying the application into a database
# that does not have it must install it into the workspace it was exported from. Black box: the
# verdict comes only from the database (does application <id> exist, in which workspace), not from
# the controller's code or from what Liquibase reports (a failed APEX changeset can be recorded as
# run: test 025).
#   readable  f<id>/f<id>.xml records the workspace at stage time.
#   apexlang  <alias>/<alias>.xml passes no workspace unless apex.<alias>.workspace is set.
# The baseline's dist/env/test.properties sets apex.106.workspace (its own custom changesets use it),
# which readable mode reads; the comment says so. Workaround check: apex.<key>.workspace=<workspace>
# in that file, which dist/install.sql reads.
# Deploys into the database: run.sh resets before and after this test.
source "$(dirname "$0")/../../lib/common.sh"

work="$RUN_DIR/026"
mkdir -p "$work"
isolate_branch 026
trap leave_branch EXIT

schema=$(tr '[:lower:]' '[:upper:]' <<<"$APEX_SCHEMA")
workspace=$(tr '[:lower:]' '[:upper:]' <<<"$APEX_WORKSPACE")
workspaces=$(sql_value "select count(*) from apex_workspace_schemas where schema = '$schema'")
[[ $workspaces -ge 2 ]] \
  || error "the baseline maps $schema to $workspaces workspace(s); this test needs 2 or more"
props="$TEST_REPO/dist/env/test.properties"

# 1. The application's deployment regenerated from scratch in this mode; deploy only its controller
apex_restage "$work"
controller=$(apex_controller)
changelog="$TEST_REPO/dist/releases/apex/apex.changelog.xml"
grep -q "<include file=\"$controller\"" "$changelog" \
  || error "stage did not include $controller in apex.changelog.xml: $(apex_includes)"
awk -v c="$controller" '/^[[:space:]]*<include / && index($0, "\"" c "\"") == 0 { sub(/<include[^>]*>/, "<!-- & -->") } { print }' \
  "$changelog" >"$changelog.tmp" && mv "$changelog.tmp" "$changelog"
commit_all "Deploy only $controller" || true
key=$(grep -o -m1 '\${apex\.[^.}]*\.workspace}' "$TEST_REPO/dist/releases/apex/$controller" | sed 's/^\${apex\.//; s/\.workspace}$//')
# The baseline's own custom changesets use apex.106.workspace, so test.properties keeps it (removing
# it changes their checksums). Readable mode reads that key: there the deploy has the property set.
preset=
[[ -n $key ]] && grep -qiE "^[[:space:]]*apex\.$key\.workspace[[:space:]]*=" "$props" \
  && preset=" (apex.$key.workspace set by the baseline's test.properties)"

# app_workspace: workspace application APEX_APP_ID is installed in, empty when it is not installed
app_workspace() {
  sql_value "select nvl(max(workspace), '-') from apex_applications where application_id = $APEX_APP_ID" | sed 's/^-$//'
}

# 2. A target without the application: remove it from APEX and forget its APEX changesets
remove_app() {
  {
    # remove_application raises "Invalid application ID" when the application is not installed
    [[ -n $(app_workspace) ]] \
      && printf '%s\n' "begin apex_instance_admin.remove_application($APEX_APP_ID); commit; end;" "/"
    printf '%s\n' "delete from databasechangelog where id like 'INSTALL%' and filename like '%${controller##*/}';" "commit;"
  } | sqlcl_script "$work/remove-$1.log" || error "removing application $APEX_APP_ID failed: $(first_error "$work/remove-$1.log")"
  [[ -z $(app_workspace) ]] || error "application $APEX_APP_ID still installed after remove_application"
}

remove_app 1
project_deploy "$work/deploy-1.log"
installed=$(app_workspace)
[[ $installed == "$workspace" ]] && pass "deployed through $controller into $workspace ($workspaces workspaces for $schema)$preset"

problem=$(deploy_problem "$work/deploy-1.log")
if [[ -z $installed ]]; then
  verdict="application $APEX_APP_ID not installed by $controller ($workspaces workspaces for $schema)$preset${problem:+: $problem}"
else
  verdict="$controller installed application $APEX_APP_ID into workspace $installed, not $workspace"
fi

# 3. Workaround: name the workspace in the properties file the deploy reads
if [[ -z $key ]]; then
  workaround "does not work" "$controller has no \${apex.<key>.workspace} property to set"
else
  printf '\napex.%s.workspace=%s\n' "$key" "$workspace" >>"$props"
  commit_all "Workaround: apex.$key.workspace=$workspace" || true
  remove_app 2
  project_deploy "$work/deploy-2.log"
  w=$(app_workspace)
  if [[ $w == "$workspace" ]]; then
    workaround works "apex.$key.workspace=$workspace in dist/env/test.properties"
  else
    workaround "does not work" "with apex.$key.workspace=$workspace the application is ${w:+in $w}${w:-not installed}"
  fi
fi
fail "$verdict"
