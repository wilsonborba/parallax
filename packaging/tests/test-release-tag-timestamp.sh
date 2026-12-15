#!/usr/bin/env bash
# Exercise checkout's synthetic local tag against the real remote tag object.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/parallax-tag-test.XXXXXXXX")"
cleanup() { rm -rf -- "$tmp"; }
trap cleanup EXIT

git init -q --bare "$tmp/remote.git"
git --git-dir="$tmp/remote.git" symbolic-ref HEAD refs/heads/main
git init -q "$tmp/source"
git -C "$tmp/source" checkout -q -b main
git -C "$tmp/source" config user.name 'Release Test'
git -C "$tmp/source" config user.email 'release-test@example.invalid'
printf 'fixture\n' > "$tmp/source/fixture.txt"
git -C "$tmp/source" add fixture.txt
git -C "$tmp/source" commit -q -m 'fixture'
GIT_COMMITTER_DATE='2026-12-15T16:16:56+07:00' git -C "$tmp/source" tag -a v1.2.3 -m 'annotated release'
git -C "$tmp/source" tag v1.2.4
git -C "$tmp/source" remote add origin "$tmp/remote.git"
git -C "$tmp/source" push -q origin main refs/tags/v1.2.3 refs/tags/v1.2.4
git clone -q --no-tags --branch main "$tmp/remote.git" "$tmp/checkout"

cd "$tmp/checkout"
# Model actions/checkout's local lightweight ref; it must not be overwritten.
# Some Git versions retain local-clone tags even with --no-tags.
git update-ref -d refs/tags/v1.2.3
git tag v1.2.3 HEAD
[[ "$(git cat-file -t refs/tags/v1.2.3)" == commit ]]
[[ -z "$(git for-each-ref --format='%(taggerdate:unix)' refs/tags/v1.2.3)" ]]
[[ "$(bash "$root/packaging/release-tag-timestamp.sh" v1.2.3)" == '2026-12-15T16:16:56+07:00' ]]
[[ "$(git cat-file -t refs/tags/v1.2.3)" == commit ]]
[[ -z "$(git for-each-ref --format='%(refname)' refs/parallax/)" ]]

# A conventional local annotated tag must continue to work.
git tag -d v1.2.3 >/dev/null
git fetch -q origin refs/tags/v1.2.3:refs/tags/v1.2.3
[[ "$(git cat-file -t refs/tags/v1.2.3)" == tag ]]
[[ "$(bash "$root/packaging/release-tag-timestamp.sh" v1.2.3)" == '2026-12-15T16:16:56+07:00' ]]

# Lightweight remote tags and tags moved away from HEAD must fail closed.
if bash "$root/packaging/release-tag-timestamp.sh" v1.2.4 >"$tmp/lightweight.log" 2>&1; then
  echo 'A lightweight remote release tag was accepted' >&2; exit 1
fi
grep -Fq 'Release tag must be annotated' "$tmp/lightweight.log"
git -c user.name='Release Test' -c user.email='release-test@example.invalid' commit -q --allow-empty -m 'different HEAD'
if bash "$root/packaging/release-tag-timestamp.sh" v1.2.3 >"$tmp/moved.log" 2>&1; then
  echo 'A tag pointing to a different commit was accepted' >&2; exit 1
fi
grep -Fq 'does not point to the checked-out commit' "$tmp/moved.log"
if bash "$root/packaging/release-tag-timestamp.sh" 'bad tag name' >"$tmp/invalid.log" 2>&1; then
  echo 'An invalid tag name was accepted' >&2; exit 1
fi
if bash "$root/packaging/release-tag-timestamp.sh" v9.9.9 >"$tmp/missing.log" 2>&1; then
  echo 'A missing remote release tag was accepted' >&2; exit 1
fi
[[ -z "$(git for-each-ref --format='%(refname)' refs/parallax/)" ]]
echo 'Annotated release timestamp discovery passed.'
