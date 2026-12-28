#!/usr/bin/env bash
# Write, beside the tarball, what an AUR package of it has to know
# (docs/aur.md): <app>-<version>-linux-<arch>.aur.json, with the Arch names
# of the app's dependencies from the call, the description and the licence
# the build knows, and the name, the size and the SHA-256 of the tarball
# this very job made. Runs after tarball.sh, in the one job per architecture
# whose build is also the tarball, and only for a call whose runtime-deps
# has an `arch` entry.
#
# The file is a release file like the tarball: uploaded, attested and
# attached with it. The publisher reads the two of a release, one per
# architecture, and makes <app>-bin of them. Nothing here knows the AUR.
#
#   TREBUCHET_APP, TREBUCHET_BINARY
#   TREBUCHET_VERSION         as in the tag, 1.2.3
#   TREBUCHET_ARCH            x86_64 or aarch64
#   TREBUCHET_TARARCH         x64 or arm64
#   TREBUCHET_DIST            the folder the tarball is in
#   TREBUCHET_ARCH_DEPS       the `arch` entry of runtime-deps, a JSON list
#   TREBUCHET_BUILD           cargo or prebuilt
#   TREBUCHET_CARGO_PACKAGE   cargo: the crate whose metadata names the
#                             description, the licence, the home page and
#                             the maintainer (default: app)
#   TREBUCHET_DESCRIPTION, TREBUCHET_MAINTAINER
#                             prebuilt: the call's description, and its
#                             maintainer as Name <address>
#
# A prebuilt folder comes without a crate. Its description and maintainer
# are the call's, its home page is the repository it is built in, and its
# licence is Apache-2.0: the workflow knows none for it, and that is the
# one decided for every prebuilt folder (docs/spec.md 4.6).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$here/lib.sh"

app="${TREBUCHET_APP:?}"
binary="${TREBUCHET_BINARY:?}"
version="${TREBUCHET_VERSION:?}"
arch="${TREBUCHET_ARCH:?}"
tararch="${TREBUCHET_TARARCH:?}"
depends="${TREBUCHET_ARCH_DEPS:?}"
dist="$(cd "${TREBUCHET_DIST:?}" && pwd)"

jq -e 'type == "array" and all(.[]; type == "string")' <<< "$depends" > /dev/null 2>&1 \
  || die "the arch entry of runtime-deps is not a list of package names"

archive="$app-$version-linux-$tararch.tar.gz"
[ -f "$dist/$archive" ] || die "no $archive in $dist: the details describe the tarball of this job"

case "${TREBUCHET_BUILD:-cargo}" in
  cargo)
    # The description is the one line the rpm carries as its summary; the
    # licence, the home page and the maintainer are the main package's, as
    # for the plugin packages.
    crate="${TREBUCHET_CARGO_PACKAGE:-$app}"
    package="$(cargo metadata --no-deps --format-version 1 \
      | jq -c --arg name "$crate" '.packages[] | select(.name == $name)')"
    [ -n "$package" ] || die "no crate named $crate in this Cargo workspace; set cargo-package"
    description="$(jq -r '.metadata["generate-rpm"].summary // .description // ""' <<< "$package")"
    license="$(jq -r '.license // ""' <<< "$package")"
    homepage="$(jq -r '.homepage // .repository // ""' <<< "$package")"
    maintainer="$(jq -r '.metadata.deb.maintainer // .authors[0] // ""' <<< "$package")"
    source="the crate"
    ;;
  prebuilt)
    description="${TREBUCHET_DESCRIPTION:-}"
    license="Apache-2.0"
    homepage=""
    maintainer="${TREBUCHET_MAINTAINER:-}"
    source="the call"
    ;;
  *) die "unknown build mode ${TREBUCHET_BUILD:-}" ;;
esac
# Without a home page of its own, the app lives where it is built.
if [ -z "$homepage" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  homepage="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY"
fi
[ -n "$description" ] || die "no description for the AUR package: $source has none"
[ -n "$license" ] || die "no licence for the AUR package: $source names none"
[ -n "$homepage" ] || die "no home page for the AUR package: $source names none, and GITHUB_REPOSITORY is not set"
[ -n "$maintainer" ] || die "no maintainer for the AUR package: $source names none"

out="$dist/$app-$version-linux-$tararch.aur.json"
jq -n \
  --arg app "$app" --arg version "$version" --arg binary "$binary" \
  --arg description "$description" --arg license "$license" --arg url "$homepage" --arg maintainer "$maintainer" \
  --argjson depends "$depends" \
  --arg arch "$arch" --arg archive "$archive" \
  --argjson size "$(stat -L -c %s "$dist/$archive")" \
  --arg sha256 "$(sha256sum "$dist/$archive" | cut -d ' ' -f 1)" '
  {
    schema: 1, app: $app, version: $version, binary: $binary,
    description: $description, license: $license, url: $url, maintainer: $maintainer,
    depends: $depends,
    arch: $arch, archive: $archive, size: $size, sha256: $sha256
  }' > "$out"
echo "AUR details: $(basename "$out")"
