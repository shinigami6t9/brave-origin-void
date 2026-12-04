# Brave Origin XBPS repository automation

This project repackages Brave's official stable Brave Origin DEB as an XBPS package for **Void Linux glibc x86_64**, then publishes a signed XBPS repository using GitHub Pages.

It does not compile Chromium. Three scripts separate the stages:

1. `scripts/check-update.sh` checks Brave's official version feed and compares the expected XBPS package version with the version already published on Pages. It writes `update_available=true|false` to `$GITHUB_OUTPUT` when run in Actions.
2. `scripts/build-package.sh` downloads the official DEB, obtains XDEB and Void's static XBPS utilities, then creates an unsigned XBPS package. It also performs the GTK-only post-extraction adjustments and validates that no `qt5-*` or `qt6-*` package dependency remains.
3. `scripts/deploy-repository.sh` reads the built package, signs it with the existing `XBPS_PRIVATE_KEY_B64` secret, constructs the static Pages directory, and writes version/key/build metadata. The GitHub `deploy-pages` action performs the actual Pages upload.

The GitHub workflow runs the first script on schedule or manual dispatch. The build and deploy-preparation scripts run only when the checker reports an update (or `force=true`).

## Repository files

```text
.github/workflows/update.yml
scripts/check-update.sh
scripts/build-package.sh
scripts/deploy-repository.sh
```

## GitHub setup

Keep your existing public repository and Pages setup. Replace/add the files above in the repository root. Keep the existing repository URL in Void Linux:

```ini
repository=https://OWNER.github.io/REPOSITORY/repo
```

Keep the existing repository secret:

- `XBPS_PRIVATE_KEY_B64` — single-line Base64 of the same PEM RSA private key you used before.

Do not rotate the key. Reusing it keeps the same XBPS public-key fingerprint, so existing Void clients do not need to trust a new repository key.

The Pages base URL is derived from the GitHub owner and repository name. This assumes the default `OWNER.github.io/REPOSITORY/` project-pages URL, as used by the existing setup.

In **Settings → Pages → Build and deployment**, keep **Source: GitHub Actions**.

## First migration run

The checker compares both upstream release version and `package-version.txt`. Since older versions of this project only published `version.txt`, the missing `package-version.txt` intentionally triggers one migration build.

Run **Actions → Update Brave Origin XBPS repository → Run workflow** with `force=true` for the first migration. Subsequent scheduled runs skip building and deploying when the published package version matches the expected version.

`PACKAGE_REVISION` is set in `.github/workflows/update.yml` and currently defaults to `2`. Bump it (for example, to `3`) whenever you change the package contents or dependencies without an upstream Brave version change. That makes XBPS see the new package as an upgrade.

## Local build test

On Void Linux glibc x86_64, install the build prerequisites:

```sh
sudo xbps-install -S binutils curl tar xbps xz coreutils grep sed
```

Then run:

```sh
bash scripts/build-package.sh 1.100.62
```

The unsigned package is written under:

```text
.build/brave-origin/xdeb-root/binpkgs/
```

Inspect its dependencies:

```sh
xbps-query -R -x \
  --repository="$PWD/.build/brave-origin/xdeb-root/binpkgs" \
  brave-origin
```

Install it locally for testing:

```sh
sudo xbps-install -R \
  "$PWD/.build/brave-origin/xdeb-root/binpkgs" \
  brave-origin
```

The local build script does not sign or deploy anything. `deploy-repository.sh` is intended for the GitHub runner and requires the GitHub secret.

## Build behavior

- Brave version feed: `https://versions.brave.com/latest/origin-release-linux-x64.version`
- Brave DEB: `https://github.com/brave/brave-browser/releases/download/v<VERSION>/brave-origin_<VERSION>_amd64.deb`
- XDEB: current upstream script at `https://raw.githubusercontent.com/xdeb-org/xdeb/master/xdeb`; the builder verifies support for `--post-extract` before proceeding.
- XBPS build tools: Void's statically linked x86_64-musl utility bundle. These are build utilities only; the produced package architecture is `x86_64` for glibc Void.
- XDEB flags: `-SedF` (sync shlibs, remove empty directories, resolve ELF dependencies, disable the automatic conflict fixer).
- GTK-only: removes `libqt5_shim.so` and `libqt6_shim.so` before XDEB scans ELF dependencies. It fails the build if the generated XBPS metadata still pulls Qt 5/6 packages.
- Explicit helper dependencies: `bash`, `coreutils`, and `xdg-utils`.

XDEB resolves direct ELF `DT_NEEDED` libraries through Void's `common/shlibs`. It cannot find every dynamically loaded integration; any additional runtime requirements should be added only after testing.

## Pages output

```text
site/
├── index.html
├── version.txt
├── package-version.txt
├── repo-key.txt
├── build-info.txt
└── repo/
    ├── x86_64-repodata
    ├── brave-origin-<version>_<revision>.x86_64.xbps
    └── package signature files
```

The repository index and package archive are signed with the same RSA key. XBPS requires remotely hosted repositories and packages to be signed. See the [Void Linux signing guide](https://docs.voidlinux.org/xbps/repositories/signing.html).

## Security notes

- Do not put the private key in the repository, a normal workflow artifact, or the Pages tree.
- The check job has no signing secret. Only the build-and-prepare job receives `XBPS_PRIVATE_KEY_B64`.
- The workflow is triggered by schedule/manual dispatch, not untrusted pull requests.
- Review XDEB and the post-extraction logic before installing the repository on a machine. XBPS packages install files with system privileges.
