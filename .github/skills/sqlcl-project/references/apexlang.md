# APEXlang compile and validation

Use this workflow when the user asks to compile, import, or validate an APEX application from APEXlang source.

## Version requirement

Run the SQLcl version check through MCP. `apex import` and `apex validate` require SQLcl 26.1.2 or later (`_sqlplus_release >= 2601020000`). Stop and report an older or indeterminate version.

## Resolve application details

Never guess the workspace, owner, alias, or input path. After connecting and inspecting schema information, query through MCP:

```sql
select application_id,
       lower(owner)                                                                      as schema_lc,
       lower(alias)                                                                      as alias_lc,
       workspace,
       'src/database/' || lower(owner) || '/apex_apps/f' || application_id || '/' ||
       lower(alias)                                                                      as input_path
  from apex_applications
 where application_id = <app_id>;
```

If no row is returned, stop and report that the application was not found on the active connection.

## Validate

Validation is read-only and works through the MCP SQLcl-command tool:

```text
apex validate -input src/database/<schema>/apex_apps/f<app_id>/<alias> -ws <workspace>
```

## Import: check connection autocommit first

Before importing, inspect the AUTOCOMMIT value returned by the MCP connection tool and run `show autocommit` through the MCP SQLcl-command tool. Do not change autocommit as part of this workflow.

- If autocommit is ON (including `IMMEDIATE`), stop before import. Tell the user that this connection is currently unsuitable for APEX import due to the MCP autocommit bug. They need a saved connection with JDBC `autoCommit=false`; they can create one using the Oracle SQL Developer extension for VS Code. After connecting to the replacement through MCP, verify that the connection tool reports AUTOCOMMIT OFF and `show autocommit` also reports OFF before importing.
- Do not issue `set autocommit off` as a workaround. It can report script-level OFF while JDBC connection-level autocommit remains ON. If the connection tool reports ON, a later `show autocommit` result of OFF does not clear the import gate. If connection-level status is unknown, establish it through a fresh MCP connection before importing.
- With connection-level autocommit OFF and `show autocommit` OFF, run the authorized import through MCP. Both synchronous and asynchronous imports succeeded in SQLcl 26.3.2 testing. For asynchronous execution, poll the returned request ID to completion before retrying or reporting the result.

```text
apex import -input <resolved-app-path> -ws <workspace>
```

With JDBC autocommit ON, import may report `ORA-17273: Could not commit with auto-commit enabled` (or `ORA-17274` for rollback). Changes can persist despite the reported error; do not assume the import rolled back or that the whole application imported successfully. Report the error and check the relevant live state before any retry.

Do not invoke a local SQLcl executable or another database client as an agent workaround.

Projects may provide aliases such as `prj_compile` and `prj_validate` for humans using SQLcl directly. Their existence does not authorize the agent to bypass the required MCP workflow.

The bundled `sqlcl-project-aliases.xml` file can be loaded and persisted by a human SQLcl user when requested:

```text
alias load <path-to-skill>/sqlcl-project-aliases.xml
alias save
```
