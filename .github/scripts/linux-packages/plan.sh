#!/usr/bin/env bash
# Check the inputs of linux-packages.yml and turn targets.json into the build
# matrix: one entry per target and architecture that the call does not
# exclude.
#
# Reads the inputs from the environment (TREBUCHET_*) and writes `matrix`,
# `binary`, `package-version`, `plugins`, `plugin-ids`, `plugin-app-mins`
# and `arch-deps` to $GITHUB_OUTPUT, or to standard output when that is not
# set. `plugins` is the call's list of plugin packages on one line, `[]`
# where the call names none; `plugin-ids` their ids with spaces between
# them, and `plugin-app-mins` the app-min of each in the same order, `-`
# where the plugin has none: both for the smoke test, which has no jq.
# `arch-deps` is the `arch` entry of runtime-deps on one line, the Arch
# names of the app's dependencies for its AUR package (docs/aur.md), and
# empty where the call has no such entry: the app then has not asked for an
# AUR package.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
targets="${TREBUCHET_TARGETS:-$here/../../../targets.json}"

die() {
  echo "::error::$*"
  exit 1
}

app="${TREBUCHET_APP:-}"
binary="${TREBUCHET_BINARY:-}"
version="${TREBUCHET_VERSION:-}"
description="${TREBUCHET_DESCRIPTION:-}"
build="${TREBUCHET_BUILD:-cargo}"
artifact="${TREBUCHET_ARTIFACT:-}"
build_artifact="${TREBUCHET_BUILD_ARTIFACT:-}"
build_artifact_path="${TREBUCHET_BUILD_ARTIFACT_PATH:-.}"
exclude="${TREBUCHET_EXCLUDE:-}"
runtime_deps="${TREBUCHET_RUNTIME_DEPS:-}"
build_deps="${TREBUCHET_BUILD_DEPS:-}"
runner_x64="${TREBUCHET_RUNNER_X64:-}"
runner_arm64="${TREBUCHET_RUNNER_ARM64:-}"
plugins="${TREBUCHET_PLUGINS:-}"
plugins_dir="${TREBUCHET_PLUGINS_DIR:-}"
maintainer="${TREBUCHET_MAINTAINER:-}"

[ -n "$runtime_deps" ] || runtime_deps='{}'
[ -n "$build_deps" ] || build_deps='{}'
[ -n "${plugins//[[:space:]]/}" ] || plugins='[]'
[ -n "$binary" ] || binary="$app"

# The package name, by the rules of the stricter format (Debian policy 5.6.1).
[[ "$app" =~ ^[a-z0-9][a-z0-9+.-]+$ ]] \
  || die "app '$app': lowercase letters, digits, '+', '-' and '.', at least two characters, starting with a letter or digit"
[[ "$binary" =~ ^[A-Za-z0-9][A-Za-z0-9+._-]*$ ]] \
  || die "binary '$binary' is not a plain file name"
# X.Y.Z, with an optional pre-release part as in a tag v1.2.3-rc1.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.]*)?$ ]] \
  || die "version '$version' is not X.Y.Z or X.Y.Z-<pre-release>; pass the tag without its leading v"

