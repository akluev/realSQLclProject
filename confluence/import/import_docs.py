#!/usr/bin/env python3
"""Manifest-driven Markdown -> Confluence Cloud importer (dry run by default).

Dependencies: Python 3.9+ standard library and pandoc on PATH. Nothing to pip install.

Usage (from confluence/import):
    python import_docs.py                      # dry run: render, validate, print the plan (reads Confluence, writes nothing)
    python import_docs.py --apply              # create / update pages and upload images
    python import_docs.py --apply --only 04,05 # only these manifest keys

Credentials come from the environment or from config.sh (see config.sh.example):
    CONFLUENCE_URL, CONFLUENCE_EMAIL, CONFLUENCE_API_TOKEN, CONFLUENCE_SPACE_KEY

Local state (page IDs, content hashes) is kept in state.json next to the manifest, so a rerun
updates only what changed and never creates duplicates. Rendered pages go to build/ for inspection.
Never delete anything: the script only creates and updates the pages listed in the manifest.
"""
import argparse, base64, hashlib, html, json, os, re, subprocess, sys, urllib.error
import urllib.parse, urllib.request, uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
UA = "docs-importer/1.0"
CODE_LANGS = {"sql", "xml", "bash", "yaml", "json", "javascript", "powershell", "python", "java", "css", "html"}
LANG_ALIAS = {"plsql": "sql", "sh": "bash", "shell": "bash", "js": "javascript", "yml": "yaml", "ps1": "powershell"}

