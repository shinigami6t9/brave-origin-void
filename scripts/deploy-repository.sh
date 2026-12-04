#!/usr/bin/env bash
set -Eeuo pipefail

# Publish-preparation stage: sign the already-built package and create the
# GitHub Pages tree. The GitHub deploy-pages action performs the actual upload.
# This script never downloads or rebuilds Brave Origin.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$PROJECT_DIR/.build/brave-origin}"
XBPS_STATIC_DIR="$BUILD_ROOT/toolchain/xbps-static"
BINPKG_DIR="$BUILD_ROOT/xdeb-root/binpkgs"
SITE_DIR="${SITE_DIR:-$PROJECT_DIR/site}"
REPO_DIR="$SITE_DIR/repo"
SIGNEDBY="${XBPS_SIGNEDBY:-Brave Origin Void repository}"
KEY_FILE="${RUNNER_TEMP:-$BUILD_ROOT}/xbps-private.pem"

: "${XBPS_PRIVATE_KEY_B64:?Set the XBPS_PRIVATE_KEY_B64 GitHub Actions secret}"

for cmd in base64 tr openssl find cp basename; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Missing deploy utility: $cmd" >&2; exit 1; }
done

XBPS_RINDEX="$(find "$XBPS_STATIC_DIR" \( -type f -o -type l \) -name xbps-rindex -print -quit)"
XBPS_QUERY="$(find "$XBPS_STATIC_DIR" \( -type f -o -type l \) -name xbps-query -print -quit)"
if [[ -z "$XBPS_RINDEX" || -z "$XBPS_QUERY" ]]; then
    echo "Cannot find xbps-rindex/xbps-query. Run build-package.sh first." >&2
    exit 1
fi
export PATH="$(dirname "$XBPS_RINDEX"):$PATH"
export XBPS_ARCH=x86_64

mapfile -t PACKAGES < <(find "$BINPKG_DIR" -maxdepth 1 -type f -name 'brave-origin-*.x86_64.xbps' -print)
if [[ "${#PACKAGES[@]}" -ne 1 ]]; then
    echo "Expected exactly one Brave Origin XBPS package; found ${#PACKAGES[@]}." >&2
    exit 1
fi
PACKAGE_FILE="${PACKAGES[0]}"
VERSION="$(cat "$BUILD_ROOT/version.txt")"
PACKAGE_VERSION="$(cat "$BUILD_ROOT/package-version.txt")"
[[ -s "$PACKAGE_FILE" && -n "$VERSION" && -n "$PACKAGE_VERSION" ]] || {
    echo "Build output is incomplete; run build-package.sh first." >&2
    exit 1
}

umask 077
mkdir -p "$(dirname "$KEY_FILE")"
trap 'rm -f "$KEY_FILE"' EXIT
if ! printf '%s' "$XBPS_PRIVATE_KEY_B64" | tr -d '[:space:]' | base64 --decode > "$KEY_FILE"; then
    echo "XBPS_PRIVATE_KEY_B64 is not valid Base64." >&2
    exit 1
fi
if ! openssl rsa -in "$KEY_FILE" -check -noout >/dev/null 2>&1; then
    echo "Decoded secret is not a usable PEM RSA private key." >&2
    exit 1
fi
chmod 0600 "$KEY_FILE"

rm -rf "$SITE_DIR"
mkdir -p "$REPO_DIR"
cp -- "$PACKAGE_FILE" "$REPO_DIR/"
PUBLISHED_PACKAGE="$REPO_DIR/$(basename "$PACKAGE_FILE")"

# Recreate the repository index in the deployment directory, add its public
# key metadata, and sign the package archive. Same private key preserves the
# repository fingerprint already trusted by existing client installations.
( cd "$REPO_DIR" && "$XBPS_RINDEX" -a "$(basename "$PUBLISHED_PACKAGE")" )
"$XBPS_RINDEX" --privkey "$KEY_FILE" --sign --signedby "$SIGNEDBY" "$REPO_DIR"
"$XBPS_RINDEX" --privkey "$KEY_FILE" --sign-pkg "$PUBLISHED_PACKAGE"

printf '%s\n' "$VERSION" > "$SITE_DIR/version.txt"
printf '%s\n' "$PACKAGE_VERSION" > "$SITE_DIR/package-version.txt"
cp -- "$BUILD_ROOT/build-manifest.txt" "$SITE_DIR/build-info.txt"
"$XBPS_QUERY" --repository="$REPO_DIR" -vL > "$SITE_DIR/repo-key.txt"

cat > "$SITE_DIR/index.html" <<'HTML'
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Brave Origin XBPS repository</title>
</head>
<body>
  <h1>Brave Origin for Void Linux</h1>
  <p>Automatically packaged from Brave's official Linux release.</p>
  <p>Upstream version: <a href="version.txt">version.txt</a></p>
  <p>XBPS package version: <a href="package-version.txt">package-version.txt</a></p>
  <p>Repository: <a href="repo/">repo/</a></p>
  <p>Repository signing key information: <a href="repo-key.txt">repo-key.txt</a></p>
  <p>Build details: <a href="build-info.txt">build-info.txt</a></p>
</body>
</html>
HTML

touch "$SITE_DIR/.nojekyll"

# Ensure the private key is not inside the publish tree.
if find "$SITE_DIR" -type f \( -name '*private*' -o -name '*.pem' \) | grep -q .; then
    echo "A private-key file was found in the Pages tree; refusing to publish." >&2
    exit 1
fi

echo "Prepared signed XBPS repository at: $REPO_DIR"
echo "Published package: $PACKAGE_VERSION"
echo "Repository key details: $SITE_DIR/repo-key.txt"
