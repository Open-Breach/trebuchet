#!/usr/bin/env bash
# A stand-in for gh in the tests of the publisher's fetch scripts: it
# answers `gh release view` and `gh release download` from a folder, the
# one FAKE_RELEASE names, with the names of the release's files and the
# files a pattern matches. A test puts it on the PATH under the name gh.
set -euo pipefail
[ "$1" = release ] || exit 64
action="$2"
shift 3
dir="" patterns=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) dir="$2" && shift ;;
    --pattern) patterns+=("$2") && shift ;;
    --repo | --json | --jq) shift ;;
  esac
  shift
done
case "$action" in
  view) ls "$FAKE_RELEASE" ;;
  download)
    found=""
    for file in "$FAKE_RELEASE"/*; do
      for pattern in "${patterns[@]}"; do
        # shellcheck disable=SC2053  # a pattern, as gh takes it
        if [[ "$(basename "$file")" == $pattern ]]; then
          cp "$file" "$dir/"
          found=1
        fi
      done
    done
    [ -n "$found" ] || { echo "no assets match the file pattern" >&2; exit 1; }
    ;;
  *) exit 64 ;;
esac
