# The AUR package: `<app>-bin`

Arch and its derivatives get an Open-Breach app from the [AUR](https://aur.archlinux.org), as the package `<app>-bin`: the app's release tarball, repackaged. There is no pacman repository on `get.openbreach.dev` ([`spec.md`](spec.md), 4.6).

The publisher makes the package and pushes it, at the end of the run that publishes a release ([`publisher.md`](publisher.md)). The push is [switched off](#the-switch) until the repository says otherwise.

## What an app does

One thing: it adds an `arch` entry to the `runtime-deps` it hands to `linux-packages.yml`, with the Arch names of its runtime dependencies ([`linux-packages.md`](linux-packages.md), *An AUR package*).

```yaml
      runtime-deps: |
        {
          "debian": ["libgtk-4-1"],
          "fedora": ["gtk4"],
          "arch": ["glibc", "libgcc", "gtk4", "hicolor-icon-theme"]
        }
```

That entry is how an app asks for an AUR package. An app without it has none, and the publisher does nothing for it. Nothing about an app is written into this repository.

## The details on the release

`linux-packages.yml` builds no package for Arch. The two jobs that make the tarballs, one per architecture, each write a small file beside theirs, and it travels with the tarball: into the job's artifact, and with `release-tag` onto the release, attested like every release file.

| Tarball | Its details |
| --- | --- |
| `rick-1.2.3-linux-x64.tar.gz` | `rick-1.2.3-linux-x64.aur.json` |
| `rick-1.2.3-linux-arm64.tar.gz` | `rick-1.2.3-linux-arm64.aur.json` |

```json
{
  "schema": 1,
  "app": "rick",
  "version": "1.2.3",
  "binary": "rick",
  "description": "A god-like file manager",
  "license": "Apache-2.0",
  "url": "https://github.com/Open-Breach/rick",
  "maintainer": "Open-Breach <packages@openbreach.dev>",
  "depends": ["glibc", "libgcc", "gtk4", "hicolor-icon-theme"],
  "arch": "x86_64",
  "archive": "rick-1.2.3-linux-x64.tar.gz",
  "size": 50939838,
  "sha256": "…"
}
```

| Field | A cargo build | A prebuilt folder |
| --- | --- | --- |
| `app`, `version`, `binary` | The call. | The call. |
| `description` | The one line the rpm carries as its summary: `package.metadata.generate-rpm.summary` of the crate with the packaging metadata, or its `description`. | The call's `description`. |
| `license` | The crate's `license`, an SPDX expression. | `Apache-2.0`, always. |
| `url` | The crate's `homepage`, or its `repository`; without either, the repository the app is built in. | The repository the app is built in. |
| `maintainer` | `package.metadata.deb.maintainer`, or the crate's first author, as `Name <address>`. | The call's `maintainer`, which has to be `Name <address>`. |
| `depends` | The `arch` entry of the call's `runtime-deps`, as it is. | The same. |
| `arch`, `archive`, `size`, `sha256` | The tarball this very job made: the architecture as Arch names it, the file's name, its size in bytes and its SHA-256. | The same. |

Everything but the last row is the same in both files. `schema` goes up only for a change an old publisher cannot ignore.

**A prebuilt folder is packaged as Apache-2.0.** The workflow knows no licence for a folder it did not build, and Apache-2.0 is the one decided for every prebuilt folder (issue 20, 2026-12-02). No input changes it. An app under another licence would be declared wrongly by it.

## The package

`aur/PKGBUILD.in` is the template, the same for every app. What it makes of the details:

- **`<app>-bin`**, for `x86_64` and `aarch64`, with one source per architecture: the release's tarball on GitHub, held to the SHA-256 its details give.
- **The tarball's folder goes to `/opt/<app>`**, as it is: the binary, what sits beside it, and `plugins/`. The files keep the modes the tarball gives them, and they are not stripped: they stay the files of the attested archive.
- **The command**: `/usr/bin/<binary>` is a link to `/opt/<app>/<binary>`.
- **The desktop entry and the icons** move out of the folder to where the desktop looks for them: the tarball's `share/applications` to `/usr/share/applications`, its `share/icons` to `/usr/share/icons`. An app without a window has neither, and the package then has neither. Whatever else the tarball has under `share/` stays in `/opt/<app>/share`.
- **The licence texts** are also installed under `/usr/share/licenses/<app>-bin/`, under the names the tarball gives them: every file at the top of the tarball with `license` or `licence` in its name, in any case, or named `COPYING*`, and the tarball's folder `licenses/` or `licences/` with everything in it. For a tarball with `LICENSE`, `THIRD-PARTY-LICENSES.md` and `licenses/pdfium/…` that is all three. They stay in `/opt/<app>` as well, where the app may read them.
- **`provides` and `conflicts`** name `<app>`, so the package stands for a package of that name and does not install beside one.
- **`pkgrel`** is 1 for a version's first publish; see [A changed package](#a-changed-package).

An app whose tarball ships icons lists `hicolor-icon-theme` among its `arch` dependencies: the icons go into that theme's folders.

`.SRCINFO` is made from the rendered PKGBUILD by `makepkg --printsrcinfo` and never written by hand.

### What namcap says

`namcap PKGBUILD` has nothing to say about a rendered PKGBUILD; the test holds it to that.

On the built package namcap reports one error, for every app: `ELF files outside of a valid path ('opt/')`. namcap wants programs under `/usr`, and `/opt/<app>` is where this package puts them, by decision. Any other error, such as a library the dependencies do not cover, fails the test. Its warnings are printed in the test's log: that the files are not stripped, which is meant, and which of the listed dependencies no file links against, which is how a library loaded by name at run time looks to it.

### An install by another way in the same place

`/opt/<app>` is also where the prebuilt-folder path of `linux-packages.yml` puts a deb or an rpm, and where an install that did not come from a package can sit. pacman replaces no file it does not own: where a file of the package is already there, it stops before it installs anything and names the file. A folder `/opt/<app>` that holds other names than the package's is left as it is, and the package's files are put beside them.

That the package overwrites nothing is what it is held to; it does not refuse a folder for holding something else (decided on issue 20, 2026-12-02). What an app that finds itself installed this way then offers its user is the app's own matter.

## What a run does

After the repositories and the registry are synced, for a release:

1. **Fetches** the two details files and the two tarballs they name from the release. A release without a details file has no AUR package, and the run says so and is done. One architecture without the other fails the run.
2. **Checks** each details file, field by field, and each tarball against the size and the SHA-256 its file gives. A sum that does not fit stops the run before anything is rendered or pushed.
3. **Renders** `PKGBUILD` from the template and lets `makepkg --printsrcinfo` write `.SRCINFO`.
4. **Pushes** both to `ssh://aur@aur.archlinux.org/<app>-bin.git`, branch `master`, where the [switch](#the-switch) is on. The first push creates the package.
5. **Keeps** the two files as the artifact `aur_<app>-bin_<version>` of the run, pushed or not.

A republish and a removal from the registry leave the AUR alone.

What an app says of itself is data from outside, and a PKGBUILD is a script that runs on the machine of whoever installs the package. Every field is held to its form before it is used, and goes into the PKGBUILD inside single quotes. The publisher itself never runs a PKGBUILD's functions: `makepkg --printsrcinfo` reads the file's variables.

## The switch

The push happens only where the repository variable `PUBLISH_AUR` is `true`. Without it a run still fetches, checks and renders, keeps the two files as an artifact, and says in a notice that nothing was pushed. It does not use the AUR's key and asks the AUR nothing; the PKGBUILD is rendered with `pkgrel=1`.

Switching it on is one setting: *Settings*, *Secrets and variables*, *Actions*, *Variables*, `PUBLISH_AUR` = `true`. Switching it off again stops the next run from pushing. It takes nothing back.

### Before the first push

1. **The account.** An AUR account, registered with the address of the packages' maintainer line. The account that pushes a package first is its maintainer. On 2026-12-02 the AUR took no new registrations, so there is no account yet and the switch stays off.
2. **The key.** An SSH key pair made for it, without a passphrase, for example `ssh-keygen -t ed25519 -C aur@openbreach.dev -f aur_key`. The public half goes into the AUR account, the private half into this repository's secret `AUR_SSH_PRIVATE_KEY`: the whole contents of the file, first and last line included. No workflow, agent or contributor creates or sees the private key.
3. **The names.** `<app>-bin` and `<app>` have to be free on the AUR, or be Open-Breach's.
4. **Read a rendering.** A run with the switch off leaves the two files as an artifact. They are what the first push would put up. The first such run is the one an app's release starts itself, for the first release built with the `arch` entry.
5. **Set `PUBLISH_AUR` to `true`**, and run the publisher by hand for the release. Its summary says what was pushed.
6. **Look at** `https://aur.archlinux.org/packages/<app>-bin`, and install the package on a machine: `yay -S <app>-bin`.

### The key and the host

The private key is given to the one step that pushes. `aur/push.sh` writes it to a file only that run can read, and deletes the file when the script ends. Nothing of it is printed; the fingerprint the step prints is the one of the public half, which the AUR account shows as well.

The step speaks to `aur.archlinux.org` only if the host proves the key in `aur/known_hosts`. That file holds the AUR's Ed25519 host key. Its fingerprint is

```
SHA256:RFzBCUItH9LZS0cKB5UE6ceAYhBD5C8GeOBip8Z11+4
```

and it was checked against the fingerprints the AUR shows on its front page, <https://aur.archlinux.org/>, on 2026-12-02. To see it:

```sh
ssh-keygen -lf aur/known_hosts
```

There is no `StrictHostKeyChecking=no` anywhere. If the AUR changes its host key, the push fails with a host key error and nothing is sent. Then compare the new fingerprint on the AUR's front page, put the new key into `aur/known_hosts` with the date, and run again.

## Repeating, changing, going back

### Repeating a publish

Run the publisher by hand with the app, the version and the release URL ([`publisher.md`](publisher.md)). The step asks the AUR what it has:

- The same version in exactly this form: nothing is committed and nothing is pushed.
- No package of that name: the push creates it.
- Another version: this one goes up with `pkgrel=1`.

### A changed package

When the AUR has the same version in another form, because the template changed here or because the app's details did, the run pushes it with the next `pkgrel`: `1.2.3-2` after `1.2.3-1`. That is how a fix to the packaging reaches the people who have the version already.

The AUR's repository holds `PKGBUILD` and `.SRCINFO` and nothing else. A file someone put beside them is gone with the next push.

### Going back

The AUR holds one version of a package: the last one pushed. There is no taking a version back while the one before stays.

- **To put the version before back**, run the publisher by hand for that release. The AUR then names it again. That is the way a publish is taken back (decided on issue 20, 2026-12-02). Nobody who has the newer one goes back by it: pacman does not go back by itself.
- **So a run for an older release sets the AUR back to it**, whatever the reason for the run. After publishing an older release again for another reason, publish the newest one again as well.
- **The cure for a bad release is a new version with the fix**, as in the repositories and the registry.
- **To take a package off the AUR altogether**, file a deletion request on its AUR page, from the maintainer's account. Nothing in this repository does that.

## Installing, for a user

With an AUR helper:

```sh
yay -S rick-bin
```

By hand:

```sh
git clone https://aur.archlinux.org/rick-bin.git
cd rick-bin
makepkg -si
```

Updates come with the helper's system update, `yay -Syu`. To remove: `sudo pacman -R rick-bin`.

The package is the release's tarball, so an app with plugins takes them the way the tarball does: from the plugin list inside the app, which downloads them from the registry ([`registry.md`](registry.md)). There are no plugin packages on the AUR.

## When the step fails

The repositories and the registry are published by then, and stay so. Running the publisher again by hand with the same values repeats them harmlessly and tries the AUR again.

| The run stopped at | What happened | What to do |
| --- | --- | --- |
| aur: fetch | The release has the details of one architecture only, or details without their tarball. | Fix the release; then run by hand. |
| aur: render | A field of the details is not in form, the two files disagree, or a tarball is not what its sum says. | The message names the file and the field. Fix the release; then run by hand. |
| aur: render and push | `AUR_SSH_PRIVATE_KEY` is not set, or is not a key without a passphrase. | Fix the secret; then run by hand. |
| | The AUR's repository could not be read: the AUR is down, the account does not know the key, or the host key changed. | The step's log has ssh's own line. For a host key, see [The key and the host](#the-key-and-the-host). |
| | The push was refused: the name belongs to someone else, or the AUR does not take the files. | The step's log has the AUR's answer. |

## Testing a change

`tests/test-aur.sh` runs the whole path with the app under `tests/fixture-app`, and needs no secret:

- `plan.sh` takes the `arch` entry and refuses what is no Arch package name.
- The fixture is built, and the scripts of `linux-packages.yml` make its tarballs and the details beside them.
- `fetch-aur.sh` takes them from a release, through a stand-in for `gh` that answers from a folder.
- `aur/render.sh` renders, stops at a tarball that is not what its sum says, and refuses details that are not in form. A description full of quotes and commands comes back out of the PKGBUILD as the text it was.
- In a clean `archlinux` container (`tests/client/aur.sh`): `namcap` has nothing to say about the PKGBUILD, the `.SRCINFO` is the one Arch's own `makepkg` prints, `makepkg` builds the package and holds the tarball to its sum, `pacman -U` installs it, the fixture's smoke test runs, and after `pacman -R` the system is what it was before.
- `aur/push.sh` pushes to a bare git repository that stands in for the AUR: the first push creates the package and holds exactly the two files rendered, the same version again changes nothing, a changed package raises `pkgrel`, and a wrong sum pushes nothing.

`linux-packages-test.yml` calls the workflow with an `arch` entry, and checks that the details of both architectures come out of the real builds and describe the tarballs of their own jobs.

### What is tested for aarch64, and what is not

- **Tested with the real arm64 build:** `linux-packages.yml` builds the arm64 tarball on an arm64 runner and runs it there, in its smoke test, and writes its details; `linux-packages-test.yml` checks those details against that tarball.
- **Tested with a stand-in:** in `tests/test-aur.sh` the arm64 tarball holds the x86-64 build under the arm64 name. The rendering, the two sums, the `.SRCINFO` and a package built with `CARCH=aarch64` are tested with it; that package has to hold the same paths as the x86-64 one.
- **Not tested:** installing and running the package on Arch on an arm64 machine. Arch's official container image is x86-64 only; Arch Linux ARM is a distribution of its own. An arm64 package is first installed by a person.
- **Not checked:** the `arch` names of an app's dependencies against Arch Linux ARM's package list. The test resolves them with pacman on x86-64.

Not covered by any test, because they need the real thing: the push over SSH with the account's key, and the AUR's own checks of what is pushed.
