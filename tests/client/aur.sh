#!/usr/bin/env bash
# Runs inside a clean Arch container, as root: takes a rendered AUR package
# the way someone who installs it from the AUR does. namcap reads the
# PKGBUILD, makepkg builds it, pacman installs it, the app's own smoke test
# runs, and pacman removes it again without anything left behind.
#
#   aur.sh PACKAGE_DIR APP BINARY VERSION SMOKE_DIR
#
# PACKAGE_DIR holds PKGBUILD and .SRCINFO as the publisher rendered them,
# and the two tarballs the PKGBUILD names: makepkg takes a source that lies
# beside the PKGBUILD and downloads nothing, but holds it to the sum the
# PKGBUILD gives. SMOKE_DIR is the app's directory with its smoke.sh.
#
# The package of this machine's architecture is built, installed, run and
# removed. The package of the other architecture is built as well, with
# CARCH set, and its list of files is held against the first one's; it is
# not installed and nothing of it is run.
set -euo pipefail

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

source_dir="${1:?usage: aur.sh PACKAGE_DIR APP BINARY VERSION SMOKE_DIR}"
app="${2:?}"
binary="${3:?}"
version="${4:?}"
smoke_dir="${5:?}"
package="$app-bin"
machine="$(uname -m)"
case "$machine" in
  x86_64) other=aarch64 ;;
  aarch64) other=x86_64 ;;
  *) fail "no package for $machine" ;;
esac

echo "-- tools: base-devel and namcap"
pacman -Syu --noconfirm --needed base-devel namcap > /tmp/pacman-tools.log 2>&1 \
  || { tail -n 30 /tmp/pacman-tools.log; fail "pacman could not install base-devel and namcap"; }
id build > /dev/null 2>&1 || useradd --create-home build

# A directory of the build user's own: the one that was handed in stays as
# it is.
work=/home/build/package
rm -rf "$work"
mkdir -p "$work"
cp "$source_dir"/PKGBUILD "$source_dir"/.SRCINFO "$source_dir"/*.tar.gz "$work/"
chown -R build:build "$work"
cd "$work"
as_build() { runuser -u build -- "$@"; }

echo "-- namcap on the PKGBUILD"
namcap PKGBUILD > /tmp/namcap-pkgbuild.log 2>&1 || true
if [ -s /tmp/namcap-pkgbuild.log ]; then
  cat /tmp/namcap-pkgbuild.log
  fail "namcap has something to say about the PKGBUILD"
fi
echo "nothing to say"

echo "-- .SRCINFO is what this makepkg makes of the PKGBUILD"
as_build makepkg --printsrcinfo > /tmp/srcinfo
diff -u .SRCINFO /tmp/srcinfo || fail "the rendered .SRCINFO is not what makepkg $(makepkg --version | sed -n '1s/.*(pacman) //p') prints"

# The dependencies first, so that what the package itself adds to the
# system and takes away again can be told apart from what they bring.
mapfile -t depends < <(sed -n 's/^\tdepends = //p' .SRCINFO)
if [ "${#depends[@]}" -gt 0 ]; then
  echo "-- dependencies: ${depends[*]}"
  pacman -S --noconfirm --needed --asdeps "${depends[@]}" > /tmp/pacman-deps.log 2>&1 \
    || { tail -n 30 /tmp/pacman-deps.log; fail "pacman does not know every dependency of the package"; }
fi
snapshot() { find /opt /usr /etc -xdev | sort; }
snapshot > /tmp/before

echo "-- makepkg"
as_build makepkg > /tmp/makepkg.log 2>&1 || { tail -n 40 /tmp/makepkg.log; fail "makepkg does not build the package"; }
built="$work/$package-$version-1-$machine.pkg.tar.zst"
[ -f "$built" ] || { ls -l "$work"; fail "makepkg left no $(basename "$built")"; }
grep -q 'Validating source.* files with sha256sums' /tmp/makepkg.log || fail "makepkg did not hold the tarball to its sum"

echo "-- namcap on the package"
namcap "$built" > /tmp/namcap-package.log 2>&1 || true
cat /tmp/namcap-package.log
# One error is the place of the files, which is decided (docs/aur.md):
# namcap wants programs under /usr. Every other error fails the test; the
# warnings are printed for whoever reads the run.
errors="$(grep " E: " /tmp/namcap-package.log | grep -vxF "$package E: ELF files outside of a valid path ('opt/')." || true)"
[ -z "$errors" ] || fail "namcap reports errors in the package"

echo "-- pacman -U"
pacman -U --noconfirm "$built" > /tmp/pacman-install.log 2>&1 || { tail -n 30 /tmp/pacman-install.log; fail "pacman does not install the package"; }
pacman -Ql "$package" | awk '{ print $2 }' > /tmp/files
[ "$(pacman -Q "$package")" = "$package $version-1" ] || fail "installed: $(pacman -Q "$package")"
pacman -Qi "$package" > /tmp/info
grep -qE "^Provides +: $app=$version\$" /tmp/info || fail "the package does not provide $app=$version"
grep -qE "^Conflicts With +: $app\$" /tmp/info || fail "the package does not conflict with $app"

# The tarball's folder under /opt/<app>, the command a link to its binary,
# and the desktop entry, the icons and the licence in their own places and
# no longer in the folder.
[ -x "/opt/$app/$binary" ] || fail "no /opt/$app/$binary"
[ "$(readlink "/usr/bin/$binary")" = "/opt/$app/$binary" ] || fail "/usr/bin/$binary is not a link to /opt/$app/$binary"
tar -tzf "$work/$app-$version-linux-x64.tar.gz" > /tmp/tarball
# The licence texts: every file at the top of the tarball that is named for
# a licence, and the tarball's folder of licence texts whole. Those and no
# other file, under the names they have in the tarball; and they stay in
# /opt/<app> as well.
sed -n 's|^[^/]*/||p' /tmp/tarball | grep -v '/$' \
  | grep -iE '^([^/]*licen[cs]e[^/]*|copying[^/]*|licen[cs]es/.+)$' | sort > /tmp/licences-expected || true
