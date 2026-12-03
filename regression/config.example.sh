# Regression test configuration for this workstation.
# Copy to config.sh (gitignored) and edit. Sourced by bash.

# Test project repository (the unpacked test project). Its branch and baseline tag come from the
# configuration the test database selects (configurations.json; see environment.sh).
TEST_REPO=/c/repo/tests/sqlcl-regression-demo

# Saved SQLcl connections (conn -name ...): the installer, used by most tests and the reset,
# and the project schema itself (needed to export ORDS, see tests 011 and 012)
SQLCL_CONN=demo_dep_vm26
SCHEMA_CONN=demo_vm26

# Optional: your own reset command, run inside TEST_REPO instead of regression/reset/reset.sh.
# It must put BASE_BRANCH on BASELINE_TAG (set by the configuration) and rebuild the database objects.
# RESET_CMD='sql -nolog @scripts/sql/rebuild.sql'

# Each run commits every test's leftovers to branches regression-<version>-<timestamp>[-<id>]
# in TEST_REPO. true keeps them for inspection (the next run of that version replaces them);
# false (default) deletes them when the run finishes.
KEEP_TEST_BRANCHES=false

# Each test's own messages are always shown while it runs. true also shows every SQLcl
# command's output live (noisy; it still goes to the logs in results/<configuration>/<version>/logs/ too).
SHOW_SQLCL_OUTPUT=false

# Project schema, APEX workspace and application in the baseline
APEX_SCHEMA=demo1
APEX_WORKSPACE=DEMO1
APEX_APP_ID=106
# A page the baseline app can lose without breaking validation (test 003)
APEX_SPARE_PAGE=100
# A page whose title test 024 changes (the smallest real application change)
APEX_TITLE_PAGE=6

# One SQLcl home per version label passed to run.sh (dots become underscores)
SQLCL_HOME_26_1=/c/Install/sqlcl-26.1/sqlcl
SQLCL_HOME_26_2=/c/Install/sqlcl-26.2/sqlcl
SQLCL_HOME_26_3=/c/Install/sqlcl-26.3/sqlcl
SQLCL_HOME_26_3_1=/c/Install/sqlcl-26.3.1/sqlcl
SQLCL_HOME_26_3_2=/c/Install/sqlcl-26.3.2/sqlcl


