#!/usr/bin/env bash
set -Eeuo pipefail

: "${VERSION:?VERSION must be set by the workflow}"
: "${XBPS_PRIVATE_KEY_B64:?Set the XBPS_PRIVATE_KEY_B64 GitHub Actions secret}"

if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    echo "Invalid Brave Origin version: $VERSION" >&2
    exit 1
fi

readonly ARCH="x86_64"
readonly DEB_ARCH="amd64"
readonly DEB_URL="https://github.com/brave/brave-browser/releases/download/v${VERSION}/brave-origin_${VERSION}_${DEB_ARCH}.deb"
readonly XBPS_STATIC_URL="https://repo-default.voidlinux.org/static/xbps-static-latest.x86_64-musl.tar.xz"
readonly DEPENDS="alsa-lib at-spi2-core cairo cups dbus expat glib gtk+3 libX11 libXcomposite libXdamage libXext libXfixes libXrandr libXScrnSaver libdrm libxcb libxkbcommon mesa nspr nss pango xdg-utils"
readonly SIGNEDBY="${XBPS_SIGNEDBY:-Brave Origin Void repository}"
readonly ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SITE_DIR="$ROOT_DIR/site"
readonly REPO_DIR="$SITE_DIR/repo"
readonly WORK_DIR="${RUNNER_TEMP:-/tmp}/brave-origin-xbps-build"
readonly KEY_FILE="$WORK_DIR/xbps-private.pem"

rm -rf "$WORK_DIR" "$SITE_DIR"
mkdir -p "$WORK_DIR/xbps-static" "$WORK_DIR/payload" "$REPO_DIR"

# Install only the utilities required to unpack the official DEB and the
# official Void static-XBPS tool bundle.
sudo apt-get update
sudo apt-get install --yes --no-install-recommends ca-certificates curl dpkg xz-utils

# XBPS accepts PEM-encoded RSA keys. Keep the private key outside the site
# directory so it can never be uploaded to GitHub Pages.
if ! printf '%s' "$XBPS_PRIVATE_KEY_B64" \
    | tr -d '[:space:]' \
    | base64 --decode > "$KEY_FILE"; then
    echo "ERROR: Invalid XBPS_PRIVATE_KEY_B64 secret." >&2
    echo "Generate it using: base64 < xbps-private.pem | tr -d '\\n'" >&2
    exit 1
fi
chmod 600 "$KEY_FILE"
if ! grep -q -- 'BEGIN RSA PRIVATE KEY\|BEGIN PRIVATE KEY' "$KEY_FILE"; then
    echo "The signing secret does not decode to a PEM private key." >&2
    exit 1
fi

# Use Void's statically linked XBPS tools; no Void chroot or Chromium build is
# required because Brave publishes a prebuilt DEB for this exact release.
curl --fail --silent --show-error --location --retry 3 \
    "$XBPS_STATIC_URL" -o "$WORK_DIR/xbps-static.tar.xz"
tar -xJf "$WORK_DIR/xbps-static.tar.xz" -C "$WORK_DIR/xbps-static"
XBPS_CREATE="$(find "$WORK_DIR/xbps-static" \( -type f -o -type l \) -name xbps-create -print -quit)"
XBPS_RINDEX="$(find "$WORK_DIR/xbps-static" \( -type f -o -type l \) -name xbps-rindex -print -quit)"
XBPS_QUERY="$(find "$WORK_DIR/xbps-static" \( -type f -o -type l \) -name xbps-query -print -quit)"
if [[ -z "$XBPS_CREATE" || -z "$XBPS_RINDEX" || -z "$XBPS_QUERY" ]]; then
    echo "Could not find xbps-create, xbps-rindex and xbps-query in the static XBPS archive." >&2
    exit 1
fi
chmod +x "$XBPS_CREATE" "$XBPS_RINDEX" "$XBPS_QUERY"
export XBPS_ARCH="$ARCH"

# Fetch and validate the exact upstream Brave Origin DEB.
curl --fail --silent --show-error --location --retry 3 \
    "$DEB_URL" -o "$WORK_DIR/brave-origin.deb"
package_name="$(dpkg-deb -f "$WORK_DIR/brave-origin.deb" Package)"
package_version="$(dpkg-deb -f "$WORK_DIR/brave-origin.deb" Version)"
package_arch="$(dpkg-deb -f "$WORK_DIR/brave-origin.deb" Architecture)"
[[ "$package_name" == "brave-origin" ]] || {
    echo "Unexpected DEB package name: $package_name" >&2; exit 1;
}
[[ "$package_version" == "$VERSION" ]] || {
    echo "DEB version mismatch: expected $VERSION, got $package_version" >&2; exit 1;
}
[[ "$package_arch" == "$DEB_ARCH" ]] || {
    echo "Unexpected DEB architecture: $package_arch" >&2; exit 1;
}

