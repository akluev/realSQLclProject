---
name: confluence-docs
description: 'Publish a set of Markdown documents (with images) to Confluence Cloud as a page tree, mark old pages as superseded, or export Confluence pages to Markdown, using the tools in confluence/. Use when asked to upload, import, migrate, refresh or hand over documentation in Confluence, to rename or deprecate old Confluence pages, or to check Confluence API access.'
---

# Confluence documentation import and export

Tools live in `confluence/`: `import/import_docs.py` (Markdown to Confluence), `import/legacy_notice.py` (rename old pages and add a "superseded" panel), `export/export_conf_page.sh` (Confluence to Markdown). Read `confluence/import/Confluence_Import_Guide.md` for the manifest format and commands. Only Python 3 (standard library) and `pandoc` are needed.

**This is a public repository.** Never put client names, site URLs, page IDs, tokens, emails or client document text in tracked files. Client-specific material goes in git-ignored files: `config.sh`, `manifest.json`, `state.json`, `build/`, `*.local.md` (all under `confluence/import/`). Keep a `CLIENT_NOTES.local.md` there (page IDs, tree decisions, skipped sources) so later corrections do not start from scratch.

## Workflow

1. **Check access first, read-only.** `source config.sh`, then `GET $CONFLUENCE_URL/rest/api/user/current` and `/api/v2/spaces?keys=<KEY>` with basic auth (email + API token).
   - A wrong password and a missing login both return the same `403 "caller cannot access Confluence"`, so identical 403s mean the token is not being accepted: expired (tokens last at most a year), revoked, or paired with the wrong email. A Jira `401` with the same credentials confirms it. Ask the user for a new token at id.atlassian.com; do not guess.
   - Use the v2 API (`/wiki/api/v2/...`) for pages and the v1 API for CQL search and attachments (`/wiki/rest/api/...`).
2. **Inventory the space** (paginated) before deciding anything. Prefer building a parallel tree over diffing old pages when the old content is stale; mark the old pages afterwards.
3. **Agree the tree with the user**, then write `manifest.json` (copy `manifest.example.json`): sections, titles, parents, sources. Titles must be unique in the space; use plain titles without numeric prefixes when old pages keep theirs.
4. **Dry run** (`python import_docs.py`): shows CREATE/UPDATE/SAME/CONFLICT, missing images, unresolved links, redactions. Inspect `build/*.xhtml`. Fix the manifest or sources until warnings are understood.
5. **Pilot** one image-heavy page plus its parents: `--apply --only landing,s1,04`. Have the user look at it in the browser.
6. **Full apply**, then a second dry run: everything must be `SAME`.
7. **Deprecate old pages** with `python legacy_notice.py "<new landing title>" "(Month YYYY)" <old page ids>`. It backs up body and version to `build/`, renames, prepends a warning panel. **Renaming breaks links that refer to the old title**: update the manifest (`external_titles`, `[[...]]` links) and `--apply` again.

## Content rules

- Strip front matter, in-page tables of contents, legacy Confluence wrapper HTML and the first H1 (the page title replaces it); the importer does this.
- Sanitize: the importer redacts tokens, private keys, emails and phones and flags `password=` style lines. Still scan sources by hand for credentials, connection strings and personal data beyond name and title. Fix the source too.
- Blog posts and informal writing: do not copy them. Write a short formal summary in the manifest (`body_md`) with a link to the original. Remove jokes, personal asides, pets, emojis and site-specific markup (for example Jekyll `{: .callout}`).
- Agent-oriented documents (skills, references) are written for AI; mention in the handoff that they may need rewriting for people.
- Sanity-check claims in summaries against the source. Do not describe a tool from its title.

## Safety

- Dry run is the default; `--apply` creates and updates only manifest pages and never deletes. It refuses to overwrite a page edited in Confluence since publication (version mismatch) and skips title conflicts.
- If a run is interrupted, a page may exist in Confluence but not in `state.json`: the next dry run reports `CONFLICT` for its title. Look up the page (`/api/v2/pages?title=...`), confirm it is yours (parent, date), and add it to `state.json` with `"hash": ""` and its version, then run `--apply`.
- Confirm with the user before any write to an existing client page (renames, notices) and before the full apply. Do not commit unless asked.
