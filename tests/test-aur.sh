#!/usr/bin/env bash
# The AUR package, from an app's call to the push (docs/aur.md), with the
# app under tests/fixture-app and without a secret:
#
#   - plan.sh takes the `arch` entry of runtime-deps and refuses what is no
#     Arch package name;
#   - the fixture is built, and the scripts of linux-packages.yml make its
#     tarballs and the details files beside them, from the crate for a
#     cargo build and from the call for a prebuilt folder;
#   - the publisher's fetch script takes them from a release, through a
#     stand-in for gh that answers from a folder;
#   - aur/render.sh renders PKGBUILD and .SRCINFO, stops at a tarball that
#     is not what its sum says, and refuses details that are not in form;
#   - in a clean Arch container the PKGBUILD passes namcap, makepkg builds
#     the package, pacman installs it, the fixture's smoke test runs, and
#     pacman removes it with nothing left behind;
#   - aur/push.sh pushes to a bare git repository that stands in for the
#     AUR: the first push creates the package, a second one changes nothing,
#     a changed package raises pkgrel, and a wrong sum pushes nothing.
#
# For aarch64: the arm64 tarball here holds the same x86-64 build as the
# x64 one, under the arm64 name. That tests everything that reads names and
# sums: the details, the rendering, the two sums, the .SRCINFO, and a
# package built for aarch64 with the same files in it. It is not installed
# and nothing of it runs: Arch has no official image for arm64. The real
# arm64 build is made and run by linux-packages.yml on arm64 runners, for
# every target; on Arch itself an arm64 package is first installed by a
# person.
#
# The push to the AUR itself, over SSH with the account's key, is not
# tested: it needs the real thing.
#
# Needs cargo, jq, git, ssh-keygen, makepkg with pacman (on Debian or
# Ubuntu the packages makepkg and pacman-package-manager), docker, the
# network, and an x86-64 machine: the official Arch image is x86-64 only.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$here/lib.sh"
require_docker
for tool in cargo jq git ssh-keygen makepkg; do
  command -v "$tool" > /dev/null || fail "$tool is not installed; see the top of this file"
done
[ "$(uname -m)" = x86_64 ] || fail "this test builds and installs in the official Arch image, which is x86-64 only"

packages="$repo_root/.github/scripts/linux-packages"
publish="$repo_root/.github/scripts/publish"
aur="$repo_root/aur"
fixture="$repo_root/tests/fixture-app"
arch_image="archlinux:latest"

app=trebuchet-fixture
version=1.2.3
release_url="https://github.com/Open-Breach/trebuchet-fixture/releases/tag/v$version"
arch_deps='["glibc","libgcc","hicolor-icon-theme"]'

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# --- the call: the arch entry of runtime-deps -----------------------------------

plan() {
  env -u GITHUB_OUTPUT TREBUCHET_APP="$app" TREBUCHET_VERSION="$version" \
    TREBUCHET_RUNNER_X64=x64-runner TREBUCHET_RUNNER_ARM64=arm64-runner \
    TREBUCHET_RUNTIME_DEPS="$1" TREBUCHET_BUILD="${2:-cargo}" TREBUCHET_ARTIFACT="${3:-}" \
    TREBUCHET_DESCRIPTION="${4:-}" TREBUCHET_PLUGINS="${5:-}" TREBUCHET_PLUGINS_DIR="${6:-}" \
    TREBUCHET_BUILD_DEPS="${7:-}" TREBUCHET_MAINTAINER="${8:-}" "$packages/plan.sh"
}
out="$(plan '{"debian": ["bash (>= 4)"], "arch": ["glibc", "gtk4>=4.14", "hicolor-icon-theme"]}')"
grep -qxF 'arch-deps=["glibc","gtk4>=4.14","hicolor-icon-theme"]' <<< "$out" || fail "plan.sh: the arch entry is not handed on: $out"
grep -qF "an AUR package is asked for" <<< "$out" || fail "plan.sh does not say that an AUR package is asked for"
# No build job gets an Arch name among its dependencies.
[ "$(sed -n 's/^matrix=//p' <<< "$out" | jq -r '[.[].runtime_deps | fromjson[]] | unique | join(",")')" = "bash (>= 4)" ] \
  || fail "plan.sh: the matrix's dependencies are not the distros' own"
