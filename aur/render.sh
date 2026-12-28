#!/usr/bin/env bash
# Render the AUR package of one release of an app: PKGBUILD from
# aur/PKGBUILD.in, and .SRCINFO from that PKGBUILD with
# `makepkg --printsrcinfo` (docs/aur.md, and docs/spec.md 4.6).
#
#   render.sh INCOMING_DIR OUT_DIR APP VERSION RELEASE_URL [PKGREL]
#
# INCOMING_DIR holds what the release attached for it: per architecture the
# file <app>-<version>-linux-<arch>.aur.json, which linux-packages.yml
# wrote beside the tarball, and the tarball itself. RELEASE_URL is the
# release's page, https://github.com/<owner>/<repository>/releases/tag/<tag>;
# the package downloads the tarballs from that release. PKGREL is 1 unless
# given.
#
# Before anything is written, the two tarballs are checked against the size
# and the SHA-256 their files give. Those sums are the ones the package
# holds its downloads to, so a sum that does not fit its tarball stops the
# run here.
#
# What an app says about itself is data from outside, and a PKGBUILD is a
# script that runs on the machine of whoever installs the package. Every
# value is held to its form first, and goes into the file inside single
# quotes.
#
#   GITHUB_REPOSITORY    the repository this script runs from, named in the
#                        PKGBUILD's first lines; default Open-Breach/trebuchet
#   TREBUCHET_TARGETS    another targets.json; for the tests
#
# Needs jq, and makepkg with the pacman it looks for; on Debian or Ubuntu
# those are the packages makepkg and pacman-package-manager. makepkg does
# not run as root: where this script does, makepkg is run as nobody.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$here/lib.sh"

if [ "$#" -lt 5 ] || [ "$#" -gt 6 ]; then
  echo "usage: $0 INCOMING_DIR OUT_DIR APP VERSION RELEASE_URL [PKGREL]" >&2
  exit 2
fi
incoming="$1"
out="$2"
app="$3"
version="$4"
url="$5"
pkgrel="${6:-1}"
targets="${TREBUCHET_TARGETS:-$here/../targets.json}"
template="$here/PKGBUILD.in"
publisher="${GITHUB_REPOSITORY:-Open-Breach/trebuchet}"

