#!/usr/bin/env bash
set -Eeuo pipefail

: "${VERSION:?VERSION must be set by the workflow}"
: "${XBPS_PRIVATE_KEY_B64:?Set the XBPS_PRIVATE_KEY_B64 GitHub Actions secret}"

if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    echo "Invalid Brave Origin version: $VERSION" >&2
    exit 1
fi

readonly ARCH='x86_64'
readonly DEB_ARCH='amd64'
readonly PACKAGE_REVISION='2' # Bump from _1 to _2 for the XDEB packaging migration.
readonly DEB_URL="https://github.com/brave/brave-browser/releases/download/v${VERSION}/brave-origin_${VERSION}_${DEB_ARCH}.deb"
readonly XBPS_STATIC_URL='https://repo-default.voidlinux.org/static/xbps-static-latest.x86_64-musl.tar.xz'
readonly XDEB_URL='https://raw.githubusercontent.com/xdeb-org/xdeb/master/xdeb'
readonly SIGNEDBY="${XBPS_SIGNEDBY:-Brave Origin Void repository}"
readonly ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly SITE_DIR="$ROOT_DIR/site"
readonly REPO_DIR="$SITE_DIR/repo"
readonly WORK_DIR="${RUNNER_TEMP:-/tmp}/brave-origin-xbps-build"
readonly KEY_FILE="$WORK_DIR/xbps-private.pem"
readonly XDEB_ROOT="$WORK_DIR/xdeb-root"
readonly XDEB_BIN_DIR="$WORK_DIR/xbps-bin"
readonly POST_EXTRACT_HOOK="$ROOT_DIR/scripts/brave-origin-post-extract.sh"

rm -rf "$WORK_DIR" "$SITE_DIR"
mkdir -p "$WORK_DIR/xbps-static" "$XDEB_BIN_DIR" "$XDEB_ROOT" "$REPO_DIR"

# XDEB needs binutils (ar/objdump), tar, curl, xz, and Python 3 for its
# package-layout conflict fixer. dpkg-deb is retained only to validate that
# we fetched the expected upstream DEB before passing it to XDEB.
sudo apt-get update
sudo apt-get install --yes --no-install-recommends \
    binutils ca-certificates curl dpkg openssl python3 tar xz-utils

# Decode the existing repository signing key. It stays outside the Pages tree.
if ! printf '%s' "$XBPS_PRIVATE_KEY_B64" \
    | tr -d '[:space:]' \
    | base64 --decode > "$KEY_FILE"; then
    echo 'ERROR: Invalid XBPS_PRIVATE_KEY_B64 secret.' >&2
    exit 1
fi
chmod 600 "$KEY_FILE"
if ! openssl rsa -in "$KEY_FILE" -check -noout >/dev/null 2>&1; then
    echo 'ERROR: XBPS_PRIVATE_KEY_B64 does not contain a valid PEM RSA private key.' >&2
    exit 1
fi

# XDEB invokes xbps-create and xbps-rindex itself. Supply Void's static XBPS
# tools on PATH rather than building or bootstrapping a Void system on Actions.
curl --fail --silent --show-error --location --retry 3 \
    "$XBPS_STATIC_URL" -o "$WORK_DIR/xbps-static.tar.xz"
tar -xJf "$WORK_DIR/xbps-static.tar.xz" -C "$WORK_DIR/xbps-static"

for tool in xbps-create xbps-rindex xbps-query; do
    source_tool="$(find "$WORK_DIR/xbps-static" \( -type f -o -type l \) -name "$tool" -print -quit)"
    if [[ -z "$source_tool" ]]; then
        echo "Could not find $tool in Void's static XBPS archive." >&2
        exit 1
    fi
    chmod +x "$source_tool"
    ln -sf "$source_tool" "$XDEB_BIN_DIR/$tool"
done
export PATH="$XDEB_BIN_DIR:$PATH"
export XBPS_ARCH="$ARCH"

# Fetch and verify the exact Brave Origin DEB selected by the official version
# feed in the workflow.
readonly DEB_FILE="$WORK_DIR/brave-origin.deb"
curl --fail --silent --show-error --location --retry 3 \
    "$DEB_URL" -o "$DEB_FILE"
package_name="$(dpkg-deb -f "$DEB_FILE" Package)"
package_version="$(dpkg-deb -f "$DEB_FILE" Version)"
package_arch="$(dpkg-deb -f "$DEB_FILE" Architecture)"
[[ "$package_name" == 'brave-origin' ]] || {
    echo "Unexpected DEB package name: $package_name" >&2; exit 1;
}
[[ "$package_version" == "$VERSION" ]] || {
    echo "DEB version mismatch: expected $VERSION, got $package_version" >&2; exit 1;
}
[[ "$package_arch" == "$DEB_ARCH" ]] || {
    echo "Unexpected DEB architecture: $package_arch" >&2; exit 1;
}