# An app without the entry has not asked, and an app without dependencies
# asks with an empty list.
grep -qx 'arch-deps=' <<< "$(plan '{"debian": ["bash"]}')" || fail "plan.sh: arch-deps without an arch entry"
grep -qx 'arch-deps=\[\]' <<< "$(plan '{"arch": []}')" || fail "plan.sh: an empty arch entry is an entry"
assert_fails plan '{"arch": ["glibc; rm -rf /"]}'
assert_fails plan '{"arch": ["Glibc"]}'
assert_fails plan '{"arch": ["glibc (>= 2.38)"]}'
assert_fails plan '{"arch": ["glibc", "glibc"]}'
assert_fails plan '{"arch": "glibc"}'
assert_fails plan '{"archlinux": ["glibc"]}'
# A prebuilt folder has no crate to name the maintainer of its AUR package:
# the call names one, with an address.
grep -qxF 'arch-deps=["glibc"]' <<< "$(plan '{"arch": ["glibc"]}' prebuilt folder "A description" "" "" "" "Someone <someone@example.org>")" \
  || fail "plan.sh: a prebuilt folder with an arch entry and a maintainer"
assert_fails plan '{"arch": ["glibc"]}' prebuilt folder "A description"
assert_fails plan '{"arch": ["glibc"]}' prebuilt folder "A description" "" "" "" "Someone"
assert_fails plan '{"arch": ["glibc"]}' prebuilt folder "A description" "" "" "" "Someone <no address>"
# Not as a build dependency, not for a plugin.
assert_fails plan '{}' cargo "" "" "" "" '{"arch": ["gcc"]}'
assert_fails plan '{}' cargo "" "" \
  '[{"id": "hello", "summary": "A plugin", "files": "plugins/hello", "runtime-deps": {"arch": ["glibc"]}}]' /usr/lib/x/plugins
echo "-- plan.sh takes the arch entry of runtime-deps and refuses what is no Arch package name"

# --- the fixture's tarballs and their details -------------------------------------

# The fixture as its build command builds it, for a target named arch. The
# build writes into the fixture's own target folder, which git ignores.
mkdir -p "$work/notice" "$work/build-dist" "$work/build-aside"
echo "made once by the test" > "$work/notice/NOTICE.txt"
(
  cd "$fixture"
  TREBUCHET_TARGET=arch TREBUCHET_ARCH=x86_64 TREBUCHET_VERSION="$version" TREBUCHET_TARBALL=false \
    TREBUCHET_DIST="$work/build-dist" TREBUCHET_SMOKE_FILES="$work/build-aside" \
    ./bundle.sh "$work/notice/NOTICE.txt" > "$work/build.log" 2>&1
) || {
  cat "$work/build.log"
  fail "the fixture does not build"
}

# release DIR VERSION [DEPENDS]: what a release of the fixture carries for
# the AUR, made by the scripts linux-packages.yml runs in the two jobs
# whose build is also the tarball.
release() {
  local dir="$1" release_version="$2" depends="${3:-$arch_deps}" arch tararch
  mkdir -p "$dir"
  while read -r arch tararch; do
    (
      cd "$fixture"
      export TREBUCHET_APP="$app" TREBUCHET_BINARY="$app" TREBUCHET_VERSION="$release_version" TREBUCHET_DIST="$dir" \
        TREBUCHET_ARCH="$arch" TREBUCHET_TARARCH="$tararch"
      TREBUCHET_BUNDLE_DIR=target/release/bundle TREBUCHET_DESKTOP_FILE=packaging/trebuchet-fixture.desktop \
        TREBUCHET_ICON=packaging/icons/hicolor "$packages/tarball.sh" > /dev/null
      TREBUCHET_ARCH_DEPS="$depends" "$packages/aur.sh" > /dev/null
    )
  done < <(jq -r '.arches[] | "\(.id) \(.tarball)"' "$targets")
}
release "$work/release" "$version"
for tararch in x64 arm64; do
  details="$work/release/$app-$version-linux-$tararch.aur.json"
  assert_file "$details"
  assert_file "$work/release/$app-$version-linux-$tararch.tar.gz"