# Strong patterns are redacted automatically; REVIEW patterns are only reported.
REDACT = [
    ("api-token", re.compile(r"ATATT[\w-]{20,}")),
    ("stripe-key", re.compile(r"\b[sr]k_(?:live|test)_\w{10,}")),
    ("private-key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("email", re.compile(r"\b(?!noreply@)[\w.+-]+@(?!example\.|company\.com)[\w-]+\.[\w.-]+\b")),
    ("phone", re.compile(r"\b\d{3}[-.\s]\d{3}[-.\s]\d{4}\b")),
    ("user/password@host", re.compile(r"\b\w+/(?!oracle@|password@|pwd@|secret@)[^\s@/'\"<>]{3,}@(?!//?localhost|(?:[\w.-]*example)|<)[\w.:/-]{3,}")),
]
REVIEW = [
    ("password/secret assignment", re.compile(r"(?i)\b(password|passwd|pwd|secret|api[_-]?key|token)\b[\"']?\s*[:=]\s*[\"']?([^\s\"'<>${}*\[\]]{4,})")),
]


def load_config():
    cfg = {}
    f = HERE / "config.sh"
    if f.exists():
        for line in f.read_text(encoding="utf-8").splitlines():
            m = re.match(r"\s*(?:export\s+)?(CONFLUENCE_\w+)=(.*)", line)
            if m:
                v = m.group(2).strip()
                q = re.match(r"([\"'])(.*?)\1", v)
                cfg[m.group(1)] = q.group(2) if q else v.split("#")[0].strip()
    for k in ("CONFLUENCE_URL", "CONFLUENCE_EMAIL", "CONFLUENCE_API_TOKEN", "CONFLUENCE_SPACE_KEY"):
        if os.environ.get(k):
            cfg[k] = os.environ[k]
    return cfg


class Api:
    def __init__(self, base, email, token):
        self.base = base.rstrip("/")
        u = urllib.parse.urlparse(self.base)
        self.origin = f"{u.scheme}://{u.netloc}"
        self.auth = "Basic " + base64.b64encode(f"{email}:{token}".encode()).decode()

    def call(self, method, url, body=None, headers=None, raw=None):
        if url.startswith("/") and not url.startswith("/wiki/"):
            url = self.base + url
        elif url.startswith("/wiki/"):
            url = self.origin + url
        h = {"Authorization": self.auth, "Accept": "application/json", "User-Agent": UA}
        data = raw
        if body is not None:
            data = json.dumps(body).encode()
            h["Content-Type"] = "application/json"
        h.update(headers or {})
        req = urllib.request.Request(url, data=data, headers=h, method=method)
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                txt = r.read().decode("utf-8")
                return r.status, (json.loads(txt) if txt else {})
        except urllib.error.HTTPError as e:
            return e.code, {"error": e.read().decode("utf-8", "replace")[:600]}


# ---------------------------------------------------------------- rendering
def strip_front_matter(text):
    meta = {}
    if text.startswith("---\n"):
        end = text.find("\n---\n", 4)
        if end > 0:
            for line in text[4:end].splitlines():
                m = re.match(r"(\w+):\s*(.*)", line)
                if m:
                    meta[m.group(1)] = m.group(2).strip().strip("\"'")
            text = text[end + 5:]
    return meta, text


def sanitize(text):
    findings, count = [], 0
    for name, rx in REDACT:
        def sub(m, name=name):
            nonlocal count
            count += 1
            findings.append(f"redacted {name}")
            return "[REDACTED]"
        text = rx.sub(sub, text)
    for name, rx in REVIEW:
        for m in rx.finditer(text):
            findings.append(f"REVIEW {name}: ...{m.group(0)[:12]}*** (line {text[:m.start()].count(chr(10)) + 1})")
    return text, findings


def pandoc(md):
    p = subprocess.run(["pandoc", "-f", "gfm-raw_html-gfm_auto_identifiers", "-t", "html5", "--wrap=none", "--no-highlight"],
                       input=md.encode("utf-8"), capture_output=True)
    if p.returncode:
        raise RuntimeError(p.stderr.decode("utf-8", "replace"))
    return p.stdout.decode("utf-8").replace("\r\n", "\n")


def cdata(s):
    return "<![CDATA[" + s.replace("]]>", "]]]]><![CDATA[>") + "]]>"


def norm(p):
    return os.path.normcase(os.path.normpath(str(p)))


class Renderer:
    def __init__(self, manifest):
        self.m = manifest
        self.pages = manifest["pages"]
        self.by_src = {}
        for p in self.pages:
            if p.get("source"):
                self.by_src[norm(p["source"])] = p
        self.titles = {p["title"] for p in self.pages} | set(manifest.get("external_titles", []))

    def link_title(self, title, text):
        return (f'<ac:link><ri:page ri:content-title="{html.escape(title)}"/>'
                f'<ac:link-body>{text}</ac:link-body></ac:link>')

    def render(self, page):
        warns, images, unresolved = [], {}, []
        src = page.get("source")
        meta, md = ({}, page.get("body_md", ""))
        srcdir = None
        if src:
            meta, md = strip_front_matter(Path(src).read_text(encoding="utf-8"))
            srcdir = Path(src).parent
            md = re.sub(r"\A\s*# [^\n]*\n", "", md)                          # title is the page title
            md = re.sub(r"(?m)^\s*[-*] \[[^\]]*\]\(#[^)]*\)\s*$\n?", "", md)  # in-page TOC lines
            if page.get("kind") == "blog":
                paras = [b for b in re.split(r"\n\s*\n", md.strip()) if b.strip() and not b.lstrip().startswith(("#", "```", "|", "!["))]
                md = "\n\n".join(paras[: page.get("excerpt_paragraphs", 2)])
                md += f"\n\nRead the full post: [{page['blog_url']}]({page['blog_url']})"
        if page.get("prepend_md"):
            md = page["prepend_md"] + "\n\n" + md
        md = re.sub(r"(?m)^[ \t]*</?div\b[^>]*>[ \t]*\n?", "", md)   # legacy Confluence wrapper divs
        md, findings = sanitize(md)
        h = pandoc(md)
        # drop style/class/id attributes (except on pre/code, needed for language)
        h = re.sub(r"<(?!pre\b|code\b)([a-z0-9]+)((?:\s[^>]*?)?)(/?)>",
                   lambda m: "<" + m.group(1) + re.sub(r'\s(?:style|class|id)="[^"]*"', "", m.group(2)) + m.group(3) + ">", h)
        # code blocks -> code macro
        def code(m):
            lang = (m.group(1) or "").lower()
            lang = LANG_ALIAS.get(lang, lang)
            body = html.unescape(m.group(2))
            p = f'<ac:parameter ac:name="language">{lang}</ac:parameter>' if lang in CODE_LANGS else ""
            return f'<ac:structured-macro ac:name="code">{p}<ac:plain-text-body>{cdata(body)}</ac:plain-text-body></ac:structured-macro>'
        h = re.sub(r'<pre(?: class="([\w-]+)")?><code(?: class="[^"]*")?>(.*?)</code></pre>', code, h, flags=re.S)
        stash = []
        def keep(m):
            stash.append(m.group(0))
            return f"@@CODE{len(stash) - 1}@@"
        h = re.sub(r'<ac:structured-macro ac:name="code">.*?</ac:structured-macro>', keep, h, flags=re.S)
        h = re.sub(r"<code>(.*?)</code>", keep, h, flags=re.S)
        h = re.sub(r"<colgroup>.*?</colgroup>", "", h, flags=re.S)
        h = re.sub(r'<input type="checkbox"[^>]*checked[^>]*/?>', "☑ ", h)
        h = re.sub(r'<input type="checkbox"[^>]*/?>', "☐ ", h)
        h = h.replace("&nbsp;", "&#160;")

        def img(m):
            attrs = m.group(1)
            s = re.search(r'src="([^"]*)"', attrs)
            a = re.search(r'alt="([^"]*)"', attrs)
            s = html.unescape(s.group(1)) if s else ""
            alt = a.group(1) if a else ""
            if s.startswith("/wiki/") and "emoticons" in s:
                return ""
            if re.match(r"https?://", s):
                return f'<ac:image ac:alt="{alt}"><ri:url ri:value="{html.escape(s)}"/></ac:image>'
            if not srcdir:
                warns.append(f"image without source dir: {s}")
                return alt
            path = (srcdir / urllib.parse.unquote(s)).resolve()
            if not path.exists():
                warns.append(f"missing image: {s}")
                return f"[missing image: {alt or s}]"
            name = path.name
            if name in images and images[name] != path:
                warns.append(f"image name clash: {name}")
            images[name] = path
            return f'<ac:image ac:alt="{alt}"><ri:attachment ri:filename="{html.escape(name)}"/></ac:image>'
        h = re.sub(r"<img\b([^>]*?)/?>", img, h)

        def link(m):
            href, text = html.unescape(m.group(1)), m.group(2)
            if re.match(r"(https?:|mailto:)", href):
                return m.group(0)
            if href.startswith("#"):
                return text
            path, _, _frag = href.partition("#")
            tgt = (srcdir / urllib.parse.unquote(path)).resolve() if srcdir else None
            if tgt is not None:
                hit = self.by_src.get(norm(tgt))
                if not hit:
                    base = tgt.name.lstrip("0")
                    hit = next((q for q in self.pages if q.get("source") and Path(q["source"]).name.lstrip("0") == base), None)
                if hit:
                    return self.link_title(hit["title"], text)
                for g in self.m.get("github_roots", []):
                    root = Path(g["path"]).resolve()
                    try:
                        rel = tgt.relative_to(root).as_posix()
                    except ValueError:
                        continue
                    if tgt.exists():
                        return f'<a href="{g["url"]}/{rel}">{text}</a>'
            unresolved.append(href)
            return text
        h = re.sub(r'<a href="([^"]*)"[^>]*>(.*?)</a>', link, h, flags=re.S)

        def wiki(m):
            t, _, txt = m.group(1).partition("|")
            if t not in self.titles:
                if not src:
                    warns.append(f"[[{t}]] is not a page in the manifest")
                return m.group(0)
            return self.link_title(t, html.escape(txt or t))
        h = re.sub(r"\[\[([^\]]+)\]\]", wiki, h)

        h = re.sub(r"</?(?:div|span|font)\b[^>]*>", "", h)          # leftover legacy wrappers
        h = re.sub(r"@@CODE(\d+)@@", lambda m: stash[int(m.group(1))], h)
        if unresolved:
            warns.append(f"{len(unresolved)} link(s) to files outside the docs rendered as plain text, e.g. {unresolved[0]}")
        if page.get("banner"):
            h = ('<ac:structured-macro ac:name="info"><ac:rich-text-body><p>'
                 + html.escape(page["banner"]) + "</p></ac:rich-text-body></ac:structured-macro>" + h)
        if page.get("children"):
            h += '<ac:structured-macro ac:name="children"><ac:parameter ac:name="all">true</ac:parameter></ac:structured-macro>'
        return h, images, warns + findings


# ---------------------------------------------------------------- main
def sha(storage, images):
    d = hashlib.sha256(storage.encode())
    for n in sorted(images):
        d.update(n.encode()); d.update(images[n].read_bytes())
    return d.hexdigest()


def expand(manifest):
    roots = manifest.get("roots", {})
    for p in manifest["pages"]:
        for k in ("source",):
            if p.get(k):
                s = p[k]
                for r, v in roots.items():
                    s = s.replace("{" + r + "}", v)
                p[k] = s
    return manifest


def upload_attachment(api, page_id, name, path):
    st, d = api.call("GET", f"/rest/api/content/{page_id}/child/attachment?filename={urllib.parse.quote(name)}")
    existing = d.get("results", []) if st == 200 else []
    url = f"/rest/api/content/{page_id}/child/attachment" + (f"/{existing[0]['id']}/data" if existing else "")
    b = uuid.uuid4().hex
    body = (f'--{b}\r\nContent-Disposition: form-data; name="minorEdit"\r\n\r\ntrue\r\n'
            f'--{b}\r\nContent-Disposition: form-data; name="file"; filename="{name}"\r\n'
            f'Content-Type: application/octet-stream\r\n\r\n').encode() + path.read_bytes() + f"\r\n--{b}--\r\n".encode()
    return api.call("POST", url, raw=body, headers={"X-Atlassian-Token": "no-check",
                                                      "Content-Type": f"multipart/form-data; boundary={b}"})


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default=str(HERE / "manifest.json"))
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--only", default="")
    a = ap.parse_args()
    mpath = Path(a.manifest)
    manifest = expand(json.loads(mpath.read_text(encoding="utf-8")))
    statef = mpath.with_name("state.json")
    state = json.loads(statef.read_text(encoding="utf-8")) if statef.exists() else {}
    build = HERE / "build"; build.mkdir(exist_ok=True)
    only = {k for k in a.only.split(",") if k}

    cfg = load_config()
    api = Api(cfg["CONFLUENCE_URL"], cfg["CONFLUENCE_EMAIL"], cfg["CONFLUENCE_API_TOKEN"])
    st, d = api.call("GET", f"/api/v2/spaces?keys={cfg['CONFLUENCE_SPACE_KEY']}")
    online = st == 200 and d.get("results")
    existing = {}
    if online:
        space_id = d["results"][0]["id"]
        url = f"/api/v2/spaces/{space_id}/pages?limit=250"
        while url:
            st, d = api.call("GET", url)
            for r in d.get("results", []):
                existing[r["title"]] = r["id"]
            url = d.get("_links", {}).get("next")
        print(f"[info] space {cfg['CONFLUENCE_SPACE_KEY']} ({space_id}): {len(existing)} existing pages")
    else:
        print(f"[warn] cannot read Confluence (HTTP {st}); title-conflict check skipped")
        if a.apply:
            sys.exit("refusing to apply while offline")

    r = Renderer(manifest)
    ids = {None: manifest["root_parent_id"]}
    depth = {None: 0}
    totals = {"CREATE": 0, "UPDATE": 0, "SAME": 0, "CONFLICT": 0}
    problems = []
    for p in manifest["pages"]:
        key = p["key"]
        depth[key] = depth[p.get("parent")] + 1
        storage, images, notes = r.render(p)
        (build / f"{key}.xhtml").write_text(storage, encoding="utf-8")
        h = sha(storage, images)
        rec = state.get(key)
        if rec:
            action = "SAME" if rec["hash"] == h else "UPDATE"
        elif p["title"] in existing:
            action = "CONFLICT"
            notes.append(f"title already exists in space (id {existing[p['title']]}); not touching it")
        else:
            action = "CREATE"
        if only and key not in only:
            action_do = False
        else:
            action_do = a.apply
        totals[action] += 1
        size = f"{len(storage) / 1024:.0f}KB"
        extra = f" imgs={len(images)}" if images else ""
        print(f"{'  ' * depth[key]}[{action}] {p['title']}  ({p.get('kind', 'page')}, {size}{extra})")
        for n in notes:
            print(f"{'  ' * depth[key]}    ! {n}")
            problems.append((p["title"], n))

        if action_do and action in ("CREATE", "UPDATE"):
            parent = ids.get(p.get("parent"))
            if parent is None:
                print("    skipped: parent not created yet"); continue
            if action == "CREATE":
                st, d = api.call("POST", "/api/v2/pages", {"spaceId": space_id, "status": "current", "title": p["title"],
                                 "parentId": parent, "body": {"representation": "storage", "value": storage}})
                if st not in (200, 201):
                    print(f"    FAILED {st}: {d}"); continue
                pid, ver = d["id"], 1
            else:
                pid = rec["id"]
                st, cur = api.call("GET", f"/api/v2/pages/{pid}")
                if st != 200 or cur["version"]["number"] != rec["version"]:
                    print(f"    STOP: page {pid} was edited in Confluence (version {cur.get('version', {}).get('number')}, expected {rec['version']}); not overwriting")
                    continue
                ver = cur["version"]["number"] + 1
                st, d = api.call("PUT", f"/api/v2/pages/{pid}", {"id": pid, "status": "current", "title": p["title"],
                                 "body": {"representation": "storage", "value": storage}, "version": {"number": ver}})
                if st != 200:
                    print(f"    FAILED {st}: {d}"); continue
            for name, path in images.items():
                s2, d2 = upload_attachment(api, pid, name, path)
                if s2 not in (200, 201):
                    print(f"    attachment {name} FAILED {s2}: {d2}")
            state[key] = {"id": pid, "hash": h, "version": ver, "title": p["title"]}
            statef.write_text(json.dumps(state, indent=1), encoding="utf-8")
            ids[key] = pid
        elif rec:
            ids[key] = rec["id"]
        elif p["title"] in existing and action == "CONFLICT":
            pass

    print("\nSummary:", ", ".join(f"{k}={v}" for k, v in totals.items()),
          f"| warnings={len(problems)} | mode={'APPLY' if a.apply else 'DRY RUN (nothing written to Confluence)'}")
    (build / "report.txt").write_text("\n".join(f"{t}: {n}" for t, n in problems), encoding="utf-8")


if __name__ == "__main__":
    main()