# The labels the jobs of each architecture run on. The workflow's inputs
# default to Depot's; an empty one would leave a job without a runner.
[[ "$runner_x64" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "runner-x64 '$runner_x64' is not a runner label"
[[ "$runner_arm64" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "runner-arm64 '$runner_arm64' is not a runner label"

case "$build" in
  cargo)
    [ -z "$artifact" ] || die "artifact is for build: prebuilt"
    if [ -n "$build_artifact" ]; then
      # The characters an artifact's name cannot have, and no line break.
      [[ ! "$build_artifact" =~ [\"\:\<\>\|\*\?\\/[:cntrl:]] ]] \
        || die "build-artifact '$build_artifact' is not the name of an artifact"
      # A place inside the app's directory: relative, and never upwards.
      if [[ ! "$build_artifact_path" =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ ]] || [[ "/$build_artifact_path/" =~ /\.\./ ]]; then
        die "build-artifact-path '$build_artifact_path' is not a path inside working-directory"
      fi
    fi
    ;;
  prebuilt)
    [ -n "$artifact" ] || die "build: prebuilt needs artifact, the name of the uploaded folder"
    [ -z "$build_artifact" ] || die "build-artifact is for build: cargo; a prebuilt folder brings its files itself"
    [ -n "$description" ] || die "build: prebuilt needs description"
    [ "$(jq -n --arg d "$description" '$d | test("\n")')" = false ] || die "description is a single line"
    ;;
  *) die "build '$build' is neither cargo nor prebuilt" ;;
esac

# In a package version a pre-release sorts before the release with a tilde:
# 1.2.3~rc1 < 1.2.3, where 1.2.3-rc1 would sort after it.
tilde='~'
package_version="${version/-/$tilde}"

# check_deps NAME JSON [EXTRA_KEY]: a map of dependencies per distro or
# target, as runtime-deps and build-deps are, and as a plugin's own
# runtime-deps. EXTRA_KEY is one more key the map may have.
check_deps() {
  local name="$1" value="$2" extra="${3:-}" unknown bad
  jq -e 'type == "object" and all(.[]; type == "array" and all(.[]; type == "string"))' <<< "$value" > /dev/null 2>&1 \
    || die "$name is a JSON object of lists of strings, such as {\"debian\": [\"libfoo1\"], \"fedora\": [\"foo-libs\"]}"
  # A key is a distro (debian) or one target (debian-12).
  unknown="$(jq -r --argjson deps "$value" --arg extra "$extra" \
    '[.targets[].id] as $ids | ($ids + ($ids | map(sub("-[^-]*$"; ""))) + [$extra]) as $known
     | $deps | keys | map(select(. as $key | $known | index($key) | not)) | join(", ")' "$targets")"
  [ -z "$unknown" ] || die "$name: unknown key(s) $unknown; a key is a distro or a target id of targets.json"
  bad="$(jq -r '[.[][] | select(test("^[A-Za-z0-9/][A-Za-z0-9+._:()<>=|~/ -]*$") | not)] | join(", ")' <<< "$value")"
  [ -z "$bad" ] || die "$name: not a package name or dependency: $bad"
}
# runtime-deps has one key that is no target of targets.json: `arch`, the
# Arch names of the app's dependencies. No package is built from it here;
# it goes with the tarball onto the release, for the publisher's AUR
# package of that tarball (docs/aur.md). An app without the key has not
# asked for one.
check_deps runtime-deps "$runtime_deps" arch
check_deps build-deps "$build_deps"
arch_deps=""
if jq -e 'has("arch")' <<< "$runtime_deps" > /dev/null; then
  # A cargo build names the maintainer of its AUR package in its crate. A
  # prebuilt folder has only the call, and its default there, the owner's
  # name, is no address: the PKGBUILD's first line and the commits on the
  # AUR need one.
  if [ "$build" = prebuilt ] && [[ ! "$maintainer" =~ ^[^\<\>@[:cntrl:]]+\ \<[^\<\>@\ [:cntrl:]]+@[^\<\>@\ [:cntrl:]]+\>$ ]]; then
    die "runtime-deps: arch with build: prebuilt needs maintainer, as Name <address>"
  fi
  # A name as pacman takes it, with a version it has to have where one is
  # given: glibc, gtk4>=4.14.
  bad="$(jq -r '[.arch[] | select(test("^[a-z0-9@_+][a-z0-9@._+-]*((<|<=|=|>=|>)[0-9A-Za-z][0-9A-Za-z.:+_~-]*)?$") | not)] | join(", ")' <<< "$runtime_deps")"
  [ -z "$bad" ] || die "runtime-deps: arch: not an Arch package name or dependency: $bad"
  twice="$(jq -r '.arch | group_by(.) | map(select(length > 1) | .[0]) | join(", ")' <<< "$runtime_deps")"
  [ -z "$twice" ] || die "runtime-deps: arch: named more than once: $twice"
  arch_deps="$(jq -c '.arch' <<< "$runtime_deps")"
fi
jq -e 'all(.[][]; test("^[A-Za-z0-9][A-Za-z0-9+._-]*$"))' <<< "$build_deps" > /dev/null \
  || die "build-deps: package names only, without version constraints"

exclude_json="$(jq -cn --arg list "$exclude" '$list | [splits("[,[:space:]]+")] | map(select(. != ""))')"
unknown="$(jq -r --argjson exclude "$exclude_json" \
  '[.targets[].id] as $ids | $exclude | map(select(. as $id | $ids | index($id) | not)) | join(", ")' "$targets")"
[ -z "$unknown" ] || die "exclude: unknown target(s) $unknown; the targets are $(jq -r '[.targets[].id] | join(", ")' "$targets")"

unknown="$(jq -r '[.arches[].id | select(. != "x86_64" and . != "aarch64")] | join(", ")' "$targets")"
[ -z "$unknown" ] || die "targets.json: no runner is known for architecture(s) $unknown"

# The first target that is left builds the tarball as well: targets.json
# lists the oldest base first, so the tarball links against the oldest glibc
# of the set.
matrix="$(jq -c \
  --argjson exclude "$exclude_json" \
  --argjson runtime "$runtime_deps" \
  --argjson build "$build_deps" \
  --arg x64 "$runner_x64" \
  --arg arm64 "$runner_arm64" '
  def deps($map; $id): ($map[$id | sub("-[^-]*$"; "")] // []) + ($map[$id] // []);
  [.targets[] | select(.id as $id | $exclude | index($id) | not)] as $targets
  | .arches as $arches
  | [ $targets[] as $t | $arches[] as $a
      | {
          target: $t.id,
          image: $t.image,
          format: $t.format,
          arch: $a.id,
          pkgarch: $a[$t.format],
          tararch: $a.tarball,
          runner: (if $a.id == "aarch64" then $arm64 else $x64 end),
          tarball: ($t.id == $targets[0].id),
          build_deps: (deps($build; $t.id) | join(" ")),
          runtime_deps: (deps($runtime; $t.id) | tojson)
        } ]' "$targets")"
[ "$matrix" != "[]" ] || die "exclude leaves no target to build"

# The plugin packages: each a folder of the build that becomes a package of
# its own, <app>-plugin-<id>, installed as <plugins-dir>/<id>/.
jq -e 'type == "array" and all(.[]; type == "object")' <<< "$plugins" > /dev/null 2>&1 \
  || die "plugins is a JSON list of objects, such as [{\"id\": \"git\", \"summary\": \"Git for the app\", \"files\": \"target/release/plugins/git\"}]"
plugins="$(jq -c . <<< "$plugins")"
if [ "$plugins" = "[]" ]; then
  [ -z "$plugins_dir" ] || die "plugins-dir is for a call that names plugins"
else
  [ "$build" = cargo ] || die "plugins is for build: cargo; a prebuilt folder is one package"
  # Where the app looks for its plugins once it is installed: an absolute
  # path, without a way up and without a slash at its end.
  if [[ ! "$plugins_dir" =~ ^(/[A-Za-z0-9._+-]+)+$ ]] || [[ "$plugins_dir/" =~ /\.\.?/ ]]; then
    die "plugins-dir '$plugins_dir' is not the absolute path of a directory, such as /usr/lib/$app/plugins"
  fi
  problem="$(jq -r --arg version "$version" '
    def numbers_of: split(".") | map(tonumber);
    ["id", "summary", "files", "runtime-deps", "app-min"] as $known
    | [
    to_entries[] | "plugin \(.key + 1)" as $where | .value
    | if (.id | type) != "string" or (.id | test("^[a-z0-9][a-z0-9+.-]*$") | not)
        then "\($where): id is lowercase letters, digits, \"+\", \"-\" and \".\", as in a package name"
      elif (.summary | type) != "string" or (.summary | test("^[^\n]{1,120}$") | not) then "\(.id): summary is one line of text"
      elif (.files | type) != "string" or (.files | test("^[A-Za-z0-9._][A-Za-z0-9._/+-]*$") | not) or ("/\(.files)/" | test("/\\.\\./"))
        then "\(.id): files is the path of a folder inside working-directory"
      elif has("app-min") and ((.["app-min"] | type) != "string" or (.["app-min"] | test("\\A[0-9]+\\.[0-9]+\\.[0-9]+\\z") | not))
        then "\(.id): app-min is the X.Y.Z of a release"
      elif has("app-min") and (.["app-min"] | numbers_of) > ($version | sub("-.*$"; "") | numbers_of)
        then "\(.id): app-min \(.["app-min"]) is above the version of this call, \($version)"
      elif (keys - $known) != [] then "\(.id): unknown key(s) \(keys - $known | join(", "))"
      else empty end] | first // empty' <<< "$plugins")"
  [ -z "$problem" ] || die "plugins: $problem"
  twice="$(jq -r '[.[].id] | group_by(.) | map(select(length > 1) | .[0]) | join(", ")' <<< "$plugins")"
  [ -z "$twice" ] || die "plugins: named more than once: $twice"
  while IFS=$'\t' read -r id deps; do
    check_deps "plugins: $id: runtime-deps" "$deps"
  done < <(jq -r '.[] | [.id, (.["runtime-deps"] // {} | tojson)] | @tsv' <<< "$plugins")
fi

{
  echo "matrix=$matrix"
  echo "binary=$binary"
  echo "package-version=$package_version"
  echo "plugins=$plugins"
  echo "plugin-ids=$(jq -r 'map(.id) | join(" ")' <<< "$plugins")"
  echo "plugin-app-mins=$(jq -r 'map(.["app-min"] // "-") | join(" ")' <<< "$plugins")"
  echo "arch-deps=$arch_deps"
} >> "${GITHUB_OUTPUT:-/dev/stdout}"

echo "$app $version ($build): $(jq -r 'map("\(.target)/\(.arch)") | join(", ")' <<< "$matrix")"
if [ "$plugins" != "[]" ]; then
  echo "plugin packages, installed under $plugins_dir: $(jq -r --arg app "$app" 'map("\($app)-plugin-\(.id)") | join(", ")' <<< "$plugins"), and $app-plugins for all of them"
fi
if [ -n "$arch_deps" ]; then
  echo "an AUR package is asked for: the tarballs go onto the release with $app-$version-linux-<arch>.aur.json beside each"
fi
