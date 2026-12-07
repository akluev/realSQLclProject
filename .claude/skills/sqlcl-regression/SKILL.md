---
name: sqlcl-regression
description: 'Run and maintain the SQLcl / SQLcl Project regression tests in regression/: test a SQLcl version (e.g. "run regression for 26.3"), interpret PASS/FAIL results, update the test catalogue (tests.json), add a regression test for a bug, change the test baseline, and generate regression reports. Use when asked to regression-test SQLcl, check whether a SQLcl bug is fixed or has come back, add a bug to the regression suite, or report regression results.'
---

# SQLcl Regression Testing

The suite checks known SQLcl Project bugs and enhancement requests against any installed SQLcl version and produces a PASS/FAIL table. Everything lives in `regression/`:

| Path | What it is |
|---|---|
| `tests.json` | The catalogue: one record per issue (a forum post with two problems is two records). |
| `tests.md` | Readable catalogue for people, generated from `tests.json` by `catalog.sh`. Never edit it by hand. |
| `issues/<id>/test.sh` | Deterministic test script for an issue. |
| `configurations.json` | The configurations: APEX, ORDS and database version ranges, each with its test-project branch and baseline tag and the SQLcl versions tested against it (next section). |
| `environment.sh [<version>]` | Shows the test database's APEX, ORDS and database versions and the configuration they select. |
| `run.sh <version> [--mode readable\|apexlang] [id ...]` | Selects the configuration, runs the selected tests once per APEX mode, writes `results/<configuration>/<full-version>/results.md` and `results.json`. |
| `report.sh` | Builds one report per configuration, `results/<configuration>/README.md`, and the index `results/README.md`. |
| `lib/common.sh` | Helpers shared by the runner and the tests. |
| `reset/reset.sh [<version>]` | Puts the test project back to the configuration's baseline: git (`BASE_BRANCH` at `BASELINE_TAG`, both from the configuration; local changes discarded), then `drop_all.sql` and `install.sql` (both take the connection, schema and workspace as parameters). |
| `reset/baseline.sh [<commit>] [<version>]` | Moves (or creates) the configuration's `BASELINE_TAG` (default: tip of its branch), then runs the reset. |
| `config.example.sh` | Template for the local, gitignored `config.sh`. |

Tests run against a separate **test project** (shipped as a zip; its README describes it): a SQLcl Project repository with schema DEMO1, APEX application 106 and an ORDS module, installed into a local database you may rebuild. Each run starts with `reset/reset.sh`, or with `RESET_CMD` when a user configured their own reset.

## Configurations

What SQLcl exports and stages depends on more than SQLcl: a new ORDS writes its export differently, a new APEX needs a newer SQLcl (APEX 26.2 refuses `apex validate` and `apex import` from SQLcl before 26.3) and exports differently. A **configuration** is a range of APEX, ORDS and database versions with its own baseline, and results are kept and compared per configuration. A record in `configurations.json`:

| Field | Meaning |
|---|---|
| `id` | Descriptive: `apex26.2`; when the database alone changes behaviour, `apex26.2-db27`. Also the folder `results/<id>/` and part of the test branch names. |
| `label` | One line for the reports. |
| `apex`, `ords`, `db` | `{"min", "max"}` version ranges. `max` is compared on its own components, so `"max": "26.2"` includes every 26.2.x; a missing `max` is unbounded. ORDS is read from `ords_metadata.ords_schema_version` (`26.3.1.r3031615` counts as 26.3.1), APEX from `apex_release.version_no`; all three are required, and the run stops if the installer cannot read one. The database version is `version_full` of `product_component_version`. |
| `branch`, `baselineTag` | The test project's branch and baseline tag for this configuration (they replace `BASE_BRANCH`/`BASELINE_TAG` in `config.sh`). Each configuration has its own branch, which its baseline names as `git.defaultBranch`; `apex26.1` keeps the original `main` and `baseline`. |
| `sqlclMin` | Oldest SQLcl that works with this APEX; `run.sh` refuses older ones. |
| `sqlcl` | The SQLcl versions tested in this configuration, full versions (`26.3.0`), and so the report's columns. `run.sh` refuses a version not listed: add it when the user wants it tested. Keep it short (about five); drop old versions when the user no longer has them. |
| `status` | `active` (the environment exists) or `archived` (results kept, can no longer run). |