done
details="$work/release/$app-$version-linux-x64.aur.json"
# The description, the licence, the home page and the maintainer are the
# crate's, as Cargo.toml has them.
expected="$(jq -cn --arg app "$app" --arg version "$version" --argjson depends "$arch_deps" \
  --argjson size "$(stat -c %s "$work/release/$app-$version-linux-x64.tar.gz")" \
  --arg sha256 "$(sha256sum "$work/release/$app-$version-linux-x64.tar.gz" | cut -d ' ' -f 1)" '
  {
    schema: 1, app: $app, version: $version, binary: $app,
    description: "Trebuchet test fixture", license: "Apache-2.0",
    url: "https://github.com/Open-Breach/trebuchet", maintainer: "Trebuchet tests <noreply@openbreach.dev>",
    depends: $depends, arch: "x86_64", archive: "\($app)-\($version)-linux-x64.tar.gz", size: $size, sha256: $sha256
  }')"
[ "$(jq -c . "$details")" = "$expected" ] || fail "the details of the x64 tarball are $(jq -c . "$details"), expected $expected"
[ "$(jq -r '.arch' "$work/release/$app-$version-linux-arm64.aur.json")" = aarch64 ] || fail "the details of the arm64 tarball do not say aarch64"
tar -tzf "$work/release/$app-$version-linux-x64.tar.gz" > "$work/tarball.list"
grep -qx "$app-$version-linux-x64/LICENSE" "$work/tarball.list" || fail "the tarball has no LICENSE at its top"
# A prebuilt folder comes without a crate: the description and the
# maintainer are the call's, the home page is the repository it is built
# in, and the licence is Apache-2.0, as decided for every prebuilt folder.
mkdir "$work/prebuilt"
cp "$work/release/$app-$version-linux-x64.tar.gz" "$work/prebuilt/"
(
  cd "$work/prebuilt" # no Cargo.toml here, and none is asked for
  TREBUCHET_BUILD=prebuilt TREBUCHET_APP="$app" TREBUCHET_BINARY="$app" TREBUCHET_VERSION="$version" \
    TREBUCHET_ARCH=x86_64 TREBUCHET_TARARCH=x64 TREBUCHET_DIST="$work/prebuilt" TREBUCHET_ARCH_DEPS='[]' \
    TREBUCHET_DESCRIPTION="A prebuilt folder" TREBUCHET_MAINTAINER="Someone <someone@example.org>" \
    GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=Open-Breach/prebuilt-fixture "$packages/aur.sh" > /dev/null
)
[ "$(jq -c '[.description, .license, .url, .maintainer, .depends]' "$work/prebuilt/$app-$version-linux-x64.aur.json")" \
  = '["A prebuilt folder","Apache-2.0","https://github.com/Open-Breach/prebuilt-fixture","Someone <someone@example.org>",[]]' ] \
  || fail "the details of a prebuilt folder are $(jq -c . "$work/prebuilt/$app-$version-linux-x64.aur.json")"
echo "-- linux-packages.yml's scripts make the tarballs and the details beside them"

# --- the publisher fetches them from a release ------------------------------------

