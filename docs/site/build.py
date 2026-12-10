#!/usr/bin/env python3
"""Build the self-contained documentation page.

    python3 docs/site/build.py            # -> docs/site/cluster.html

index.html, site.css and site.js are the sources. The build
  * fills <code data-from="PATH" [data-start="TEXT" data-n="N"]> with the
    current contents of that repository file (so excerpts cannot drift),
  * embeds every linked source file for the in-page source viewer,
  * checks that internal anchors, data-ref targets and source paths exist,
  * inlines CSS and JS into one HTML file.
Exits non-zero on any broken reference.
"""
import html
import json
import re
import sys
from pathlib import Path

SITE = Path(__file__).resolve().parent
REPO = SITE.parent.parent
OUT = SITE / "cluster.html"
# Never embed files that are git-ignored for being private.
PRIVATE = re.compile(r"(^|/)(inventory/hosts\.yml|inventory/enrolled\.yml|inventory/group_vars/all/site\.yml|inventory/host_vars/(?!\.gitkeep)|\.facts_cache/|discovery/)|\.key$|vault")

errors = []


def repo_path(href):
    p = (SITE / href).resolve()
    try:
        return p.relative_to(REPO).as_posix()
    except ValueError:
        errors.append(f"link outside the repository: {href}")
        return None


def read(rel):
    if PRIVATE.search(rel):
        errors.append(f"refusing to embed private file {rel}")
        return None
    f = REPO / rel
    if not f.is_file():
        errors.append(f"missing source file {rel}")
        return None
    return f.read_text(encoding="utf-8")


def fill(m):
    attrs = m.group(1)
    a = dict(re.findall(r'([\w-]+)="([^"]*)"', attrs))
    a.update(re.findall(r"([\w-]+)='([^']*)'", attrs))
    text = read(a["data-from"])
    if text is None:
        return m.group(0)
    lines = text.rstrip("\n").split("\n")
    if "data-start" in a:
        start = html.unescape(a["data-start"])
        idx = next((i for i, line in enumerate(lines) if start in line), None)
        if idx is None:
            errors.append(f"{a['data-from']}: start marker {start!r} not found")
            return m.group(0)
        lines = lines[idx: idx + int(a.get("data-n", len(lines)))]
    return f"<code{attrs}>{html.escape(chr(10).join(lines), quote=False)}</code>"


def main():
    page = (SITE / "index.html").read_text(encoding="utf-8")
    page = re.sub(r"<code(\s[^>]*data-from=[^>]*)></code>", fill, page)

    ids = re.findall(r'\sid="([^"]+)"', page)
    dup = {i for i in ids if ids.count(i) > 1}
    if dup:
        errors.append(f"duplicate ids: {sorted(dup)}")
    idset = set(ids)
    for ref in set(re.findall(r'href="#([^"]+)"', page)) | set(re.findall(r'data-ref="([^"]+)"', page)):
        if ref not in idset:
            errors.append(f"broken internal reference #{ref}")

    js = (SITE / "site.js").read_text(encoding="utf-8")
    for ref in set(re.findall(r'"((?:c|m)-[a-z-]+)"', js)):
        if ref not in idset:
            errors.append(f"site.js references missing id #{ref}")

    sources = {}
    hrefs = re.findall(r'<a class="src" href="([^"]+)"', page)
    for href in hrefs:
        rel = repo_path(href)
        if rel and rel not in sources:
            text = read(rel)
            if text is not None:
                sources[rel] = text
    for rel in re.findall(r'data-from="([^"]+)"', page):
        if rel not in sources and (t := read(rel)) is not None:
            sources[rel] = t

    css = (SITE / "site.css").read_text(encoding="utf-8")
    data = json.dumps(sources, ensure_ascii=False).replace("</", "<\\/")
    page = page.replace('<link rel="stylesheet" href="site.css">', f"<style>\n{css}</style>")
    page = page.replace('<script src="site.js"></script>',
                        f'<script type="application/json" id="sources-data">{data}</script>\n<script>\n{js}</script>')

    if errors:
        print("\n".join("error: " + e for e in errors), file=sys.stderr)
        return 1
    OUT.write_text(page, encoding="utf-8")
    print(f"wrote {OUT.relative_to(REPO)}: {len(page) // 1024} KiB, {len(sources)} source files embedded, "
          f"{len(idset)} anchors checked")
    return 0


if __name__ == "__main__":
    sys.exit(main())