`run.sh` connects with `SQLCL_CONN`, reads the versions and picks the one configuration whose three ranges contain them. If none matches, or more than one, it stops; ranges must not overlap. **The environment changed** (an APEX or ORDS upgrade on the VM) when `environment.sh` names no configuration: with the user, add one (ranges, `sqlclMin`, `sqlcl` list starting with the first SQLcl that supports it), set the previous one to `archived` if it no longer exists, and build the new baseline (Changing the baseline, below) before running. Never widen an old configuration's ranges to make a new environment fit: its baseline holds files generated by the old ORDS and APEX, and the tests that compare against them (012, 019) would report SQLcl regressions that are not.

Results files carry `configuration`; `run.sh` and `report.sh` ignore a `results.json` in `results/<id>/` that does not name that configuration (results from before it existed), and a run replaces it.

## First-time setup

1. Requirements: bash (Git Bash on Windows), git, jq, one or more SQLcl installs (26.1 or later), a local database you may drop and rebuild objects in, and two saved SQLcl connections (`conn -save`): an installer with rights to create the schema, the APEX workspace and ORDS definitions through `ORDS_ADMIN`, and the project schema itself.
2. Unpack the test project, `regression/sqlcl-regression-demo.zip`, outside any other git repository and confirm it is clean, on the branch of the configuration you test with its baseline tag (`main`/`baseline` for apex26.1, `apex26.2`/`baseline-apex26.2` for apex26.2). The zip holds one branch per configuration in `configurations.json` with its baseline tag, no other branches, no remote. Rebuild it only when the user asks, after a baseline change, with `regression/make-demo-zip.sh`: it zips a copy of `TEST_REPO` with the other branches and the remote removed and each configuration's branch reset to its baseline tag (Git Bash has no `zip` and Windows `Compress-Archive` drops `.git`, so Python writes the zip).
3. `cp regression/config.example.sh regression/config.sh` and set `TEST_REPO`, `SQLCL_CONN` (installer), `SCHEMA_CONN` (the project schema), the APEX settings and one `SQLCL_HOME_<version>` per install (`SQLCL_HOME_26_3` for `run.sh 26.3`).
4. Run `bash regression/environment.sh <version>`: it must name a configuration whose baseline tag exists in the test project.
5. Run `bash regression/reset/reset.sh <version>` once and check it ends with `Reset done`.

If `config.sh` is missing or a setting is wrong, the runner stops with a message naming it; fix it with the user rather than guessing paths.

## Running a version

1. Confirm the version label has a `SQLCL_HOME_*` entry. The runner checks `sql -V` matches.
2. Run `bash regression/environment.sh <version>`: it names the configuration and whether this SQLcl is in its `sqlcl` list. If no configuration matches, the environment changed: see Configurations; do not run.
3. To publish results for a release, create a branch in this repo first: `git checkout -b sqlcl-<version>-testing`.
4. Run `bash regression/run.sh <version>` (or with test ids to run a subset). One run takes a few minutes; the reset output is shown live. Run it in the background and wait for it to finish rather than polling.
5. Run `bash regression/report.sh`.
6. Interpret the results (next section), update `tests.json`, and show the user the table from `results/<configuration>/<version>/results.md`.
7. Commit `results/<configuration>/<version>/results.md`, `results.json`, `results/<configuration>/README.md`, `results/README.md` and catalogue changes on the testing branch. The user merges and publishes; never push or merge yourself.

`results/<configuration>/*/logs/` holds every SQLcl log of the run (`environment.log`: the versions that selected the configuration; `<mode>/`: the tests) and is gitignored. In the test project, each run commits every test's leftovers to a branch `regression-<configuration>-<version>-<timestamp>` (readable pass), `...-apexlang` (APEXlang pass), and `...-<id>` branches for isolated tests. They are deleted at the end of the run unless `KEEP_TEST_BRANCHES=true` in `config.sh`; when kept, the next run of the same version in that configuration replaces them. Set it to `true` when a result needs investigating.

## APEX export modes

SQLcl exports an APEX application differently depending on `apex.apexlang` in `project.config.json`, and the bugs differ too (e.g. binary files survive a readable-mode export but not an APEXlang-mode one). A test that depends on it has a `modes` object and runs once per mode under the same id:

| Mode | Setting | Pass |
|---|---|---|
| `readable` | `apex.apexlang` not set: the baseline as it is | First: also runs every test without `modes` (shown as `–`). |
| `apexlang` | `apex.apexlang=true` | Second, on its own branch from `BASELINE_TAG` (no database reset in between). `run.sh` commits the setting on top of `BASELINE_TAG` and uses that commit as the tests' baseline (`MODE_BASE`), so `restore_from_baseline` and `isolate_branch` keep the mode. On a SQLcl without the setting (26.1) the pass reports N/A. |