mkdir -p "$work/bin"
cp "$repo_root/tests/fixture/gh.sh" "$work/bin/gh"
chmod +x "$work/bin/gh"
fetch_aur() {
  PATH="$work/bin:$PATH" FAKE_RELEASE="$1" GH_TOKEN=none PUBLISH_REPOSITORY=Open-Breach/trebuchet-fixture \
    PUBLISH_TAG="v$version" PUBLISH_APP="$app" PUBLISH_PACKAGE_VERSION="$version" \
    env -u GITHUB_OUTPUT "$publish/fetch-aur.sh" "$2"
}
# Beside them, what else a release carries: packages, another version's
# files, another app's.
cp -R "$work/release" "$work/github"
"$repo_root/tests/fixture/build.sh" "$work/github" "$version" > /dev/null
echo '{}' > "$work/github/plugins-linux-x64.json"
echo '{}' > "$work/github/$app-9.9.9-linux-x64.aur.json"
echo '{}' > "$work/github/another-$app-$version-linux-x64.aur.json"
out="$(fetch_aur "$work/github" "$work/incoming")"
grep -qx "package=true" <<< "$out" || fail "fetch-aur.sh: $out"
[ "$(find "$work/incoming" -type f -printf '%f\n' | sort)" = "$(find "$work/release" -type f -printf '%f\n' | sort)" ] \
  || fail "fetch-aur.sh fetched: $(ls "$work/incoming")"
