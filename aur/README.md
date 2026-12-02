# aur

Home of the AUR package of an Open-Breach app, `<app>-bin`: the template every app's package is rendered from, the scripts that render and push it, and the host key of the AUR (`docs/spec.md`, 4.6). The publisher runs them at the end of a release's run. Nothing here knows an app: what a package says comes from the files the app's release carries.

| File | What it is |
| --- | --- |
| `PKGBUILD.in` | The template of the PKGBUILD, the same for every app. Its placeholders are filled by `render.sh`. |
| `render.sh INCOMING_DIR OUT_DIR APP VERSION RELEASE_URL [PKGREL]` | Checks a release's two details files and its two tarballs against each other, renders `PKGBUILD`, and lets `makepkg --printsrcinfo` write `.SRCINFO`. Sends nothing anywhere. |
| `push.sh INCOMING_DIR OUT_DIR APP VERSION RELEASE_URL` | Renders, asks the AUR what it has, and pushes the two files where they differ, with the key from the secret `AUR_SSH_PRIVATE_KEY`. The first push creates the package; a changed package for the same version goes up with the next `pkgrel`. |
| `known_hosts` | The one host key `push.sh` accepts for `aur.archlinux.org`, with its fingerprint and where it was checked. |
| `lib.sh` | What `render.sh` and `push.sh` share. Sourced, not run. |

[`docs/aur.md`](../docs/aur.md) describes the package, the details an app's release carries for it, the switch `PUBLISH_AUR`, and how a publish is repeated or taken back. No private key ever lives here.
