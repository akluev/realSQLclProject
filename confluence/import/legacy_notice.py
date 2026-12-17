#!/usr/bin/env python3
"""Rename old pages with a date suffix and prepend a 'superseded' notice. Backs up body+version first.
Usage: python legacy_notice.py <landing title> <suffix> <page_id> [<page_id> ...]"""
import html, json, sys
from pathlib import Path
import importlib.util
spec = importlib.util.spec_from_file_location("imp", Path(__file__).with_name("import_docs.py"))
imp = importlib.util.module_from_spec(spec); spec.loader.exec_module(imp)

landing, suffix, ids = sys.argv[1], sys.argv[2], sys.argv[3:]
cfg = imp.load_config()
api = imp.Api(cfg["CONFLUENCE_URL"], cfg["CONFLUENCE_EMAIL"], cfg["CONFLUENCE_API_TOKEN"])
out = Path(__file__).with_name("build"); out.mkdir(exist_ok=True)
for pid in ids:
    st, d = api.call("GET", f"/api/v2/pages/{pid}?body-format=storage")
    if st != 200: print(pid, "GET failed", st, d); continue
    title, ver, body = d["title"], d["version"]["number"], d["body"]["storage"]["value"]
    (out / f"backup_{pid}_v{ver}.json").write_text(json.dumps(d, indent=1), encoding="utf-8")
    if title.endswith(suffix) or "has been superseded" in body:
        print(pid, "already done:", title); continue
    notice = ('<ac:structured-macro ac:name="warning"><ac:rich-text-body><p><strong>' + html.escape(suffix.strip("() ")) +
              ' version.</strong> This documentation has been superseded by <ac:link><ri:page ri:content-title="' + html.escape(landing) +
              '"/><ac:link-body>' + html.escape(landing) + '</ac:link-body></ac:link>. It is kept for reference only and may be removed.</p>'
              '</ac:rich-text-body></ac:structured-macro>')
    new = f"{title} {suffix}"
    st, r = api.call("PUT", f"/api/v2/pages/{pid}", {"id": pid, "status": "current", "title": new,
                     "body": {"representation": "storage", "value": notice + body}, "version": {"number": ver + 1, "message": "Superseded notice"}})
    print(pid, "->", new if st == 200 else f"FAILED {st} {r}")
