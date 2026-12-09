#!/bin/sh
# build.sh - build the static site into site/_build/ (gitignored).
#
# Renders site/src/*.md through python-markdown (managed in a local
# venv, no global installs), wraps them in site/template.html, and
# copies the repo evidence images referenced by the pages.
#
# Usage:  site/build.sh            # build
#         site/build.sh -s         # serve _build/ on http://localhost:8080
set -eu

cd "$(dirname "$0")"
SRC=src
OUT=_build
VENV=.venv
REPO=..

# --- markdown renderer in an isolated venv -------------------------------
if [ ! -x "$VENV/bin/python" ]; then
	echo ">> creating build venv (one-time)..."
	python3 -m venv "$VENV"
	"$VENV/bin/pip" -q install --disable-pip-version-check "markdown>=3.5"
fi

rm -rf "$OUT"
mkdir -p "$OUT"

"$VENV/bin/python" - "$SRC" "$OUT" <<'PY'
import sys, re
import markdown
from pathlib import Path

src, out = Path(sys.argv[1]), Path(sys.argv[2])
tpl = Path("template.html").read_text()

md = markdown.Markdown(extensions=["tables", "fenced_code", "toc"])
for page in sorted(src.glob("*.md")):
    html = md.convert(page.read_text())
    md.reset()
    # first heading becomes the page title
    m = re.search(r"<h1[^>]*>(.*?)</h1>", html)
    title = re.sub(r"<[^>]+>", "", m.group(1)) if m else page.stem
    page_html = (tpl
                 .replace("{{TITLE}}", title)
                 .replace("{{CONTENT}}", html))
    (out / (page.stem + ".html")).write_text(page_html)
    print(f">> {page.name} -> {page.stem}.html")
PY

# --- static assets --------------------------------------------------------
cp ../assets/social-preview.png "$OUT/" 2>/dev/null || true
if [ -f "$REPO/research/probe-output.txt" ]; then
	cp "$REPO/research/probe-output.txt" "$OUT/probe-output.txt"
fi

echo ">> site built into $PWD/$OUT"

if [ "${1:-}" = "-s" ]; then
	echo ">> serving on http://localhost:8080 (Ctrl-C to stop)"
	cd "$OUT" && exec python3 -m http.server 8080
fi
