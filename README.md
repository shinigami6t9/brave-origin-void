# Brave Origin XBPS repository (Void Linux)

This project automatically repackages Brave's **official stable Brave Origin DEB** as an XBPS package and publishes a signed x86_64 repository using GitHub Pages.

It does **not** compile Chromium. On each scheduled run, GitHub Actions checks Brave's public version feed. If the version changed, it downloads the matching official DEB, repackages its installed files with `xbps-create`, signs the package and repository with your RSA key, and deploys the repository to GitHub Pages.

## What it supports

- Void Linux **glibc x86_64** only (this initial workflow is not for musl or aarch64).
- Stable Brave Origin release channel.
- Automatic checks every six hours, plus manual runs.
- A single current package retained in the published repository.
- XBPS package installation and upgrades through normal `xbps-install` operations.

The upstream version feed is:

`https://versions.brave.com/latest/origin-release-linux-x64.version`

The matching Debian package is downloaded from Brave's official GitHub release assets:

`https://github.com/brave/brave-browser/releases/download/v<VERSION>/brave-origin_<VERSION>_amd64.deb`

## 1. Create your GitHub repository

1. Create a **public** GitHub repository, for example `brave-origin-void`.
2. Upload the files in this project, keeping the `.github/workflows/update.yml` path.
3. In **Settings → Pages → Build and deployment**, set **Source** to **GitHub Actions**.

GitHub Pages is used as a static host for the XBPS repository. The workflow needs Pages enabled before its first deployment.

## 2. Create an XBPS repository signing key

XBPS remote repositories require an RSA private key in PEM format. Generate a dedicated key on your own machine:

```sh
openssl genrsa -traditional -out xbps-private.pem 4096
```

Do not commit this file, upload it as a normal workflow artifact, or publish it on Pages.

Encode it as one line:

```sh
base64 < xbps-private.pem | tr -d '\n'
```

In GitHub, open **Settings → Secrets and variables → Actions → New repository secret**:

- Name: `XBPS_PRIVATE_KEY_B64`
- Value: the one-line Base64 output above

After saving the secret, keep a secure backup of the private key. Remove the temporary local copy when you have safely backed it up:

```sh
rm -f xbps-private.pem
```

The workflow uses the same key on every run. If you lose or rotate it, clients will need to trust the new repository key.

## 3. Run the first build

Open **Actions → Build Brave Origin XBPS repository → Run workflow**. Leave `force` unchecked for a normal run; check it to rebuild the current upstream version.

The first run builds the package and deploys the `site/` directory to GitHub Pages. Later scheduled runs compare Brave's current upstream version with the deployed `version.txt` and skip work when there is no new release.

The Actions log prints build status. The deployed site also exposes `version.txt` and `repo-key.txt`.

## 4. Add the repository to Void Linux

After the first workflow run succeeds, replace `OWNER` and `brave-origin-void` below with your GitHub account and repository name:

```sh
sudo install -d -m 0755 /etc/xbps.d
printf '%s\n' 'repository=https://OWNER.github.io/brave-origin-void/repo' \
  | sudo tee /etc/xbps.d/20-brave-origin.conf
```

Then synchronize the repository:

```sh
sudo xbps-install -S
```

On the first sync, XBPS may ask whether to trust the repository's signing key. Compare the fingerprint shown by XBPS with the public-key details printed in the successful GitHub Actions build log (and published in `repo-key.txt`) at:

`https://OWNER.github.io/brave-origin-void/repo-key.txt`

Only accept the key if the fingerprints match and you trust the repository owner. Then install Brave Origin:

```sh
sudo xbps-install brave-origin
```

Future updates arrive with your regular system upgrade:

```sh
sudo xbps-install -Syu
```

## 5. Manual rebuild

You can trigger the same workflow from the Actions tab. Set `force` to `true` to rebuild and redeploy even if the upstream version has not changed.

## Security notes

- The workflow only runs on a schedule or manual dispatch; it does not run untrusted pull-request code with the signing secret.
- The private RSA key is read from the GitHub Actions secret and is never copied into the Pages site.
- The package is repackaged from Brave's official DEB; this project does not patch or compile the browser.
- Review the workflow and shell script before adding the repository to a machine. A custom XBPS repository can install packages as root.
- GitHub Pages is a static file host, not a package manager. XBPS verifies signatures and handles package version selection on your Void system.

## How it works

1. Read Brave's official `origin-release-linux-x64.version` feed.
2. Download the matching `brave-origin_<VERSION>_amd64.deb` from Brave's official GitHub release.
3. Extract the DEB payload and validate its package name, version, architecture and expected files.
4. Set package ownership and Chromium's `chrome-sandbox` set-user-ID mode.
5. Create `brave-origin-<VERSION>_1` with `xbps-create` using Void's static XBPS tools.
6. Add the package to the XBPS index, initialize the repository signing metadata, and sign the package with `xbps-rindex`.
7. Deploy the repository index and signed package using GitHub Pages.

## References

- [Brave Origin for Linux](https://brave.com/origin/linux/)
- [Brave Browser & Origin version feed](https://versions.brave.com/)
- [Void Linux: signing repositories](https://docs.voidlinux.org/xbps/repositories/signing.html)
- [XBPS `xbps-create` manual](https://man.voidlinux.org/xbps-create.1)
- [XBPS `xbps-rindex` manual](https://man.voidlinux.org/xbps-rindex.1)