# XDEB's default output location is XDEB_PKGROOT/binpkgs. Point its package
# pool directly at the directory published by GitHub Pages.
export XDEB_PKGROOT="$XDEB_ROOT"
export XDEB_BINPKGS="$REPO_DIR"
export XDEB_SHLIBS="$XDEB_ROOT/shlibs"
export XDEB_WORKDIR="$XDEB_ROOT/workdir"
export XDEB_DESTDIR="$XDEB_ROOT/destdir"
export XDEB_DATADIR="$XDEB_ROOT/datadir"

# The xdeb executable is a POSIX shell script published by xdeb-org.
curl --fail --silent --show-error --location --retry 3 \
    "$XDEB_URL" -o "$WORK_DIR/xdeb"
chmod 0755 "$WORK_DIR/xdeb"

if ! "$WORK_DIR/xdeb" --help 2>&1 | grep -Fq -- '--post-extract'; then
    echo "ERROR: Downloaded XDEB does not support --post-extract." >&2
    exit 1
fi

# XDEB maps ELF SONAMEs through Void's current common/shlibs and emits proper
# versioned dependencies. Add dependencies for helper commands which ELF
# scanning cannot discover. XDEB reads these package metadata fields from the
# environment; explicitly set MPL-2.0 because Debian control metadata may omit it.
XDEB_LOG="$WORK_DIR/xdeb.log"
if ! \
    license='MPL-2.0' \
    maintainer='Brave Origin Void packaging' \
    short_desc='Brave Origin web browser' \
    "$WORK_DIR/xdeb" \
        -Sed \
        --revision="$PACKAGE_REVISION" \
        --deps='bash>=0 xdg-utils>=0' \
        --post-extract="$POST_EXTRACT_HOOK" \
        "$DEB_FILE" 2>&1 | tee "$XDEB_LOG"; then
    echo 'XDEB failed to convert the Brave Origin DEB.' >&2
    exit 1
fi

# XDEB currently warns and continues when a SONAME is absent from Void's
# common/shlibs. Do not publish a package with silently missing ELF deps.
if grep -Fq 'Unable to find dependency for ' "$XDEB_LOG"; then
    echo 'ERROR: XDEB could not map one or more shared-library dependencies.' >&2
    echo 'Inspect the XDEB log and add any valid missing runtime dependency explicitly.' >&2
    exit 1
fi

mapfile -t package_files < <(
    find "$REPO_DIR" -maxdepth 1 -type f \
        -name "brave-origin-${VERSION}_${PACKAGE_REVISION}.${ARCH}.xbps" -print
)
if [[ "${#package_files[@]}" -ne 1 ]]; then
    echo "Expected one XDEB package, found ${#package_files[@]} in $REPO_DIR." >&2
    find "$REPO_DIR" -maxdepth 1 -type f -printf '%f\n' >&2
    exit 1
fi
package_file="${package_files[0]}"

# XDEB has already registered the package with xbps-rindex. Now sign the
# repository metadata and the package using the same long-lived RSA key.
xbps-rindex --privkey "$KEY_FILE" --sign --signedby "$SIGNEDBY" "$REPO_DIR"
xbps-rindex --privkey "$KEY_FILE" --sign-pkg "$package_file"

# Show the automatically resolved dependency metadata in the Actions log.
xbps-query --repository="$REPO_DIR" --property=depends "brave-origin-${VERSION}_${PACKAGE_REVISION}" \
    | tee "$WORK_DIR/resolved-dependencies.txt"

# Publish the upstream version (for the existing workflow's release check) and
# the XBPS public-key fingerprint details. No private signing material is copied.
printf '%s\n' "$VERSION" > "$SITE_DIR/version.txt"
xbps-query --repository="$REPO_DIR" -vL > "$SITE_DIR/repo-key.txt"
echo '### XBPS repository signing key' >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
cat "$SITE_DIR/repo-key.txt" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

echo '### Automatically resolved runtime dependencies' >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
cat "$WORK_DIR/resolved-dependencies.txt" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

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
  <p>XBPS package revision: <strong>${PACKAGE_REVISION}</strong></p>
  <p>XBPS repository: <a href="repo/">repo/</a></p>
  <p>Repository key details: <a href="repo-key.txt">repo-key.txt</a></p>
  <p>Package source: <a href="https://brave.com/origin/linux/">official Brave Origin Linux releases</a>.</p>
</body>
</html>
HTML

touch "$SITE_DIR/.nojekyll"
rm -f "$KEY_FILE"

echo "Built Brave Origin ${VERSION}_${PACKAGE_REVISION} for ${ARCH} with XDEB."
echo "XBPS repository: $REPO_DIR"
