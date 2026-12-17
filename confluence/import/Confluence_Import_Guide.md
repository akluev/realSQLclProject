# Markdown → Confluence Import Guide

Publishes a tree of Markdown documents (and their images) into a Confluence Cloud space, under an existing
parent page. It is the reverse of the [export guide](../export/Confluence_Export_Guide.md). It is a one-shot,
rerunnable publisher, not a sync service: it only creates and updates the pages listed in the manifest and
never deletes anything.

## 1. Files

| File | Tracked in git | Purpose |
| --- | --- | --- |
| `import_docs.py` | yes | The importer (Python 3.9+ standard library and `pandoc`; nothing to `pip install`). |
| `config.sh.example` | yes | Template for credentials. |
| `manifest.example.json` | yes | Template for the page tree. |
| `config.sh` | **no** (git-ignored) | Your Confluence URL, email, API token and space key. |
| `manifest.json` | **no** (git-ignored) | The real page tree: titles, parents, source paths, client page IDs. |
| `state.json` | **no** (git-ignored) | Created pages, versions and content hashes. Makes reruns safe. |
| `build/` | **no** (git-ignored) | Rendered Confluence storage markup for every page, plus `report.txt`. |

## 2. One-time setup

1. Install pandoc (`winget install --source winget --exact --id JohnMacFarlane.Pandoc`) and Python 3.
2. Create an API token at <https://id.atlassian.com/manage-profile/security/api-tokens>. Tokens expire (at most
   one year), so a `403`/`401` on a previously working token usually means it needs renewing.
3. `cp config.sh.example config.sh` and fill it in. Check access first:
   ```bash
   source config.sh
   curl -s -u "$CONFLUENCE_EMAIL:$CONFLUENCE_API_TOKEN" "$CONFLUENCE_URL/rest/api/user/current"
   ```
4. `cp manifest.example.json manifest.json` and describe the tree (section 3).

## 3. The manifest

Pages are listed parent-first. Each entry has `key` (unique), `title` (unique in the space), `parent` (a key, or
`null` for the top page, which goes under `root_parent_id`) and a `kind`:

- `page`: a Markdown file given by `source`. The first `# H1`, front matter and in-page table-of-contents lists are
  removed; fenced code becomes Confluence code macros; local images become attachments; relative links to other
  manifest pages become Confluence page links.
- `section`: a generated page made from `body_md`; `"children": true` appends a child-pages list.
- `blog`: an excerpt (first `excerpt_paragraphs`) of a blog post plus a link to `blog_url`.

Extras: `banner` adds an info panel; `[[Page Title]]` in `body_md` becomes a page link; `external_titles` lists
existing pages you link to but do not manage. `{docs}`-style tokens in `source` expand from `roots`.
Relative links to files that are not manifest pages become GitHub links (`github_roots`) or plain text.

## 4. Running

```bash
python import_docs.py                 # DRY RUN: prints the tree and warnings, writes nothing to Confluence
python import_docs.py --apply --only 04   # pilot: one page, then check it in the browser
python import_docs.py --apply         # publish everything
```

The dry run reads the space once to detect title conflicts (`CONFLICT`: the page is left alone). A second
dry run after `--apply` shows `SAME` for every page, which proves no duplicates are proposed. If someone edits a
page in Confluence after you published it, the next `--apply` stops for that page instead of overwriting it.

## 5. Sanitizing

Before upload the importer redacts private keys, Atlassian/Stripe tokens, email addresses (except
`example`/`company.com`) and phone numbers, and flags `password=`/`token=` style assignments as `REVIEW`.
Fix the source Markdown too, so the secret is not left in the repository.

## 6. Known limits

- Raw HTML in the Markdown is dropped; tables and lists convert, complex HTML layouts do not.
- Links to source files outside the documentation set render as plain text.
- Agent-oriented documents (skills, references) are published as written; rewrite them for people if needed.
- Moving or deleting the old pages is done in Confluence, by hand.

## 7. Marking old pages as superseded

```bash
python legacy_notice.py "<new landing page title>" "(November 2025)" <old_page_id> [<old_page_id> ...]
```

For each page it saves the original body and version to `build/backup_<id>_v<n>.json`, appends the suffix to the
title, and prepends a warning panel linking to the new landing page. A page that already has the notice is skipped.
Renaming breaks links that use the old title: update the manifest (`external_titles` and any `[[...]]` links) and
run `--apply` again.

## 8. For agents

The repeatable procedure, with the pitfalls found so far, is recorded in the `confluence-docs` agent skill
(`.claude/skills/confluence-docs/SKILL.md`). Client-specific files stay git-ignored; this repository is public.