# A release built without the arch entry: nothing to do, and nothing fetched.
mkdir "$work/github-none"
"$repo_root/tests/fixture/build.sh" "$work/github-none" "$version" > /dev/null
cp "$work/release"/*.tar.gz "$work/github-none/"
out="$(fetch_aur "$work/github-none" "$work/incoming-none")"
grep -qx "package=false" <<< "$out" || fail "fetch-aur.sh on a release without details: $out"
[ -z "$(ls -A "$work/incoming-none")" ] || fail "fetch-aur.sh fetched something from a release without details"
# One architecture's details without the other's, and details without
# their tarball.
cp -R "$work/release" "$work/github-half"
rm "$work/github-half/$app-$version-linux-arm64.aur.json"
assert_fails fetch_aur "$work/github-half" "$work/incoming-half"
cp -R "$work/release" "$work/github-bare"
rm "$work/github-bare/$app-$version-linux-arm64.tar.gz"
assert_fails fetch_aur "$work/github-bare" "$work/incoming-bare"
echo "-- fetch-aur.sh takes the details and their tarballs, and nothing from a release without them"

# --- rendering ------------------------------------------------------------------

render() {
  GITHUB_REPOSITORY=Open-Breach/trebuchet "$aur/render.sh" "$@"
}
render "$work/incoming" "$work/package" "$app" "$version" "$release_url" > /dev/null
pkgbuild="$work/package/PKGBUILD"
srcinfo="$work/package/.SRCINFO"
assert_file "$pkgbuild"
assert_file "$srcinfo"
[ "$(find "$work/package" -mindepth 1 | wc -l)" = 2 ] || fail "render.sh wrote more than PKGBUILD and .SRCINFO: $(ls -A "$work/package")"
bash -n "$pkgbuild" || fail "the PKGBUILD is not a script bash reads"
sum_x64="$(sha256sum "$work/incoming/$app-$version-linux-x64.tar.gz" | cut -d ' ' -f 1)"
sum_arm64="$(sha256sum "$work/incoming/$app-$version-linux-arm64.tar.gz" | cut -d ' ' -f 1)"
download="https://github.com/Open-Breach/trebuchet-fixture/releases/download/v$version"
for line in \
  "# Maintainer: Trebuchet tests <noreply@openbreach.dev>" \
  "pkgname=$app-bin" "pkgver=$version" "pkgrel=1" "pkgdesc='Trebuchet test fixture'" \
  "arch=('x86_64' 'aarch64')" "url='https://github.com/Open-Breach/trebuchet'" "license=('Apache-2.0')" \
  "depends=('glibc' 'libgcc' 'hicolor-icon-theme')" \
  "source_x86_64=('$download/$app-$version-linux-x64.tar.gz')" \
  "source_aarch64=('$download/$app-$version-linux-arm64.tar.gz')" \
  "sha256sums_x86_64=('$sum_x64')" "sha256sums_aarch64=('$sum_arm64')"; do
  grep -qxF -- "$line" "$pkgbuild" || fail "the PKGBUILD has no line: $line"
done
for line in \
  "pkgbase = $app-bin" "pkgname = $app-bin" "	pkgver = $version" "	pkgrel = 1" "	pkgdesc = Trebuchet test fixture" \
  "	arch = x86_64" "	arch = aarch64" "	license = Apache-2.0" "	depends = glibc" "	depends = hicolor-icon-theme" \
  "	provides = $app=$version" "	conflicts = $app" \
  "	source_x86_64 = $download/$app-$version-linux-x64.tar.gz" "	sha256sums_x86_64 = $sum_x64" \
  "	source_aarch64 = $download/$app-$version-linux-arm64.tar.gz" "	sha256sums_aarch64 = $sum_arm64"; do
  grep -qxF -- "$line" "$srcinfo" || fail ".SRCINFO has no line: $line"
done
# Rendered twice, the files are the same: nothing in them says when.
render "$work/incoming" "$work/package-again" "$app" "$version" "$release_url" > /dev/null
diff -r "$work/package" "$work/package-again" > /dev/null || fail "two renderings of one release differ"
render "$work/incoming" "$work/package-3" "$app" "$version" "$release_url" 3 > /dev/null
grep -qx "pkgrel=3" "$work/package-3/PKGBUILD" || fail "render.sh does not take a pkgrel"
grep -qxF "	pkgrel = 3" "$work/package-3/.SRCINFO" || fail "the .SRCINFO does not follow the pkgrel"
echo "-- render.sh writes the PKGBUILD, and makepkg the .SRCINFO"

# A tarball that is not what its sum says: one byte more, and one byte
# changed at the same size. Nothing is written.
incoming_with() {
  rm -rf "$work/changed"
  cp -R "$work/incoming" "$work/changed"
}
refused() {
  local expected="$1" out
  if out="$(render "$work/changed" "$work/refused" "$app" "$version" "$release_url" 2>&1)"; then
    fail "render.sh took $2"
  fi
  grep -qF -- "$expected" <<< "$out" || fail "$2: expected '$expected' in: $out"
  assert_no_file "$work/refused"
}
incoming_with
echo "one more line" >> "$work/changed/$app-$version-linux-arm64.tar.gz"
refused "bytes, and $app-$version-linux-arm64.aur.json says" "a tarball of another size"
incoming_with
printf 'X' | dd of="$work/changed/$app-$version-linux-x64.tar.gz" bs=1 seek=100 conv=notrunc 2> /dev/null
refused "has the SHA-256" "a tarball with one byte changed"
incoming_with
rm "$work/changed/$app-$version-linux-arm64.tar.gz"
refused "no $app-$version-linux-arm64.tar.gz" "details without their tarball"
incoming_with
rm "$work/changed/$app-$version-linux-arm64.aur.json"
refused "needs the details of both architectures" "one architecture alone"
echo "-- a tarball that is not what its sum says stops the rendering"

# What an app says of itself is data: details that are not in form are
# refused, whichever field it is.
# change JQ_FILTER: the same change to both files, which have to agree.
change() {
  local file
  incoming_with
  for file in "$work/changed"/*.aur.json; do
    jq "$1" "$file" > "$work/details.new"
    mv "$work/details.new" "$file"
  done
}
while IFS=$'\t' read -r filter expected; do
  change "$filter"
  refused "$expected" "details with $filter"
done << 'EOF'
.schema = 2	schema is 2
.app = "another"	it is of the app
.version = "9.9.9"	it is of version
.binary = "../bin/sh"	binary is not a plain file name
.description = "two\nlines"	description is not one line
.description = ""	description is not one line
.license = "MIT'); id; ('"	license is not an SPDX licence expression
.url = "http://example.org"	url is not an https:// address
.url = "https://example.org/$(id)"	url is not an https:// address
.maintainer = "Someone"	maintainer is not Name <address>
.maintainer = "Some\none <a@b.c>"	maintainer is not Name <address>
.depends = ["glibc; id"]	depends is not a list of Arch package names
.depends = ["glibc", 1]	depends is not a list of Arch package names
.depends = "glibc"	depends is not a list of Arch package names
.sha256 = "abc"	sha256 is not 64 hexadecimal digits
.size = "12"	size is not a number of bytes
EOF
# The two files say the same of the app.
incoming_with
jq '.description = "Another description"' "$work/changed/$app-$version-linux-arm64.aur.json" > "$work/details.new"
mv "$work/details.new" "$work/changed/$app-$version-linux-arm64.aur.json"
refused "says something else of $app" "two files that disagree"
# Another app's or another version's details under this one's names.
incoming_with
assert_fails render "$work/changed" "$work/refused" another "$version" "$release_url"
assert_fails render "$work/changed" "$work/refused" "$app" 1.2.4 "$release_url"
assert_fails render "$work/changed" "$work/refused" "$app" 1.2.3-rc1 "$release_url"
assert_fails render "$work/changed" "$work/refused" "$app" "$version" "https://example.org/not-a-release"
assert_fails render "$work/changed" "$work/refused" "$app" "$version" "$release_url" 0
assert_no_file "$work/refused"
echo "-- details that are not in form are refused"

# A description may be any one line. Whatever it holds, it is text in the
# PKGBUILD: read back by bash it is the same line, and nothing in it ran.
# One of them spells a placeholder of the template.
nasty="It's \"quoted\" & \$(touch $work/ran) \`touch $work/ran\` \\ @url@ @maintainer@ ; exit 1 #"
change "$(jq -n --arg d "$nasty" '"." | "\(.)description = \($d | tojson)"' -r)"
render "$work/changed" "$work/nasty" "$app" "$version" "$release_url" > /dev/null
# shellcheck disable=SC2016  # the variable is the PKGBUILD's, read by the inner bash
[ "$(bash -c 'source "$1"; printf "%s" "$pkgdesc"' bash "$work/nasty/PKGBUILD")" = "$nasty" ] || fail "the description does not come back as it went in"
grep -qxF "	pkgdesc = $nasty" "$work/nasty/.SRCINFO" || fail "the .SRCINFO does not carry the description as it is"
assert_no_file "$work/ran"
echo "-- a description is text in the PKGBUILD, whatever it holds"

# --- the host key -----------------------------------------------------------------

# One key, for the AUR's host, and the one whose fingerprint the
# documentation gives, with where it was checked.
keys="$(grep -v '^#' "$aur/known_hosts" | grep -c .)"
[ "$keys" = 1 ] || fail "aur/known_hosts holds $keys keys, one is expected"
read -r key_host key_type _ < <(grep -v '^#' "$aur/known_hosts")
[ "$key_host $key_type" = "aur.archlinux.org ssh-ed25519" ] || fail "aur/known_hosts holds a key of '$key_host', of the kind $key_type"
fingerprint="$(ssh-keygen -l -f "$aur/known_hosts" | awk '{ print $2 }')"
[[ "$fingerprint" =~ ^SHA256:[A-Za-z0-9+/]{43}$ ]] || fail "aur/known_hosts: no fingerprint"
assert_contains "$repo_root/docs/aur.md" "$fingerprint"
assert_contains "$aur/known_hosts" "$fingerprint"
# No push to the AUR without its key, and nothing is asked of the network
# before that is known.
if out="$(env -u AUR_SSH_PRIVATE_KEY -u TREBUCHET_AUR_REMOTE "$aur/push.sh" "$work/incoming" "$work/no-key" "$app" "$version" "$release_url" 2>&1)"; then
  fail "push.sh pushed to the AUR without a key"
fi
grep -qF "the secret AUR_SSH_PRIVATE_KEY is not set" <<< "$out" || fail "push.sh without a key: $out"
if out="$(AUR_SSH_PRIVATE_KEY="not a key" env -u TREBUCHET_AUR_REMOTE "$aur/push.sh" "$work/incoming" "$work/no-key" "$app" "$version" "$release_url" 2>&1)"; then
  fail "push.sh took something that is no key"
fi
grep -qF "is not an SSH private key" <<< "$out" || fail "push.sh with something that is no key: $out"
grep -qF "not a key" <<< "$out" && fail "push.sh printed what the secret holds"
echo "-- the AUR's host key is pinned, and there is no push to the AUR without a key"

# --- the push, to a repository standing in for the AUR ------------------------------

# The AUR is a git server with one repository per package. A bare
# repository on this machine stands in for it.
stand_in="$work/aur/$app-bin.git"
mkdir -p "$work/aur"
git init --quiet --bare --initial-branch=master "$stand_in"
push() {
  local incoming="$1" push_version="$2"
  GITHUB_REPOSITORY=Open-Breach/trebuchet TREBUCHET_AUR_REMOTE="$stand_in" env -u GITHUB_OUTPUT -u AUR_SSH_PRIVATE_KEY \
    "$aur/push.sh" "$incoming" "$work/pushed" "$app" "$push_version" \
    "https://github.com/Open-Breach/trebuchet-fixture/releases/tag/v$push_version"
}
commits() { git -C "$stand_in" rev-list --count master 2> /dev/null || echo 0; }
# holds VERSION PKGREL: the stand-in holds exactly the two files, as
# rendered for that version and pkgrel from the release's own details.
holds() {
  local incoming="$1" held_version="$2" pkgrel="$3" file
  [ "$(git -C "$stand_in" ls-tree -r --name-only master | sort | tr '\n' ' ')" = ".SRCINFO PKGBUILD " ] \
    || fail "the stand-in holds: $(git -C "$stand_in" ls-tree -r --name-only master | tr '\n' ' ')"
  rm -rf "$work/expected"
  render "$incoming" "$work/expected" "$app" "$held_version" \
    "https://github.com/Open-Breach/trebuchet-fixture/releases/tag/v$held_version" "$pkgrel" > /dev/null
  for file in PKGBUILD .SRCINFO; do
    git -C "$stand_in" show "master:$file" | cmp -s - "$work/expected/$file" \
      || fail "the stand-in's $file is not the one rendered for $held_version-$pkgrel"
    cmp -s "$work/pushed/$file" "$work/expected/$file" || fail "push.sh left another $file than it pushed"
  done
}

# The first push creates the package.
out="$(push "$work/incoming" "$version")"
grep -qF "this push creates it" <<< "$out" || fail "the first push: $out"
[ "$(commits)" = 1 ] || fail "the first push left $(commits) commits"
holds "$work/incoming" "$version" 1
[ "$(git -C "$stand_in" log -1 --format='%an <%ae>: %s' master)" = "Trebuchet tests <noreply@openbreach.dev>: $app-bin $version-1" ] \
  || fail "the commit is $(git -C "$stand_in" log -1 --format='%an <%ae>: %s' master)"
# The same version again changes nothing.
out="$(push "$work/incoming" "$version")"
grep -qF "nothing to push" <<< "$out" || fail "the second push: $out"
[ "$(commits)" = 1 ] || fail "publishing the same version again pushed a commit"
holds "$work/incoming" "$version" 1
echo "-- the first push creates the package; the same version again changes nothing"

# A wrong sum stops the run before anything is pushed: the stand-in is
# where it was.
head_before="$(git -C "$stand_in" rev-parse master)"
incoming_with
echo "one more line" >> "$work/changed/$app-$version-linux-x64.tar.gz"
assert_fails push "$work/changed" "$version"
release "$work/release-2" 1.2.4
printf 'X' | dd of="$work/release-2/$app-1.2.4-linux-arm64.tar.gz" bs=1 seek=100 conv=notrunc 2> /dev/null
assert_fails push "$work/release-2" 1.2.4
[ "$(git -C "$stand_in" rev-parse master)" = "$head_before" ] || fail "a wrong sum, and something was pushed all the same"
echo "-- a wrong sum pushes nothing"

# A changed package for the same version raises pkgrel: here the app says
# something else of itself, and then the same again.
change '.description = "Trebuchet test fixture, said otherwise"'
out="$(push "$work/changed" "$version")"
grep -qF "this is $version-2" <<< "$out" || fail "a changed package: $out"
[ "$(commits)" = 2 ] || fail "a changed package left $(commits) commits"
holds "$work/changed" "$version" 2
grep -qF "nothing to push" <<< "$(push "$work/changed" "$version")" || fail "the changed package, pushed again"
[ "$(commits)" = 2 ] || fail "the changed package, pushed again, left a commit"
# The next version starts at 1 again; and so does the one before it, when
# it is published again.
rm -rf "$work/release-2"
release "$work/release-2" 1.2.4
push "$work/release-2" 1.2.4 > /dev/null
[ "$(commits)" = 3 ] || fail "a new version left $(commits) commits"
holds "$work/release-2" 1.2.4 1
push "$work/incoming" "$version" > /dev/null
[ "$(commits)" = 4 ] || fail "the version before, published again, left $(commits) commits"
holds "$work/incoming" "$version" 1
# A file someone put beside the two is gone with the next push.
git clone --quiet "$stand_in" "$work/by-hand"
echo "by hand" > "$work/by-hand/README"
git -C "$work/by-hand" add README
git -C "$work/by-hand" -c user.name=Someone -c user.email=someone@example.org commit --quiet --message "by hand"
git -C "$work/by-hand" push --quiet origin HEAD:master
grep -qF "this is $version-2" <<< "$(push "$work/incoming" "$version")" || fail "a file beside the two does not make another form"
holds "$work/incoming" "$version" 2
# A stand-in that does not answer is no empty AUR.
if out="$(GITHUB_REPOSITORY=Open-Breach/trebuchet TREBUCHET_AUR_REMOTE="$work/aur/nowhere.git" "$aur/push.sh" \
  "$work/incoming" "$work/pushed-nowhere" "$app" "$version" "$release_url" 2>&1)"; then
  fail "push.sh took a repository that is not there for a package that does not exist yet"
fi
grep -qF "could not be read" <<< "$out" || fail "a repository that is not there: $out"
echo "-- a changed package raises pkgrel, another version starts at 1, and the repository holds the two files only"

# --- as someone installs it from the AUR --------------------------------------------

# What the first push put up, with the tarballs beside it, in a clean Arch
# container: tests/client/aur.sh.
rm -rf "$work/arch"
mkdir "$work/arch"
render "$work/incoming" "$work/arch" "$app" "$version" "$release_url" > /dev/null
cp "$work/incoming"/*.tar.gz "$work/arch/"
chmod -R a+rX "$work" "$work/arch"
echo "-- $app-bin in $arch_image"
docker_run --network host -v "$repo_root/tests/client:/client:ro" -v "$fixture:/fixture-app:ro" -v "$work/arch:/package:ro" \
  "$arch_image" bash /client/aur.sh /package "$app" "$app" "$version" /fixture-app > "$work/arch.log" 2>&1 \
  || { cat "$work/arch.log"; fail "the AUR package in $arch_image"; }
grep -E '^(-- |nothing|the same|fixture smoke|licence texts|aur client)' "$work/arch.log"
# namcap's verdict, for whoever reads the run.
sed -n '/^-- namcap on the package/,/^-- pacman -U/p' "$work/arch.log" | sed '1d;$d' | sed 's/^/   namcap: /'

echo "aur: ok"
