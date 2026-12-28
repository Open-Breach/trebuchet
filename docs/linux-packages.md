# Building Linux packages: `linux-packages.yml`

The reusable workflow an app calls from its release workflow to get its Linux packages. The decisions behind it are in [`spec.md`](spec.md), section 4; this page is how to use it.

## What a call does

For every target in [`targets.json`](../targets.json) and for x86-64 and arm64:

1. **Build**, inside the target's official container image on a runner of the matching architecture. No cross-compiling, no emulation: the package links against that distro's own libraries.
2. **Package**: a `.deb` or an `.rpm`. An app with plugins also gets [a package for each plugin](#plugins-as-packages) the call names, from the same build.
3. **Tarball**: one target per architecture also makes `<app>-<version>-linux-<arch>.tar.gz` in the established layout.
4. **Smoke test**, in a fresh container of the same image: install the package with `apt` or `dnf`, run `<binary> --version`, validate the desktop entry with `desktop-file-validate`. The tarball is unpacked and tested the same way, and the plugin packages are installed on top. An app can add [checks of its own](#a-smoke-test-of-the-apps-own).
5. **Upload** everything as artifacts of the run, with [what the build added](#files-the-build-adds).
6. **Details for an AUR package**, where the call asks for one: a small file beside each tarball, for the publisher ([An AUR package](#an-aur-package)).
7. **Attest and attach**, if the call names a release and every smoke test passed: every one of those files gets a [build attestation](#build-attestations) and is attached to that GitHub Release of the calling repository. Files a build put aside [for its smoke test only](#files-for-the-smoke-test-only) are not among them.

arm64 packages are built and smoke-tested on arm64 runners, and are otherwise untested until someone with hardware reports back (spec, decision 4).

## Calling it

An example for Rick, from its release workflow:

```yaml
jobs:
  linux:
    permissions:
      contents: write        # to attach to the release; read is enough without release-tag
      id-token: write        # these two to attest the release's files;
      attestations: write    # neither is needed without release-tag
    uses: Open-Breach/trebuchet/.github/workflows/linux-packages.yml@main
    with:
      app: rick
      version: ${{ needs.version.outputs.version }}     # 1.2.3, the tag without its v
      desktop-file: packaging/linux/rick.desktop
      icon: assets/icons/linux/hicolor
      build-deps: |
        {
          "debian": ["libgstreamer1.0-dev", "libgstreamer-plugins-base1.0-dev"],
          "ubuntu": ["libgstreamer1.0-dev", "libgstreamer-plugins-base1.0-dev"],
          "fedora": ["gstreamer1-devel", "gstreamer1-plugins-base-devel"]
        }
      release-tag: ${{ github.ref_name }}
```

`@main` follows this repository; a commit SHA pins it. The scripts the workflow runs are taken from the same commit as the workflow file, whichever way it is referenced.

## Inputs

| Input | Mode | Default | Meaning |
| --- | --- | --- | --- |
| `app` | both | required | The package name, such as `rick`. Lowercase letters, digits, `+`, `-`, `.`. Also the first part of the tarball's name. |
| `binary` | both | `app` | The executable the package puts on the `PATH`. The smoke test runs it with `--version`. |
| `version` | both | required | `X.Y.Z`, or `X.Y.Z-rc1` for a pre-release: the tag without its leading `v`. |
| `description` | prebuilt | required there | One-line package description. A cargo build takes it from `Cargo.toml`. |
| `desktop-file` | both | none | Path of the desktop entry. Leave it out for an app without one. |
| `icon` | both | none | Path of the icon: an `.svg` file, a square `.png` file, or a `hicolor` directory in the XDG layout. |
| `runtime-deps` | both | `{}` | Runtime dependencies per distro, as JSON. See below. Its `arch` entry asks for [an AUR package](#an-aur-package). |
| `build` | | `cargo` | `cargo` or `prebuilt`. |
| `artifact` | prebuilt | required there | Name of the artifact of the same run that holds the prebuilt folder. |
| `exclude` | both | none | Target ids to leave out, separated by spaces or commas: `debian-12`. |
| `release-tag` | both | none | Tag of the GitHub Release to attach the files to, [attested](#build-attestations) first. Empty: artifacts only, and nothing is attested. |
| `build-deps` | cargo | `{}` | Distro packages the build needs, per distro, in the shape of `runtime-deps`. Names only. |
| `build-command` | cargo | `cargo build --release --locked` | The command that builds the app, run with bash in `working-directory`. |
| `build-artifact` | cargo | none | Name of an artifact of the same run that the build needs, downloaded before `build-command`. See [Files from an earlier job](#files-from-an-earlier-job). |
| `build-artifact-path` | cargo | `.` | Where `build-artifact` is put, relative to `working-directory`. |
| `cargo-package` | cargo | `app` | The crate that carries the packaging metadata, when the repository is a workspace and the crate is not named like the package. |
| `plugins` | cargo | none | The plugins that become packages of their own, as a JSON list. See [Plugins as packages](#plugins-as-packages). |
| `plugins-dir` | cargo | none | With `plugins`: the directory the installed app looks for its plugins in, such as `/usr/lib/rick/plugins`. |
| `smoke-command` | both | none | A command of the app's that the smoke test runs as well, with bash in `working-directory`. See [A smoke test of the app's own](#a-smoke-test-of-the-apps-own). |
| `bundle-dir` | cargo | none | A folder the build lays out, with the binary at its top level and what belongs beside it. The tarball is made from it. Without it the binary alone is the bundle. |
| `working-directory` | both | `.` | Directory of the app in the calling repository. The other paths are relative to it. |
| `maintainer` | prebuilt | the repository's owner | The package's maintainer field. With an `arch` entry in `runtime-deps` it is needed, as `Name <address>`. |
| `runner-x64` | both | by the caller's owner, see [Runners](#runners) | Runner label for the x86-64 jobs, and for the two small jobs that plan the matrix and attach to the release. |
| `runner-arm64` | both | by the caller's owner, see [Runners](#runners) | Runner label for the arm64 jobs. |

### Dependencies per distro

`runtime-deps` and `build-deps` are JSON objects. A key is a distro (`debian`, `ubuntu`, `fedora`) or one target id (`ubuntu-24.04`); a target gets the list of its distro and the list of its own id. A key that matches no target fails the call, so a typo or a target that has been dropped does not pass silently. `runtime-deps` has one more key, `arch`, which is no target: see [An AUR package](#an-aur-package).

```json
{
  "debian": ["gstreamer1.0-plugins-good"],
  "ubuntu": ["gstreamer1.0-plugins-good"],
  "ubuntu-24.04": ["libfoo1t64 (>= 1.2)"],
  "fedora": ["gstreamer1-plugins-good", "foo-libs >= 1.2"]
}
```

Runtime dependencies are written the way the format writes them: `name (>= 1.2)` for deb, `name >= 1.2` for rpm.

### Leaving targets out

`exclude: debian-12` builds everything but Debian 12. That is how an app whose library floor is above a target's skips it.

## A cargo build

The job installs the compiler and the `build-deps`, installs the Rust toolchain with rustup (the one `rust-toolchain.toml` pins, or stable), runs `build-command`, then packages with [`cargo-deb`](https://github.com/kornelski/cargo-deb) or [`cargo-generate-rpm`](https://github.com/cat-in-136/cargo-generate-rpm).

**The packaging metadata lives in the app's `Cargo.toml`**: which files go where, the dependencies that hold for every distro, the maintainer, the description. For a single binary with a desktop entry and an icon:

```toml
[package.metadata.deb]
depends = "$auto"
assets = [
  ["target/release/rick", "usr/bin/", "755"],
  ["packaging/linux/rick.desktop", "usr/share/applications/", "644"],
  ["assets/icons/linux/hicolor/scalable/apps/rick.svg", "usr/share/icons/hicolor/scalable/apps/", "644"],
]

[package.metadata.generate-rpm]
assets = [
  { source = "target/release/rick", dest = "/usr/bin/rick", mode = "755" },
  { source = "packaging/linux/rick.desktop", dest = "/usr/share/applications/rick.desktop", mode = "644" },
  { source = "assets/icons/linux/hicolor/scalable/apps/rick.svg", dest = "/usr/share/icons/hicolor/scalable/apps/rick.svg", mode = "644" },
]
```

What the call adds to that:

- **Version.** The package version is the call's `version`, whatever `Cargo.toml` says. `1.2.3-rc1` becomes `1.2.3~rc1`, which sorts before `1.2.3`. The deb has no revision suffix, so a plugin's `Depends: rick (= 1.2.3)` matches; the rpm's release is `1` unless the metadata sets one.
- **Library dependencies** are found per distro by the tools themselves (`$auto` in cargo-deb, `find-requires` in cargo-generate-rpm), because the build runs in the distro's own image.
- **`runtime-deps`** of the call are added to the dependencies of the metadata, for what the tools cannot see, such as plug-ins loaded at run time.

The package the tools produce has to be named like `app`; the job fails if it is not.

Two things to know about the tools:

- They build with the app's own toolchain, so a toolchain too old for them fails here.
- `cargo-generate-rpm` has no symlinks. An app that keeps its binary in a folder of its own, such as `/usr/lib/<app>/`, puts a small launcher script in `/usr/bin` instead of a link. `tests/fixture-app` shows that layout for both formats.

### A build that is more than `cargo build`

`build-command` is any command: a script of the app's repository that builds, fetches what the app bundles, and lays out a folder. It runs inside the container as root, with these variables set:

| Variable | Example |
| --- | --- |
| `TREBUCHET_TARGET` | `ubuntu-24.04` |
| `TREBUCHET_FORMAT` | `deb` |
| `TREBUCHET_ARCH` | `x86_64` or `aarch64` |
| `TREBUCHET_VERSION` | `1.2.3` |
| `TREBUCHET_TARBALL` | `true` in the one job per architecture whose build also becomes the tarball, `false` in the others |
| `TREBUCHET_DIST` | the folder for the release, which the job uploads, see [Files the build adds](#files-the-build-adds) |
| `TREBUCHET_SMOKE_FILES` | the folder for what only the smoke test needs, see [Files for the smoke test only](#files-for-the-smoke-test-only) |

If the build lays out a folder, name it in `bundle-dir`: the tarball is made from that folder, and the app's `Cargo.toml` assets point into it.

### Files the build adds

The package and the tarball are written to the folder `TREBUCHET_DIST` names, and the job uploads that folder whole. A build command may put files of its own there. They travel with the package: into the job's artifact, to the smoke test, and with `release-tag` onto the release, attested like the package. Trebuchet passes them along and does not look at them.

This is the folder for the release: every file in it is a release file. A file that only the smoke test needs goes into [the other folder](#files-for-the-smoke-test-only).

- **Files that belong to one build.** Some files fit the build they were made with and no other, such as add-ons compiled against it. The tarball is such a build's output too, so they are added where `TREBUCHET_TARBALL` is `true`: once per architecture, from the same build as the tarball.
- **Names.** The files of every job end up side by side, in the release or wherever the caller gathers the artifacts. A name therefore says what the tarball's name says, the version and the architecture, or it is overwritten by its namesake from another job.
- **Plain files, at the top of the folder.** A folder inside it cannot be attached to a release.
- **No package or tarball of the build's own.** The smoke test expects the package, the [plugin packages](#plugins-as-packages) the call names and no other `.deb` or `.rpm` in the folder, and at most one `.tar.gz`.

```bash
if [ "$TREBUCHET_TARBALL" = true ]; then
  cp target/release/addons/*.zip "$TREBUCHET_DIST/"
fi
```

A prebuilt folder runs no build command, so it adds nothing.

### Files for the smoke test only

An app's [smoke command](#a-smoke-test-of-the-apps-own) may need files from the build that are not release files: a test program compiled with the build, a sample for it to open. They go into a second folder, which `TREBUCHET_SMOKE_FILES` names:

```bash
cp target/release/examples/open_check samples/one.pdf "$TREBUCHET_SMOKE_FILES/"
```

- **Where they go.** The job uploads the folder as an artifact of its own, and the smoke test of the same target and architecture downloads it. The smoke command finds the files in the folder `TREBUCHET_SMOKE_FILES` names there.
- **Where they do not go.** The job that attests and attaches takes the folders for the release and never this one. Nothing in it gets an attestation, reaches a release, or is in the artifacts under [What comes out](#what-comes-out).
- **Any name.** Every job has its own folder and its own smoke test, so a name does not have to say the target or the architecture.
- **Any job.** The tarball's job or another. A build that puts nothing there uploads nothing.
- **File modes are lost**, as in every artifact. A program arrives without its executable bit: the smoke command sets it again, or the build puts one tar file there.

Both folders are there, and empty, when the build command starts. A prebuilt folder runs no build command, so it fills neither.

### Files from an earlier job

Some files are made once for a release and belong in every package: a generated list of third-party licences, for one. A job of the caller makes them and uploads them as an artifact; the call names the artifact in `build-artifact`, and every build job downloads it before it runs `build-command`:

```yaml
jobs:
  licenses:
    runs-on: ubuntu-24.04
    steps:
      # ... generate THIRD-PARTY-LICENSES.md and third-party.json ...
      - uses: actions/upload-artifact@v7
        with:
          name: third-party-licenses
          path: |
            THIRD-PARTY-LICENSES.md
            third-party.json
  linux:
    needs: licenses
    uses: Open-Breach/trebuchet/.github/workflows/linux-packages.yml@main
    with:
      app: rick
      version: 1.2.3
      build-artifact: third-party-licenses
```

The files land in `working-directory`, or in the folder under it that `build-artifact-path` names. From there the build command copies them into the bundle, or the `Cargo.toml` assets name them directly. An artifact does not keep file modes, so a file that has to be executable is made so by the build command.

A prebuilt folder needs none of this: it is an artifact already and brings its files itself.

## Plugins as packages

An app with plugins can split into several packages from one build (spec, 4.3). The main package carries the binary and the plugins the app counts as part of every install. Every other plugin becomes a package of its own, `<app>-plugin-<id>`, which a user installs by name. Which plugins those are is the app's decision, and the call names them:

```yaml
    with:
      app: rick
      version: 1.2.3
      plugins-dir: /usr/lib/rick/plugins
      plugins: |
        [
          { "id": "git", "summary": "Git status and actions for Rick", "files": "target/release/plugin-packages/git" },
          {
            "id": "zfs", "summary": "ZFS datasets and snapshots for Rick", "files": "target/release/plugin-packages/zfs",
            "runtime-deps": { "debian": ["zfsutils-linux"], "ubuntu": ["zfsutils-linux"] }
          }
        ]
```

| Key | Meaning |
| --- | --- |
| `id` | The plugin's id. The package is named `<app>-plugin-<id>`, so: lowercase letters, digits, `+`, `-`, `.`. |
| `summary` | One line: the package's description as `apt show` and `dnf info` print it. |
| `files` | The folder the build lays out for the plugin, relative to `working-directory`. It is installed whole as `<plugins-dir>/<id>/`. |
| `runtime-deps` | Optional. What this plugin needs beyond the app, per distro or target, [in the shape of the input of that name](#dependencies-per-distro). |
| `app-min` | Optional. The first release of the app the plugin works with, `X.Y.Z`, not above the call's `version`. Without it the plugin fits only the build it was made with. |

What comes of it, in every build job:

- **One package per plugin**, a `.deb` or an `.rpm`, made with [`nfpm`](https://nfpm.goreleaser.com) from the folder as the build left it. A file that can be run is installed with mode 755, every other with 644. The package owns its folder, so removing it leaves nothing behind.
- **Tied to the app.** Without `app-min` a plugin package depends on the main package in exactly the version of the call, `Depends: rick (= 1.2.3)` or `Requires: rick = 1.2.3`. Such a plugin is built with one build of the app and fits no other; the package manager keeps the two together, installs the app with a plugin, moves both in an upgrade and refuses a plugin of another version. With `app-min` it depends on that release or any later one, `Depends: rick (>= 1.2.0~)` or `Requires: rick >= 1.2.0~`, so the plugin and the app can be updated each by itself. The tilde lets the release's own pre-releases in. There is no upper bound: an app that can no longer load an old plugin has to say so itself. Every plugin package has the version of the call, with `app-min` or without.
- **A meta package, `<app>-plugins`**, that depends on every plugin package in the same version and holds no file.
- **Maintainer, licence and home page** are the main package's: from `package.metadata.deb.maintainer` or the first author, `license`, and `homepage` or `repository` of the crate that carries the packaging metadata.

What the app has to do:

- **Lay the folders out in the build command**, in every job, not only where the build is also the tarball: every target gets its own plugin packages, linked against its own libraries.
- **Keep them out of the main package.** A plugin's folder belongs to its package alone. The smoke test fails when the main package already installs `<plugins-dir>/<id>`.
- **No symbolic links** in a plugin's folder.

The packages are named like the main one and travel with it: into the job's artifact, through the smoke test, and with `release-tag` onto the release, attested. The publisher puts them into the same repositories, once plugins are switched on there ([`publisher.md`](publisher.md)).

A plugin package is for an install from a deb or an rpm. An app that also offers its plugins as downloads for its archives attaches those files itself ([Files the build adds](#files-the-build-adds), and [`registry.md`](registry.md)).

`plugins` is for a cargo build. A prebuilt folder is one package.

## An AUR package

Arch gets an app from the AUR, as `<app>-bin`: the release's tarball, repackaged by the publisher ([`aur.md`](aur.md)). An app asks for it with one more key in `runtime-deps`, `arch`, which holds the Arch names of its runtime dependencies:

```yaml
    with:
      app: rick
      version: 1.2.3
      runtime-deps: |
        {
          "debian": ["libgtk-4-1"],
          "fedora": ["gtk4"],
          "arch": ["glibc", "libgcc", "gtk4>=4.14", "hicolor-icon-theme"]
        }
```

- **The names are Arch's**, as `pacman -S` takes them, with a version where one is needed: `gtk4>=4.14`. A name that is no Arch package name fails the call in its first job. Whether Arch has a package of that name is not checked here: look each one up on <https://archlinux.org/packages/>.
- **The list is the whole list.** The package is the tarball, which declares nothing, and nothing is detected. An app without dependencies writes `"arch": []`.
- **An app whose tarball ships icons** lists `hicolor-icon-theme`.
- **No build runs for Arch.** No target is added and no package is built. The two jobs that make the tarballs each write `<app>-<version>-linux-<arch>.aur.json` beside theirs: the dependencies, the tarball's name, size and SHA-256, and the description, the licence, the home page and the maintainer of the crate with the packaging metadata. [`aur.md`](aur.md) has the file's shape and where each field comes from.
- **The files travel with the tarballs**: into the jobs' artifacts, and with `release-tag` onto the release, attested. The publisher finds them there.
- **Without the key** nothing is written, and the app has no AUR package.

A prebuilt folder asks the same way. It has no crate, so the description and the maintainer are the call's, and the call's `maintainer` has to be there as `Name <address>`. Its package names `Apache-2.0` as the licence, always ([`aur.md`](aur.md)).

## A smoke test of the app's own

The workflow's smoke test knows what every app has: a package that installs, a binary that answers `--version`, a desktop entry. What only the app knows, that its plugins load or that it opens a file, goes into a command of the app's, named in `smoke-command`:

```yaml
    with:
      app: rick
      version: 1.2.3
      smoke-command: .github/scripts/linux-smoke.sh
```

It runs with bash, as root, in the fresh container of the target's image, in `working-directory` of a checkout of the calling repository. It runs after the package is installed with nothing but its declared dependencies, and before anything else is installed, so a library the package forgot to ask for fails the command the way it would fail on a user's machine. Where the target also built the tarball, the command runs a second time for the unpacked tarball. Where the call names [plugins](#plugins-as-packages), it runs once more at the end, after their packages are installed on top of the main one: that is where an app checks that its plugins load from where the packages put them. A command that fails fails the job, and nothing is attached to a release.

| Variable | Meaning |
| --- | --- |
| `TREBUCHET_SMOKE` | `package`: the package is installed and the binary is on the `PATH`. `tarball`: the tarball is unpacked. `plugins`: the plugin packages are installed as well; only for a call that names plugins. |
| `TREBUCHET_SMOKE_DIR` | For the tarball, the unpacked folder with the binary at its top level. Empty for the package. |
| `TREBUCHET_DIST` | The build job's folder for the release: the package, the tarball where the target built one, and [what the build added](#files-the-build-adds). |
| `TREBUCHET_SMOKE_FILES` | The build job's folder [for this test only](#files-for-the-smoke-test-only). Empty where the build put nothing there. |
| `TREBUCHET_TARGET`, `TREBUCHET_FORMAT`, `TREBUCHET_ARCH`, `TREBUCHET_VERSION` | As for the build command. |

Three limits to know:

- **The container is not quite empty.** `git` is installed before the package, for the checkouts, and with it the libraries git needs. A dependency on one of those is not noticed.
- **The tarball is tested with the package installed.** The tarball declares no dependencies; the package brought the libraries.
- **What the command installs, it installs for itself.** A tool the command needs, it installs after the checks that should notice a missing library.

A file the command needs from the build and that is not a release file, such as a test program compiled with it, reaches it through [`TREBUCHET_SMOKE_FILES`](#files-for-the-smoke-test-only). It is not attested and stays off the release.

`tests/fixture-app/smoke.sh` is such a command.

## A prebuilt folder

For an app that is built elsewhere in the same run, such as a Flutter build. A job of the caller uploads the folder as an artifact; the call names it:

```yaml
jobs:
  build:
    runs-on: ubuntu-24.04
    steps:
      # ... build, leaving the app in build/bundle/ ...
      - uses: actions/upload-artifact@v7
        with:
          name: bundle
          path: build/bundle/
  linux:
    needs: build
    uses: Open-Breach/trebuchet/.github/workflows/linux-packages.yml@main
    with:
      app: example
      version: 1.2.3
      description: An example app
      build: prebuilt
      artifact: bundle
      runtime-deps: |
        { "debian": ["libgtk-3-0"], "ubuntu": ["libgtk-3-0t64"], "fedora": ["gtk3"] }
```

The folder has the binary at its top level. [`nfpm`](https://nfpm.goreleaser.com) wraps it: the folder goes to `/opt/<app>/`, with a link to its binary in `/usr/bin/`, the desktop entry in `/usr/share/applications/` and the icon under `/usr/share/icons/hicolor/`. Nothing is detected: `runtime-deps` is the whole list of dependencies. A licence text the package has to carry goes into the folder.

An artifact does not keep file modes. The workflow makes the binary executable again; a folder that needs more modes kept is uploaded as a single `.tar` file inside the artifact, which the workflow unpacks.

A prebuilt folder is built once, so the same binary goes into every target's package. It has to run on the oldest of them.

## What comes out

One artifact per target and architecture, named `linux_<app>_<target>_<arch>`, with these files, and with [what the build added](#files-the-build-adds):

| File | Example |
| --- | --- |
| deb | `rick_1.2.3_ubuntu-24.04_amd64.deb` |
| rpm | `rick-1.2.3-1.fedora-45.x86_64.rpm` |
| tarball | `rick-1.2.3-linux-x64.tar.gz`, `rick-1.2.3-linux-arm64.tar.gz` |
| a plugin's package | `rick-plugin-git_1.2.3_ubuntu-24.04_amd64.deb`, `rick-plugin-git-1.2.3-1.fedora-45.x86_64.rpm` |
| the meta package | `rick-plugins_1.2.3_ubuntu-24.04_amd64.deb`, `rick-plugins-1.2.3-1.fedora-45.x86_64.rpm` |
| the details for [an AUR package](#an-aur-package), beside each tarball | `rick-1.2.3-linux-x64.aur.json`, `rick-1.2.3-linux-arm64.aur.json` |

The package names carry the target, which is how the publisher finds the suite or repository a file belongs to ([`repositories.md`](repositories.md)).

A build that put files aside [for its smoke test](#files-for-the-smoke-test-only) uploads a second artifact, `linux-smoke_<app>_<target>_<arch>`. It is the test's and holds no release file. A caller that gathers the packages itself takes `linux_<app>_*`, which does not match it.

### The tarball

One per architecture, built by the first target of `targets.json` that the call does not exclude. The list starts with the oldest base, so the tarball links against the oldest glibc of the set.

```
rick-1.2.3-linux-x64/
  rick                              the binary, and whatever bundle-dir holds beside it
  share/applications/rick.desktop   from desktop-file
  share/icons/hicolor/...           from icon
```

Copying `share/` into `~/.local/share/` installs the desktop entry and the icons.

## The release

With `release-tag`, the last job attaches every file of the builds' folders for the release to that release of the calling repository: the packages, the tarballs, the details for an AUR package and what the builds added. The folders [for the smoke tests](#files-for-the-smoke-test-only) are not downloaded by it, so nothing of them is attached.

- A release that exists for the tag, draft or published, gets the files. A file of the same name is replaced, so a re-run repairs a failed one.
- Where there is no release yet, a **draft** is created for the tag on the run's commit. Publishing it, with its title and notes, is the caller's step, once all of its platforms are attached.

The calling job needs `permissions: contents: write` for this. Nothing is attached unless every smoke test passed.

After the release is published, the app's workflow tells Trebuchet to publish the packages (spec, section 3, release flow).

### Build attestations

Before the files are attached, the same job attests them (spec, decision 10 and section 3, *Build attestations*). A build attestation is a record, signed by GitHub and kept with the calling repository, that says which workflow built a file, in which repository and from which commit. Nobody holds a key for it.

- **What is attested**: every file that is attached, and no other. The debs, the rpms, the tarballs, the details for [an AUR package](#an-aur-package), and [what the builds added](#files-the-build-adds). Nothing a build put aside [for its smoke test](#files-for-the-smoke-test-only).
- **When**: with `release-tag` only. A run without it, such as this repository's own test, attests nothing.
- **Permissions**: the job needs `id-token: write` and `attestations: write`. A called workflow cannot give itself more than its caller has, so the calling job grants both, beside `contents: write`, as in the [call above](#calling-it). For a public repository a call with `release-tag` and without them fails in the attest step, before anything is attached.
- **A private repository is skipped.** GitHub offers attestations to private repositories on its Enterprise Cloud plan only. The job asks GitHub's API for the calling repository's own record, with the job's token, and attests where its `visibility` is `public`. Where it is `private` or `internal`, the step is skipped with a line in the job summary, and the files are attached without an attestation. No input says which, and no app is named.
- **The step** is [`actions/attest`](https://github.com/actions/attest) with the files as its `subject-path`.

To verify a file, with the [GitHub CLI](https://cli.github.com):

```sh
gh attestation verify rick_1.2.3_ubuntu-24.04_amd64.deb --owner Open-Breach --signer-repo Open-Breach/trebuchet
```

The attestation is kept with the app's repository, which `--owner` covers. Its signer is this repository's workflow, whichever app called it, so `--signer-repo` names this repository.

## Runners

The jobs of a reusable workflow run in the repository that calls it, and that repository's owner decides where:

| Calling repository | x86-64 | arm64 |
| --- | --- | --- |
| belongs to Open-Breach | `depot-ubuntu-24.04-8` | `depot-ubuntu-24.04-arm-16` |
| belongs to anyone else | `ubuntu-24.04` | `ubuntu-24.04-arm` |

The first row is [Depot](https://depot.dev), under the labels Open-Breach's other repositories use; Depot has to be enabled for the calling repository. The second row is GitHub's own runners, so a fork of an app builds without waiting for a runner it does not have.

Two things override the table, the first for a repository and the second for one call:

- the calling repository's variables `RUNNER_LINUX_X64` and `RUNNER_LINUX_ARM64`, or the organisation's;
- the inputs `runner-x64` and `runner-arm64`:

```yaml
    with:
      runner-x64: ubuntu-24.04
      runner-arm64: ubuntu-24.04-arm
```

An input wins over a variable, and a variable over the table. An input that is passed but empty fails the call in its first job.

## Testing a change

`.github/workflows/linux-packages-test.yml` calls the workflow with the app under `tests/fixture-app`, once as a cargo build with every input and once as a prebuilt folder with few. The cargo build names two plugins: every smoke test installs their packages on top of the main one, and the smoke command finds each in its folder and none of them before. The cargo build adds a file to the uploaded folder in the tarball's job, and its smoke command checks that the file is there and in no other job. Every build of it also puts a file aside for the smoke test: the smoke command checks that it arrived in the test's folder and not among the files for the release, and a last job gathers the artifacts as a release would and fails if anything but a package, a tarball or an added file is among them. Both calls also ask for an AUR package: a job after each checks that the details of both architectures are among the artifacts and describe the tarballs of their own jobs, from the crate for the cargo build and from the call for the prebuilt folder. It runs when the workflow, its scripts, `targets.json` or the fixture change, and by hand from the Actions tab. It needs no secret and attaches nothing.

The test names no runners, so in a fork it runs on GitHub's runners by the rule above, with nothing to set.

The test names no release tag, so it attaches and attests nothing: the attest step first runs in an app's release. What decides between attesting and skipping, `attestable.sh`, has a test of its own under `tests/`.

`tests/test-plugin-packages.sh` runs the script that makes the plugin packages, `plugins.sh`, for three plugins and four versions of a fixture, puts them into signed repositories beside the app's packages, and lets apt and dnf install a plugin by name in a clean container of every target: the plugin brings the app in its own version, a plugin of another version than the app is refused, an upgrade moves both, a plugin with an `app-min` is installed beside an older app, the meta package brings them all, and removing the app takes them along.

The scripts are in `.github/scripts/linux-packages/` and run in any container of a target's image; `prepare.sh` holds the pinned versions of cargo-deb and cargo-generate-rpm, `nfpm.sh` that of nfpm.
