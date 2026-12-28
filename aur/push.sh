#!/usr/bin/env bash
# Publish the AUR package of one release of an app: render it, and push
# PKGBUILD and .SRCINFO to the package's repository on the AUR
# (docs/aur.md, and docs/spec.md 4.6).
#
#   push.sh INCOMING_DIR OUT_DIR APP VERSION RELEASE_URL
#
# The arguments are render.sh's, which this script runs: the two tarballs
# are checked against their sums before the AUR is so much as asked.
# OUT_DIR ends up with the PKGBUILD and the .SRCINFO the AUR holds after
# the run.
#
#   - A package the AUR does not have yet is created by the first push.
#   - A version the AUR has in exactly this form is left alone: nothing is
#     committed and nothing is pushed, so a run can be repeated.
#   - A version the AUR has in another form, after a change to the template
#     or to what the app says of itself, goes up with the next pkgrel.
#   - Any other version starts at pkgrel 1.
#
# The AUR's repository then holds the two files and nothing else.
#
#   AUR_SSH_PRIVATE_KEY     the private key of the AUR account, in OpenSSH
#                           form and without a passphrase
#   TREBUCHET_AUR_REMOTE    another repository to push to than
#                           ssh://aur@aur.archlinux.org/<app>-bin.git; that
#                           is for the tests, which push to a repository on
#                           the same machine and need no key
#
# The key is read from the environment, written to a file only this run can
# read, and deleted when the script ends. Nothing of it is printed. The
# fingerprint that is printed is the one of its public half, which the AUR
# account shows as well. The host is held to aur/known_hosts: a host with
# another key is not spoken to.
#
# Needs git and ssh, and what render.sh needs.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$here/lib.sh"

if [ "$#" -ne 5 ]; then
  echo "usage: $0 INCOMING_DIR OUT_DIR APP VERSION RELEASE_URL" >&2
  exit 2
fi
incoming="$1"
out="$2"
app="$3"
version="$4"
url="$5"
known_hosts="$here/known_hosts"

# First of all: a tarball that is not what its sum says stops the run here.
"$here/render.sh" "$incoming" "$out" "$app" "$version" "$url" 1 > /dev/null
package="$app-bin"
remote="${TREBUCHET_AUR_REMOTE:-ssh://aur@aur.archlinux.org/$package.git}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"

# git as it comes, with nothing of the configuration of whoever runs this:
# no rewritten address, no helper, no hook of theirs.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
case "$remote" in
  ssh://*)
    [ -n "${AUR_SSH_PRIVATE_KEY:-}" ] || die "the secret AUR_SSH_PRIVATE_KEY is not set"
    [ -f "$known_hosts" ] || die "$known_hosts is missing: the AUR's host key is committed there"
    command -v ssh > /dev/null || die "ssh is not installed"
    (
      umask 077
      printf '%s\n' "$AUR_SSH_PRIVATE_KEY" > "$work/key"
    )
    fingerprint="$(ssh-keygen -y -P '' -f "$work/key" 2> /dev/null | ssh-keygen -l -f - 2> /dev/null | awk '{ print $2 }')" || true
    [ -n "$fingerprint" ] || die "AUR_SSH_PRIVATE_KEY is not an SSH private key without a passphrase"
    echo "AUR key $fingerprint"
    # This key and no other, this host key and no other, and no question
    # asked of a terminal that is not there.
    # git hands this line to a shell: the two paths go in quoted for it.
    printf -v key_file '%q' "$work/key"
    printf -v hosts_file '%q' "$known_hosts"
    export GIT_SSH_COMMAND="ssh -F /dev/null -i $key_file -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$hosts_file -o GlobalKnownHostsFile=/dev/null -o HostKeyAlgorithms=ssh-ed25519"
    ;;
esac

# --- what the AUR holds -------------------------------------------------------

repo="$work/repo"
git init --quiet --initial-branch=master "$repo"
git -C "$repo" remote add origin "$remote"
# An answer without a branch is a package that does not exist yet; no answer
# is a host that was not reached or a key that was not taken.
heads="$(git -C "$repo" ls-remote --heads origin master)" \
  || die "the AUR's repository of $package could not be read"
pkgrel=1
if [ -n "$heads" ]; then
  git -C "$repo" fetch --quiet origin '+refs/heads/master:refs/remotes/origin/master' \
    || die "the AUR's repository of $package could not be fetched"
  git -C "$repo" reset --quiet --hard origin/master
  # The version the AUR has, read from its .SRCINFO and never by running
  # its PKGBUILD.
  have_version="$(awk -F ' = ' '$1 == "\tpkgver" { print $2; exit }' "$repo/.SRCINFO" 2> /dev/null || true)"
  have_pkgrel="$(awk -F ' = ' '$1 == "\tpkgrel" { print $2; exit }' "$repo/.SRCINFO" 2> /dev/null || true)"
  if [ "$have_version" = "$version" ] && [[ "$have_pkgrel" =~ ^[1-9][0-9]*$ ]]; then
    "$here/render.sh" "$incoming" "$out" "$app" "$version" "$url" "$have_pkgrel" > /dev/null
    if cmp -s "$out/PKGBUILD" "$repo/PKGBUILD" && cmp -s "$out/.SRCINFO" "$repo/.SRCINFO" \
      && [ "$(git -C "$repo" ls-files | sort | tr '\n' ' ')" = ".SRCINFO PKGBUILD " ]; then
      echo "the AUR has $package $version-$have_pkgrel in exactly this form: nothing to push"
      echo "pushed=false" >> "${GITHUB_OUTPUT:-/dev/null}"
      echo "pkgrel=$have_pkgrel" >> "${GITHUB_OUTPUT:-/dev/null}"
      exit 0
    fi
    pkgrel=$((have_pkgrel + 1))
    "$here/render.sh" "$incoming" "$out" "$app" "$version" "$url" "$pkgrel" > /dev/null
    echo "the AUR has $package $version-$have_pkgrel in another form: this is $version-$pkgrel"
  else
    echo "the AUR has $package ${have_version:-in no version}${have_pkgrel:+-$have_pkgrel}"
  fi
else
  echo "the AUR has no $package yet: this push creates it"
fi

# --- the two files, and nothing else --------------------------------------------

git -C "$repo" rm --quiet -r --ignore-unmatch . > /dev/null
cp "$out/PKGBUILD" "$out/.SRCINFO" "$repo/"
git -C "$repo" add PKGBUILD .SRCINFO
# The commit is the maintainer's, as the PKGBUILD's first line names them.
maintainer="$(sed -n '1s/^# Maintainer: //p' "$out/PKGBUILD")"
name="${maintainer% <*}"
address="${maintainer##*<}"
address="${address%>}"
git -C "$repo" -c user.name="$name" -c user.email="$address" -c commit.gpgsign=false \
  commit --quiet --message "$package $version-$pkgrel"
git -C "$repo" push --quiet origin HEAD:refs/heads/master \
  || die "the push of $package $version-$pkgrel to the AUR was refused"

echo "pushed $package $version-$pkgrel"
echo "pushed=true" >> "${GITHUB_OUTPUT:-/dev/null}"
echo "pkgrel=$pkgrel" >> "${GITHUB_OUTPUT:-/dev/null}"
