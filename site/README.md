# site/

Static site for the project, built from `site/src/*.md` + a shared
template. No framework, one Python dependency managed in a local venv.

```bash
site/build.sh        # build into site/_build/
site/build.sh -s     # build + serve on http://localhost:8080
```

## Publishing (GitHub Pages)

The repo ships a GitHub Actions workflow (`.github/workflows/site.yml`)
that builds the site on every push to `master` and deploys it to
GitHub Pages. To publish:

1. Make the repository public (Pages on free-plan private repos is
   not available).
2. Settings → Pages → Build and deployment → **Source: GitHub Actions**.
3. The next push (or a manual run of the workflow) publishes the site.

## Adding a page

Drop a new `site/src/<name>.md`; the build script renders every md
file in `src/` with the shared `template.html`. Internal links are
plain relative `.html` links.