dpkg-deb --extract "$WORK_DIR/brave-origin.deb" "$WORK_DIR/payload"


# Validate the actual layout of the official Brave Origin DEB.
BRAVE_DIR="$WORK_DIR/payload/opt/brave.com/brave-origin"
STABLE_LAUNCHER="$WORK_DIR/payload/usr/bin/brave-origin-stable"

[[ -x "$BRAVE_DIR/brave" ]] || {
    echo "Missing Brave Origin browser binary." >&2
    exit 1
}

[[ -x "$BRAVE_DIR/brave-origin" ]] || {
    echo "Missing Brave Origin launcher under /opt." >&2
    exit 1
}

[[ -f "$BRAVE_DIR/chrome-sandbox" ]] || {
    echo "Missing chrome-sandbox." >&2
    exit 1
}

[[ -e "$STABLE_LAUNCHER" || -L "$STABLE_LAUNCHER" ]] || {
    echo "Missing upstream brave-origin-stable launcher." >&2
    exit 1
}

# Provide the generic command expected by Void Linux users.
mkdir -p "$WORK_DIR/payload/usr/bin"
ln -sfn brave-origin-stable \
    "$WORK_DIR/payload/usr/bin/brave-origin"


# Package files must be root-owned. Ensure the Chromium sandbox retains its
# required set-user-ID mode after extraction/repackaging.
sudo chown -R root:root "$WORK_DIR/payload"
sudo chmod 4755 "$WORK_DIR/payload/opt/brave.com/brave-origin/chrome-sandbox"

# Create the XBPS package. xbps-create writes the archive to the current
# directory; the DEB payload is copied as-is, preserving Brave's launcher,
# desktop entry, icons, policies and bundled libraries.
cd "$REPO_DIR"
sudo "$XBPS_CREATE" \
    --architecture "$ARCH" \
    --pkgver "brave-origin-${VERSION}_1" \
    --desc "Minimalist browser from Brave" \
    --dependencies "$DEPENDS" \
    --homepage "https://brave.com/origin/linux/" \
    --license "MPL-2.0" \
    --maintainer "Brave Origin Void packaging" \
    "$WORK_DIR/payload"

mapfile -t package_files < <(find "$REPO_DIR" -maxdepth 1 -type f -name 'brave-origin-*.xbps' -print)
if [[ "${#package_files[@]}" -ne 1 ]]; then
    echo "Expected one brave-origin XBPS archive, found ${#package_files[@]}." >&2
    exit 1
fi
package_file="${package_files[0]}"

# Return the package archive to the Actions user for indexing and publishing.
sudo chown "$(id -u):$(id -g)" "$package_file"

# Register the package first so the repository has an index. Then initialize
# its signing metadata and create the package's detached signature. XBPS keeps
# package signatures separately from the .xbps archive.
"$XBPS_RINDEX" --add "$package_file"
"$XBPS_RINDEX" --privkey "$KEY_FILE" --sign --signedby "$SIGNEDBY" "$REPO_DIR"
"$XBPS_RINDEX" --privkey "$KEY_FILE" --sign-pkg "$package_file"

# Publish the exact version and the repository signing-key fingerprint so a
# first-time client can compare the prompt's fingerprint before trusting it.
printf '%s\n' "$VERSION" > "$SITE_DIR/version.txt"
"$XBPS_QUERY" --repository="$REPO_DIR" -vL > "$SITE_DIR/repo-key.txt"

# Expose the public key details in the Actions log/summary for first-install
# fingerprint verification. This contains no private signing material.
echo "### XBPS repository signing key" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
cat "$SITE_DIR/repo-key.txt" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

cat > "$SITE_DIR/index.html" <<HTML
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Brave Origin XBPS repository</title>
</head>
<body>
  <h1>Brave Origin for Void Linux</h1>
  <p>Current upstream release: <strong>${VERSION}</strong></p>
  <p>XBPS repository: <a href="repo/">repo/</a></p>
  <p>Repository key details: <a href="repo-key.txt">repo-key.txt</a></p>
  <p>Package source: <a href="https://brave.com/origin/linux/">official Brave Origin Linux releases</a>.</p>
</body>
</html>
HTML

touch "$SITE_DIR/.nojekyll"

# Do not leave signing material in the publish tree or as an Actions artifact.
rm -f "$KEY_FILE"

echo "Built Brave Origin ${VERSION} for ${ARCH}."
echo "XBPS repository: $REPO_DIR"