[[ "$app" =~ ^[a-z0-9][a-z0-9+.-]+$ ]] || die "app '$app' is not a package name"
# One channel, as in the package repositories: releases only.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version '$version' is not X.Y.Z; the AUR package follows releases only"
[[ "$url" =~ ^https://[A-Za-z0-9.-]+/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/tag/[A-Za-z0-9_.+-]+$ ]] \
  || die "the release URL is not https://<host>/<owner>/<repository>/releases/tag/<tag>"
[[ "$pkgrel" =~ ^[1-9][0-9]*$ ]] || die "pkgrel '$pkgrel' is not a number from 1"
[[ "$publisher" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "GITHUB_REPOSITORY '$publisher' is not owner/name"
[ -d "$incoming" ] || die "$incoming does not exist"
[ -f "$template" ] || die "$template is missing"
command -v makepkg > /dev/null || die "makepkg is not installed"
# Where the release's files are downloaded from.
download="${url/\/releases\/tag\///releases/download/}"

# --- the two details files, each held to its form and to its tarball ---------

common=""
declare -A sha256
while read -r arch tararch; do
  name="$(details_name "$app" "$version" "$tararch")"
  file="$incoming/$name"
  archive="$(archive_name "$app" "$version" "$tararch")"
  [ -f "$file" ] || die "no $name: an AUR package needs the details of both architectures"
  jq -e 'type == "object"' "$file" > /dev/null 2>&1 || die "$name is not a JSON object"
  problem="$(jq -r --arg app "$app" --arg version "$version" --arg arch "$arch" --arg archive "$archive" '
    def line: type == "string" and test("^[^\\p{Cc}]+$");
    [ if .schema != 1 then "schema is \(.schema | tojson), and this publisher reads 1"
      elif .app != $app then "it is of the app \(.app | tojson), not of \($app)"
      elif .version != $version then "it is of version \(.version | tojson), not of \($version)"
      elif .arch != $arch then "arch is \(.arch | tojson), not \($arch)"
      elif .archive != $archive then "archive is \(.archive | tojson), not \($archive)"
      elif (.size | type) != "number" or .size != (.size | floor) or .size < 1 then "size is not a number of bytes"
      elif (.sha256 | type) != "string" or (.sha256 | test("^[0-9a-f]{64}$") | not) then "sha256 is not 64 hexadecimal digits"
      elif (.binary | type) != "string" or (.binary | test("^[A-Za-z0-9][A-Za-z0-9+._-]*$") | not) then "binary is not a plain file name"
      elif (.description | line | not) or (.description | length) > 200 then "description is not one line of up to 200 characters"
      elif (.license | type) != "string" or (.license | test("^[A-Za-z0-9][A-Za-z0-9 .+()-]*$") | not) then "license is not an SPDX licence expression"
      elif (.url | type) != "string" or (.url | test("^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~%/+-]*)?$") | not) then "url is not an https:// address"
      elif (.maintainer | line | not) or (.maintainer | test("^[^<>@]+ <[^<>@ ]+@[^<>@ ]+>$") | not) then "maintainer is not Name <address>"
      elif (.depends | type) != "array"
        or (.depends | all(.[]; type == "string" and test("^[a-z0-9@_+][a-z0-9@._+-]*((<|<=|=|>=|>)[0-9A-Za-z][0-9A-Za-z.:+_~-]*)?$")) | not)
        then "depends is not a list of Arch package names"
      else empty end ] | first // empty' "$file")"
  [ -z "$problem" ] || die "$name: $problem"

  [ -f "$incoming/$archive" ] || die "no $archive beside $name"
  size="$(stat -L -c %s "$incoming/$archive")"
  [ "$size" = "$(jq -r '.size' "$file")" ] || die "$archive is $size bytes, and $name says $(jq -r '.size' "$file")"
  sum="$(sha256sum "$incoming/$archive" | cut -d ' ' -f 1)"
  [ "$sum" = "$(jq -r '.sha256' "$file")" ] || die "$archive has the SHA-256 $sum, and $name says $(jq -r '.sha256' "$file")"
  sha256[$arch]="$sum"

  # What the two files say of the app is the same; only the tarball differs.
  about="$(jq -cS 'del(.arch, .archive, .size, .sha256)' "$file")"
  if [ -z "$common" ]; then
    common="$about"
  elif [ "$about" != "$common" ]; then
    die "$name says something else of $app than the file of the other architecture"
  fi
done < <(aur_arches "$targets")

# --- the PKGBUILD ---------------------------------------------------------------

declare -A values=(
  [app]="$app"
  [version]="$version"
  [pkgrel]="$pkgrel"
  [publisher]="$publisher"
  [maintainer]="$(jq -r '.maintainer' <<< "$common")"
  [binary]="$(squote "$(jq -r '.binary' <<< "$common")")"
  [description]="$(squote "$(jq -r '.description' <<< "$common")")"
  [url]="$(squote "$(jq -r '.url' <<< "$common")")"
  [license]="$(squote "$(jq -r '.license' <<< "$common")")"
  [source_x86_64]="$(squote "$download/$(archive_name "$app" "$version" x64)")"
  [source_aarch64]="$(squote "$download/$(archive_name "$app" "$version" arm64)")"
  [sha256_x86_64]="$(squote "${sha256[x86_64]}")"
  [sha256_aarch64]="$(squote "${sha256[aarch64]}")"
)
depends=()
while IFS= read -r dependency; do
  depends+=("$(squote "$dependency")")
done < <(jq -r '.depends[]' <<< "$common")
values[depends]="${depends[*]}"

# One pass over the template: a value is put in and never read again, so
# nothing an app says can stand for a placeholder.
text="$(cat "$template")"
pkgbuild=""
while [[ "$text" =~ @([a-z0-9_]+)@ ]]; do
  key="${BASH_REMATCH[1]}"
  [ -n "${values[$key]+known}" ] || die "PKGBUILD.in has the placeholder @$key@, which nothing fills"
  pkgbuild+="${text%%"${BASH_REMATCH[0]}"*}${values[$key]}"
  text="${text#*"${BASH_REMATCH[0]}"}"
done
pkgbuild+="$text"

mkdir -p "$out"
printf '%s\n' "$pkgbuild" > "$out/PKGBUILD"

# --- .SRCINFO, by makepkg and by nothing else ---------------------------------

# makepkg reads the PKGBUILD the way the AUR's users' makepkg will, in a
# directory of its own with nothing of the caller's environment.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
chmod 755 "$work"
cp "$out/PKGBUILD" "$work/PKGBUILD"
chmod 644 "$work/PKGBUILD"
as=()
if [ "$(id -u)" = 0 ]; then
  # makepkg wants to write where it runs, also when it writes nothing.
  chown 65534:65534 "$work"
  as=(setpriv --reuid=65534 --regid=65534 --clear-groups)
fi
(cd "$work" && "${as[@]}" env -i PATH="$PATH" HOME="$work" LC_ALL=C makepkg --printsrcinfo) > "$work/.SRCINFO" \
  || die "makepkg does not take the rendered PKGBUILD"
grep -qx "pkgbase = $app-bin" "$work/.SRCINFO" || die "makepkg wrote a .SRCINFO that is not of $app-bin"
cp "$work/.SRCINFO" "$out/.SRCINFO"

echo "rendered $app-bin $version-$pkgrel: PKGBUILD and .SRCINFO in $out"
