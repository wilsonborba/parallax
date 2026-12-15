#!/usr/bin/env bash
# The Finder binary must preserve a HOME containing spaces and forward arguments.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/parallax-launcher-test.XXXXXXXX")"
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/home with spaces/.local/bin"
cat > "$fixture/home with spaces/.local/bin/parallax" <<'MOCK'
#!/bin/sh
printf 'argument=<%s>\n' "$@"
MOCK
chmod +x "$fixture/home with spaces/.local/bin/parallax"
"${CC:-cc}" -Wall -Wextra -Werror -o "$fixture/launcher" "$root/packaging/macos-app-launcher.c"
HOME="$fixture/home with spaces" "$fixture/launcher" --help > "$fixture/actual"
printf 'argument=<ui>\nargument=<--help>\n' > "$fixture/expected"
cmp "$fixture/actual" "$fixture/expected"
if env -u HOME "$fixture/launcher" >"$fixture/no-home.log" 2>&1; then
  echo 'Finder launcher unexpectedly succeeded without HOME' >&2; exit 1
fi
grep -F 'cannot determine the home directory' "$fixture/no-home.log"
echo 'Finder launcher argument and HOME checks passed.'
