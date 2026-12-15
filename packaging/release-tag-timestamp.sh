#!/usr/bin/env bash
# Read release metadata from the remote annotated object, not checkout's tag ref.
set -euo pipefail
if [[ "$#" -ne 1 ]]; then
  echo 'Usage: release-tag-timestamp.sh <tag-name>' >&2
  exit 2
fi
tag="$1"
remote_ref="refs/tags/$tag"
local_ref="refs/parallax/ci-release-tag-$$"
git check-ref-format "$remote_ref" >/dev/null || { echo 'Invalid release tag name' >&2; exit 1; }
cleanup() { git update-ref -d "$local_ref" >/dev/null 2>&1 || true; }
trap cleanup EXIT
# A checkout action can create a lightweight local tag for GITHUB_SHA. Fetch
# into an isolated ref so it cannot shadow or overwrite the remote tag object.
git fetch --quiet --no-tags origin "+$remote_ref:$local_ref"
[[ "$(git cat-file -t "$local_ref")" == tag ]] || { echo 'Release tag must be annotated' >&2; exit 1; }
head_commit="$(git rev-parse --verify 'HEAD^{commit}')"
tag_commit="$(git rev-parse --verify "$local_ref^{commit}")"
[[ "$tag_commit" == "$head_commit" ]] || { echo 'Remote release tag does not point to the checked-out commit' >&2; exit 1; }
epoch="$(git for-each-ref --format='%(taggerdate:unix)' "$local_ref")"
[[ "$epoch" =~ ^[0-9]+$ ]] || { echo 'Release tag has no valid tagger timestamp' >&2; exit 1; }
python3 - "$epoch" <<'PY'
import datetime
import sys
zone = datetime.timezone(datetime.timedelta(hours=7))
print(datetime.datetime.fromtimestamp(int(sys.argv[1]), zone).isoformat(timespec='seconds'))
PY