`--mode <mode>` runs only that pass. Tests see the mode in `APEX_MODE`. Tests with `modes` must not assume a folder layout: search `apex_apps_dir`, or use `exported_app_dir` (the folder holding `application.apx`). Results and the reports are kept per test and mode.

## Which tests run

Only records with `"active": true`, in every mode they list (or the readable pass when they have no `modes`). A test is not run (N/A) on a version below its `introducedIn`, unless `testFrom` is set and reached (a regression: the behaviour worked before `introducedIn`); never test backwards.

A fixed issue stays active and keeps being tested in every later version; that is what catches regressions. Set `"active": false` only when the user says an issue or the versions it applies to are no longer of interest. A retired test (`"active": false`, e.g. 023, split into 025 and 026) keeps its rows, marked (retired), in the reports of configurations where it has results; in an active configuration it leaves "what needs attention" and the open issues.

## Outcomes: compared with the prior version

The outcome compares the result with the **prior version of the same configuration**: the newest `results/<configuration>/<version>/` below the version under test (in `apex26.1`, 26.2.2 compares with 26.1.2). The results table shows that result in its Prior column, empty when the test did not run there (no prior version, or N/A, MANUAL or ERROR there). The first SQLcl version of a configuration has no prior, so every failure there is a NEW ISSUE, even when the same SQLcl or an older one failed it in an earlier configuration: never compare across configurations in the scripts. In a write-up, connect the dots by hand (the issue was already open in the earlier configuration). `fixedIn` and `introducedIn` document the issue; they do not decide the outcome. Run versions in ascending order within a configuration (26.3.0, then 26.3.1, then 26.3.2): a re-run of an older version changes the prior of the next one, so re-run the later versions after it.

| Prior | Result | Outcome |
|---|---|---|
| none | PASS | **OK** |
| none | FAIL | **NEW ISSUE** |
| PASS | PASS | **OK** |
| PASS | FAIL | **REGRESSION** |
| FAIL | FAIL | **STILL FAILING** |
| FAIL | PASS | **FIXED** |

Also **ERROR** (the test could not decide), **MANUAL** (no script; run the prompt by hand), **N/A** (not run). `results.md` starts with a summary: passed, failed (new / regression / still failing), fixed, errors, N/A, and how many workarounds work and do not; it shows each test's time and the run's total.

## Interpreting results and updating the catalogue

- **REGRESSION**: read `logs/<id>.log` and the SQLcl logs it names, confirm it is the product and not the environment, and report it prominently. Do not change `fixedIn`.
- **FIXED**: verify by reading the logs and, if useful, repeating the check by hand. Then propose `fixedIn: "<version>"` to the user; change it only after they agree.
- **NEW ISSUE**: check it is the product, not the test or the environment, then propose `introducedIn: "<version>"` (unless it is 26.1, where the issue may be older) and check the record's `docRef`/`forumUrl`. In the first version of a configuration, first look up the same test in the previous configuration's results: if it failed there too, the issue is not new to SQLcl and `introducedIn` stays; if it passed there, find out whether the new APEX/ORDS or the test's baseline causes it before blaming SQLcl.
- **STILL FAILING**: nothing to do.
- **ERROR**: usually environment or setup (database down, ORA-00257, connection, baseline drift). Fix the cause or report it; do not record it as a product result.
- **MANUAL**: follow the record's `prompt` in the test project with SQLcl, judge against `successCriteria`, and add the result to the run's `results.md` by hand with a comment saying it was manual.

## Test records (`tests.json`)

