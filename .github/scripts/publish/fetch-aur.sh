#!/usr/bin/env bash
# Download what a release attaches for its AUR package: per architecture
# the file <app>-<version>-linux-<arch>.aur.json, which linux-packages.yml
# wrote beside the tarball, and the tarball itself (docs/aur.md).
#
#   fetch-aur.sh DIR
#
#   PUBLISH_REPOSITORY         owner/name of the app's repository
#   PUBLISH_TAG                the release's tag
#   PUBLISH_APP                the package name
#   PUBLISH_PACKAGE_VERSION    the version
#   GH_TOKEN                   a token that may read the release
#
# Writes `package` to $GITHUB_OUTPUT, or to standard output when that is
# not set: true where the release carries the files, false where it carries
# none of them. An app says that it wants an AUR package by the `arch` entry
# of its runtime-deps, and a release built without the entry has no such
# file: DIR is then left empty, and the run has nothing to do for the AUR.
#
# Whether a tarball is the one its file describes is aur/render.sh's to
# check; this script only brings the files.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
targets="${TREBUCHET_TARGETS:-$here/../../../targets.json}"

die() {
  echo "::error::$*"
  exit 1
}

dir="${1:?usage: fetch-aur.sh DIR}"
repository="${PUBLISH_REPOSITORY:?}"
tag="${PUBLISH_TAG:?}"
app="${PUBLISH_APP:?}"
version="${PUBLISH_PACKAGE_VERSION:?}"
out="${GITHUB_OUTPUT:-/dev/stdout}"

mkdir -p "$dir"
[ -z "$(ls -A "$dir")" ] || die "$dir is not empty"

# The names of the release's files, asked first: a release that has no
# details file is told apart from a release that could not be read.
assets="$(gh release view "$tag" --repo "$repository" --json assets --jq '.assets[].name')" \
  || die "the release $tag of $repository could not be read"

details=()
missing=()
archives=()
while IFS= read -r tararch; do
  name="$app-$version-linux-$tararch.aur.json"
  if grep -qxF "$name" <<< "$assets"; then
    details+=("$name")
    archive="$app-$version-linux-$tararch.tar.gz"
    grep -qxF "$archive" <<< "$assets" || die "the release $tag of $repository has $name and no $archive"
    archives+=("$archive")
  else
    missing+=("$name")
  fi
done < <(jq -r '.arches[].tarball' "$targets")

if [ "${#details[@]}" -eq 0 ]; then
  echo "package=false" >> "$out"
  echo "the release $tag of $repository has no $app-$version-linux-<arch>.aur.json: $app has not asked for an AUR package"
  exit 0
fi
[ "${#missing[@]}" -eq 0 ] || die "the release $tag of $repository has ${details[*]} and not ${missing[*]}: an AUR package needs both architectures"

# A name is made here from the app and the version, which request.sh held
# to their forms; it is no pattern.
patterns=()
for name in "${details[@]}" "${archives[@]}"; do patterns+=(--pattern "$name"); done
gh release download "$tag" --repo "$repository" --dir "$dir" "${patterns[@]}" \
  || die "the AUR files of the release $tag of $repository could not be downloaded"
for name in "${details[@]}" "${archives[@]}"; do
  [ -f "$dir/$name" ] || die "$name of the release $tag of $repository did not arrive"
done

echo "package=true" >> "$out"
echo "fetched ${details[*]} and ${archives[*]}"