[ -s /tmp/licences-expected ] || fail "the tarball has no licence text"
(cd "/usr/share/licenses/$package" && find . -type f | sed 's|^\./||' | sort) > /tmp/licences-installed
diff /tmp/licences-expected /tmp/licences-installed || fail "the licence texts under /usr/share/licenses/$package are not the tarball's"
while IFS= read -r text; do
  cmp -s "/opt/$app/$text" "/usr/share/licenses/$package/$text" || fail "$text under /usr/share/licenses/$package is not the one in /opt/$app"
  [ "$(stat -c %a "/usr/share/licenses/$package/$text")" = 644 ] || fail "$text is installed with mode $(stat -c %a "/usr/share/licenses/$package/$text")"
done < /tmp/licences-expected
echo "licence texts: $(tr '\n' ' ' < /tmp/licences-expected)"
if grep -q '/share/applications/.' /tmp/tarball; then
  grep -q '^/usr/share/applications/.*\.desktop$' /tmp/files || fail "the tarball has a desktop entry and the package installs none"
  grep -q '^/usr/share/icons/hicolor/.*/apps/.' /tmp/files || fail "the tarball has icons and the package installs none"
  [ ! -e "/opt/$app/share/applications" ] || fail "the desktop entry is still in /opt/$app/share"
  [ ! -e "/opt/$app/share/icons" ] || fail "the icons are still in /opt/$app/share"
fi
outside="$(grep -vE "^/(opt/($app/.*)?|usr/|usr/bin/|usr/bin/$binary|usr/share/|usr/share/(applications|icons|licenses)/.*)\$" /tmp/files || true)"
[ -z "$outside" ] || fail "the package installs outside its places: $outside"

echo "-- the app's smoke test"
(
  cd "$smoke_dir"
  TREBUCHET_SMOKE=arch TREBUCHET_SMOKE_DIR="" TREBUCHET_TARGET=arch TREBUCHET_ARCH="$machine" TREBUCHET_VERSION="$version" \
    TREBUCHET_DIST=/tmp TREBUCHET_SMOKE_FILES=/tmp bash -euo pipefail ./smoke.sh
) || fail "the app's smoke test failed"

echo "-- pacman -R"
pacman -R --noconfirm "$package" > /tmp/pacman-remove.log 2>&1 || { tail -n 30 /tmp/pacman-remove.log; fail "pacman does not remove the package"; }
snapshot > /tmp/after
diff /tmp/before /tmp/after || fail "after pacman -R the system is not what it was before pacman -U"
echo "nothing left behind"

# The other architecture: the same PKGBUILD makes its package of the other
# tarball. Nothing of it can run here, so it is only built and looked into.
echo "-- the package for $other: built, not installed"
as_build env CARCH="$other" makepkg --nodeps > /tmp/makepkg-other.log 2>&1 \
  || { tail -n 40 /tmp/makepkg-other.log; fail "makepkg does not build the package for $other"; }
built_other="$work/$package-$version-1-$other.pkg.tar.zst"
[ -f "$built_other" ] || { ls -l "$work"; fail "makepkg left no $(basename "$built_other")"; }
[ "$(bsdtar -xOf "$built_other" .PKGINFO | sed -n 's/^arch = //p')" = "$other" ] || fail "the package for $other does not say so"
pacman -Qlp "$built_other" | awk '{ print $2 }' > /tmp/files-other
diff /tmp/files /tmp/files-other || fail "the package for $other holds other files than the one for $machine"
echo "the same $(wc -l < /tmp/files) paths as the package for $machine"

echo "aur client: ok"
