# Shared by render.sh and push.sh; sourced, not run.
# shellcheck shell=bash

die() {
  echo "::error::$*"
  exit 1
}

# The two architectures PKGBUILD.in is written for, each with the name its
# tarball carries: the ones of targets.json, which the builds follow.
aur_arches() {
  local targets="$1" arches
  arches="$(jq -r '.arches | map("\(.id) \(.tarball)") | .[]' "$targets")"
  [ "$arches" = $'x86_64 x64\naarch64 arm64' ] \
    || die "targets.json names other architectures than x86_64 and aarch64, which is what aur/PKGBUILD.in is written for"
  echo "$arches"
}

# The details file of one architecture, and its tarball, by their names on
# the release (docs/aur.md).
details_name() { echo "$1-$2-linux-$3.aur.json"; }
archive_name() { echo "$1-$2-linux-$3.tar.gz"; }

# A value inside single quotes, as a PKGBUILD is read by bash.
squote() {
  local value="$1" quote="'" escaped="'\\''"
  printf "'%s'" "${value//$quote/$escaped}"
}
