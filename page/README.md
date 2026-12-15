# Parallax website

The published site is the semantic HTML, CSS, and JavaScript in `web/`. It uses the existing `lib/l10n/app_{en,pt,th}.arb` files for translated content. The Flutter project remains available for native development, but the public site and its build no longer depend on Flutter's canvas renderer.

## Build locally and for deployment

```bash
cd page
PARALLAX_DEPLOYED_AT=2026-12-15T16:16:56+07:00 python3 scripts/build_release.py
```

The output is `page/build/web`. Use the actual deployment timestamp, with seconds and the `+07:00` offset, for a release. The script writes the same website metadata to `version.json`; native download versions and filenames are set independently in `release-assets.json`. Verify those native assets are published before deploying a manifest that points to them.

For a separate preview directory, set `PARALLAX_WEB_OUTPUT` to an absolute path. The build refuses nonempty custom output directories unless they were created by this build; it never recursively removes an existing output directory. Serve the output with a web server that falls back to `index.html` for `/v1` and `/v1/*`; `_redirects` supplies those rules for Cloudflare Pages. Cloudflare Pages should use:

- Build command: `cd page && python3 scripts/build_release.py` (provide `PARALLAX_DEPLOYED_AT` as a build environment variable)
- Build output: `page/build/web`

The build reuses the host’s Ubuntu Sans and Noto Sans Thai fonts and includes their licenses. When Python fontTools and Brotli are installed it emits compact WOFF2; otherwise it serves the original TTFs.

The installer is published at `/install.sh` and its legacy `/assets/install.sh` URL, and the Quest artwork is included in the build. The site uses normal document scrolling and browser history; no Flutter runtime is loaded by the public entry point.

Run the release metadata checks with `python3 -m unittest discover -s tests` from `page/`.

To run browser checks, install `websocket-client`, then run
`PARALLAX_BROWSER_TEST=1 python3 -m unittest discover -s tests -p test_site_browser.py`.
The checks require Chrome and keep temporary files under `.cache/backend-159`.
