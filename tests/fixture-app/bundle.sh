#!/usr/bin/env bash
# The fixture's build: the release binary, then the bundle the packages and
# the tarball are made from, with a data file beside the binary. Stands in
# for an app whose build is more than `cargo build --release`.
#
#   bundle.sh [file]
#
# A file named here is one an earlier job of the workflow made
# (`build-artifact`): the build fails without it, and it is bundled beside
# the binary's data.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

extra="${1:-}"
if [ -n "$extra" ] && [ ! -f "$extra" ]; then
  echo "bundle.sh: no $extra: the build artifact was not put there" >&2
  exit 1
fi

cargo build --release --locked
rm -rf target/release/bundle
mkdir -p target/release/bundle/data
cp target/release/trebuchet-fixture target/release/bundle/
echo "bundled for ${TREBUCHET_TARGET:-no target} ${TREBUCHET_ARCH:-}" > target/release/bundle/data/greeting.txt
if [ -n "$extra" ]; then cp "$extra" target/release/bundle/data/; fi
# The licence texts as a tarball carries them, and as the AUR package
# looks for them (docs/aur.md): the app's own at the top of the bundle,
# here this repository's; a second file there that is named for a licence
# in another spelling; and a folder of the texts of what the app ships.
cp ../../LICENSE target/release/bundle/LICENSE
echo "what the fixture ships of others" > target/release/bundle/Third-Party-Licences.txt
mkdir -p target/release/bundle/licenses/other
echo "the licence of another" > target/release/bundle/licenses/other/LICENSE

# Two plugins that are packages of their own (the call's `plugins`): each a
# folder of this build, outside the bundle, so that neither the main package
# nor the tarball holds them. The first has a folder inside it and a file
# that can be run; the second is one file.
rm -rf target/release/plugins
mkdir -p target/release/plugins/hello/data target/release/plugins/extra
echo "hello for ${TREBUCHET_TARGET:-no target} ${TREBUCHET_ARCH:-}" > target/release/plugins/hello/plugin.txt
echo "more of hello" > target/release/plugins/hello/data/more.txt
printf '#!/bin/sh\necho "hello from the plugin"\n' > target/release/plugins/hello/run.sh
chmod 755 target/release/plugins/hello/run.sh
echo "extra for ${TREBUCHET_TARGET:-no target} ${TREBUCHET_ARCH:-}" > target/release/plugins/extra/plugin.txt

# The two folders the workflow hands a build's files on through. Both are
# there when the build command starts: nothing here makes them.
#
# A file of the build's own, for the folder the workflow uploads for the
# release: written in the one job per architecture whose build is also the
# tarball, as an app does with files that fit that build and no other.
# smoke.sh looks for it there, and for none of it in the other jobs.
#
# And a file for the smoke test only, in the other folder, from every job
# and under the same name in each: smoke.sh finds it in the test's folder,
# this job's own, and not among the files for the release.
if [ -n "${TREBUCHET_TARGET:-}" ]; then
  [ -d "${TREBUCHET_DIST:?}" ] || {
    echo "bundle.sh: no folder $TREBUCHET_DIST: the workflow did not make it" >&2
    exit 1
  }
  [ -d "${TREBUCHET_SMOKE_FILES:?}" ] || {
    echo "bundle.sh: no folder $TREBUCHET_SMOKE_FILES: the workflow did not make it" >&2
    exit 1
  }
  echo "for the smoke test of $TREBUCHET_TARGET $TREBUCHET_ARCH" > "$TREBUCHET_SMOKE_FILES/for-the-test.txt"
  case "${TREBUCHET_TARBALL:-}" in
    true)
      echo "from the build of $TREBUCHET_TARGET $TREBUCHET_ARCH" \
        > "$TREBUCHET_DIST/trebuchet-fixture-$TREBUCHET_VERSION-$TREBUCHET_ARCH.built-on.txt"
      ;;
    false) ;;
    *)
      echo "bundle.sh: TREBUCHET_TARBALL is '${TREBUCHET_TARBALL:-}', neither true nor false" >&2
      exit 1
      ;;
  esac
fi