| Field | Meaning |
|---|---|
| `id` | Three-digit number, also the folder `issues/<id>/`. Never reuse a number. |
| `kind` | `bug`, `enhancement` (requested behaviour), or `feature` (working behaviour guarded against regressions; `fixedIn` = first version that has it). |
| `severity` | `P0` critical/blocker, `P1` high, `P2` medium, `P3` low (same scale as the docs). Reports sort by it. |
| `title` | One line, the issue as a statement. |
| `area` | `project`, `export`, `stage`, `apex` or `deploy`; tests run in this order. |
| `active` | Whether to keep testing it. |
| `introducedIn` / `fixedIn` | SQLcl versions, e.g. `26.2.2`; `null` when unknown or not yet. Which versions a test last failed on is not stored here: the configuration reports compute it from the results. |
| `testFrom` | Optional. For regressions: the oldest version to test, where the behaviour still worked (expected PASS below `introducedIn`). Nothing below 26.1 is tested. |
| `oracleStatus` | Free text: not reported, reported, confirmed (who, when), fixed. |
| `forumUrl`, `docRef`, `articleUrl`, `oracleDocUrl` | Where the issue is described: forum post, section in `docs/`, blog post, Oracle's own documentation (e.g. the documented layout the export contradicts). |
| `resetBefore`, `resetAfter` | Optional; `resetAfter: true` for a test that deploys (rebuild right after it). `resetBefore: true` for tests that need the database exactly at the baseline, such as a full schema export (011, 012, 019). The runner resets before them if any test ran since the last reset. |
| `workaround` | How users get around it today (information only; tests never use it). |
| `prompt` | How to test it, in words; enough for an agent to run it without the script. |
| `successCriteria` | What PASS means, checkable from files, output or the database. |
| `script` | `issues/<id>/test.sh`, or `null` for a prompt-only (MANUAL) test. |
| `modes` | Optional, for tests that depend on the APEX export mode: `{"readable": {...}, "apexlang": {...}}`, only the modes the test applies to. Each mode object holds that mode's `testFrom`, `introducedIn` and `fixedIn` (not at the top level then), and may override any other field, such as `oracleStatus`, `workaround` or `articleUrl`. |

When a bug turns out to differ between modes, add `modes` to its record rather than a new test. A mode-specific bug, like 010 (only in APEXlang mode), lists only that mode.

## Writing a new test

1. Find the issue in `docs/` (bugs list, enhancements, articles) or the forum post. Reproduce it by hand in the test project first, on a scratch branch, with the SQLcl version that has it; note the exact command and output.
2. Add the record to `tests.json` with the next free id, then `issues/<id>/test.sh`. Start the script with a comment saying what must hold, and `source "$(dirname "$0")/../../lib/common.sh"`.
3. End with `pass "<comment>"`, `fail "<comment>"` or `error "<comment>"` (exit 0/1/2). The comment goes into the results table: say what was observed, with names and numbers.
4. Rules:
   - Use only documented SQLcl commands, as a user would. Never the user's personal aliases or scripts.
   - Do not deploy (`lb update`, `project deploy`, `dist/install.sql`): the suite tests export and stage, and changes a test needs are made directly in the database and undone in its trap. The exception is a test whose subject is the deployment itself (025, 026): area `deploy` (runs last), `"resetBefore"` and `"resetAfter": true` so the runner rebuilds the database right after it. Deploy with `project_deploy` (dist/install.sql as the installer) and judge from the database (black box: does the application exist, is the changeset recorded), never from what Liquibase reports. Reading what the reset's own install recorded (017) is not deploying.
   - SQLcl often exits 0 on failure: decide from files, query results or output text (`Validation successful`, `Import successful`, `Stage processing completed`).
   - Pass paths to SQLcl through `native_path` (Git Bash paths are not Windows paths). SQLcl runs with the test project as its working directory, so repo-relative paths also work.
   - Name database objects `REG_<id>_*`, and drop them in an `EXIT` trap. Restore files with `restore_from_baseline <path>`.
   - Tests that commit or run `project stage` call `isolate_branch <id>` and `leave_branch` from the `EXIT` trap.
   - To give export or stage a real application change, use `remove_page_in_apex` and restore with `restore_apex_app` in the trap.
   - On Windows the file system ignores case: remove an export folder before exporting into it when names matter (`fresh_apex_export` does).
   - Use `warn` for problems during cleanup; it adds to the comment without changing the verdict.
   - Keep the fix and the workaround apart. The verdict (pass/fail) comes only from the documented command: an issue a workaround avoids is still a FAIL. A test that also checks the workaround calls `workaround works "<detail>"` or `workaround "does not work" "<detail>"`; the runner shows it in the results' own Workaround column (and in the open-issues report), never in the outcome or the comment.
   - Workarounds the test project needs in normal use (e.g. export filters) live in the project between `--TEST-<id> BEGIN` and `--TEST-<id> END`, so other tests are not disturbed by the bug. The test for that issue removes its block with `drop_workaround <id> <file>`, restores the file in its trap, and reports with `workaround` whether the block still works.
   - In APEXlang mode, project export refuses to overwrite uncommitted changes in the application folder (021). A test that exports twice commits the first export in between, on an isolated branch (see 003).
   - Some things only work connected as the schema owner (ORDS export): use `as_schema <helper>` with `SCHEMA_CONN`.
