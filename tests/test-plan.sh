#!/usr/bin/env bash
# What plan.sh of linux-packages.yml makes of a call's plugins
# (docs/linux-packages.md, *Plugins as packages*): the list for the build,
# the ids and the app-min of each for the smoke test, and the calls it
# refuses before anything is built.
#
# Needs jq.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$here/lib.sh"

# plan VERSION PLUGINS: the outputs of a call with these plugins.
plan() {
  env -u GITHUB_OUTPUT TREBUCHET_APP=demo TREBUCHET_VERSION="$1" TREBUCHET_PLUGINS="$2" \
    TREBUCHET_PLUGINS_DIR=/usr/lib/demo/plugins TREBUCHET_RUNNER_X64=x64 TREBUCHET_RUNNER_ARM64=arm64 \
    "$repo_root/.github/scripts/linux-packages/plan.sh" 2>&1
}
refused() {
  local expected="$1" out
  if out="$(plan "$2" "$3")"; then fail "expected to fail: $expected"; fi
  grep -qF "$expected" <<< "$out" || fail "expected '$expected' in: $out"
}

pinned='{"id": "alpha", "summary": "x", "files": "alpha"}'
ranged() { echo "{\"id\": \"beta\", \"summary\": \"x\", \"files\": \"beta\", \"app-min\": $1}"; }

out="$(plan 1.10.0 "[$pinned, $(ranged '"1.9.0"')]")" || fail "a good call is refused: $out"
grep -qx "plugin-ids=alpha beta" <<< "$out" || fail "unexpected ids: $out"
grep -qx "plugin-app-mins=- 1.9.0" <<< "$out" || fail "unexpected app-mins: $out"
[ "$(sed -n 's/^plugins=//p' <<< "$out" | jq -r '.[1]["app-min"]')" = 1.9.0 ] || fail "the list lost the app-min: $out"

# The release itself, and a pre-release of it, may be the first one.
plan 1.10.0 "[$(ranged '"1.10.0"')]" > /dev/null || fail "the call's own version is refused"
plan 1.10.0-rc1 "[$(ranged '"1.10.0"')]" > /dev/null || fail "the release of a pre-release is refused"

refused "app-min 1.10.0 is above the version of this call, 1.9.0" 1.9.0 "[$(ranged '"1.10.0"')]"
for wrong in '"1.9"' '"1.9.0-rc1"' '">= 1.9.0"' '1' 'null' '"1.9.0\n"'; do
  refused "app-min is the X.Y.Z of a release" 1.10.0 "[$(ranged "$wrong")]"
done
refused "unknown key(s) app_min" 1.10.0 '[{"id": "beta", "summary": "x", "files": "beta", "app_min": "1.9.0"}]'

# A call without plugins has neither.
out="$(env -u GITHUB_OUTPUT TREBUCHET_APP=demo TREBUCHET_VERSION=1.0.0 TREBUCHET_RUNNER_X64=x64 TREBUCHET_RUNNER_ARM64=arm64 \
  "$repo_root/.github/scripts/linux-packages/plan.sh")"
grep -qx "plugin-app-mins=" <<< "$out" || fail "a call without plugins has app-mins: $out"

echo "plan: ok"