5. Run the new test on a version that has the issue and on one that does not, if available, in each of its modes: `bash regression/run.sh 26.3 <id>` (only versions of the current configuration can run). Both outcomes must come out right before the test counts as done.
6. Keep `tests.md` in sync: after **any** change to `tests.json` (new test, changed fields, `fixedIn` agreed with the user, deactivation), run `bash regression/catalog.sh` and commit `tests.json` and `tests.md` together.

Helpers in `lib/common.sh`: `workaround`, `base_ref`, `apex_apps_dir`, `exported_app_dir`, `set_apex_mode`, `sqlcl_script`, `as_schema`, `sql_value`, `native_path`, `apex_alias`, `drop_workaround`, `outside_apex_changes`, `fresh_apex_export`, `export_apex_app` (shared, once per run), `keep_only_apex_export`, `restore_from_baseline`, `restore_apex_app_dir`, `apex_import`, `apex_page_count`, `remove_page_in_apex`, `restore_apex_app`, `baseline_apexlang_copy`, `isolate_branch` / `leave_branch`, `commit_all`, `project_stage`, `project_deploy`, `deploy_problem`, `first_error`, `ver_ge`, `ver_in_range`.

## Changing the baseline

Each configuration has its own baseline: the branch and tag named in `configurations.json`. Changes apply to the configuration the test database selects (`environment.sh`); `baseline.sh` and `reset.sh` find its branch and tag themselves.

Some tests need something the baseline does not have yet (an ORDS module, a property, another object type). Change the test project, never only the database:

1. In the test project, branch from the configuration's branch, make the change in the database, then `project export`, commit, `project stage`, commit (or add a custom changeset with `project stage add-custom` when export cannot produce it, or when installing it as the installer would go wrong, as for ORDS).
2. Merge into the configuration's branch, then `bash regression/reset/baseline.sh "" <version>`: it moves the tag and rebuilds from it. Check the output ends with `Reset done` and the database contains the change.
3. Re-run the whole suite on the version the baseline was built with to confirm nothing else moved.

**A new configuration** (after an APEX or ORDS upgrade) gets its own branch, named after its id, from the previous configuration's tag; the previous branch and tag stay untouched, so each configuration's tests are independent of the others. On the new branch, with the oldest SQLcl of the new configuration:

1. Set `git.defaultBranch` in `.dbtools/project.config.json` to the new branch (and add it to `git.protectedBranches`, as `main` is): `project stage` compares with the default branch, and `run.sh` refuses a baseline whose `defaultBranch` is not the configuration's branch.
2. Reinstall the previous baseline's objects, then regenerate every file the old stack wrote that tests compare against: `project export` as the installer and as the schema (the ORDS export in `src/database/demo1/ords/`, test 019), the APEX export, and the stage output. Commit, `project stage`, commit.
3. Declare what was staged as a release (`project release -version <next>`): the baseline must not keep changes in `dist/releases/next/`, or later stages write empty changelogs.
4. Run `bash regression/reset/baseline.sh "" <version>`: it tags the tip of the branch with the configuration's `baselineTag` and rebuilds the database from it.
5. Run the whole suite on that SQLcl: its failures are NEW ISSUE by design; check each against the previous configuration (Interpreting results).

Keep the two connection setups apart. The baseline is installed and tested through the installer (`SQLCL_CONN`), like most real deployments. Material that only a schema connection produces (the ORDS export in `src/database/demo1/ords/` and `dist/releases/ords/`) stays in the baseline for the schema-connection tests, but is not installed (commented out in `dist/releases/main.changelog.xml`).

## Reports

Generate them from the saved results; never from memory.

| Report | How |
|---|---|
| All configurations, the latest version of each and its counts | `results/README.md` from `report.sh`. |
| One version, full table | `results/<configuration>/<version>/results.md`, written by `run.sh`. |
| What needs attention in a configuration's latest version (regressions, newly fixed, errors) | Top of `results/<configuration>/README.md` from `report.sh`. |
| Open issues by severity, with workarounds | `results/<configuration>/README.md`, second section. |
| Test-by-version matrix, with the version each test last failed on | `results/<configuration>/README.md`, last section. |
| Anything else (one issue's history across configurations, issues fixed between two versions, only P0/P1) | Query `tests.json` and `results/*/*/results.json` with jq and present a table. |

When the user wants a write-up for a forum post or the blog, start from the active configuration's `results/<configuration>/README.md`: lead with regressions and P0/P1 open issues, link each issue to its forum post, and state the SQLcl build, the configuration (APEX, ORDS and database versions from `results.json`'s `environment`) and the run date.
