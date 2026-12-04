#!/usr/bin/env bash
set -Eeuo pipefail

# Build-only stage: official Brave Origin DEB -> unsigned XBPS package.
# This script never reads the signing secret, writes the Pages site, or deploys.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$PROJECT_DIR/.build/brave-origin}"
TOOLS_DIR="$BUILD_ROOT/toolchain"
STATIC_XBPS_DIR="$TOOLS_DIR/xbps-static"
XDEB_ROOT="$BUILD_ROOT/xdeb-root"
BINPKG_DIR="$XDEB_ROOT/binpkgs"
DOWNLOAD_DIR="$BUILD_ROOT/downloads"
XDEB_BIN="$TOOLS_DIR/xdeb"
HOOK="$BUILD_ROOT/brave-origin-post-extract.sh"

VERSION_URL="${BRAVE_VERSION_URL:-https://versions.brave.com/latest/origin-release-linux-x64.version}"
XDEB_URL="${XDEB_URL:-https://raw.githubusercontent.com/xdeb-org/xdeb/master/xdeb}"
XBPS_STATIC_URL="${XBPS_STATIC_URL:-https://repo-default.voidlinux.org/static/xbps-static-latest.x86_64-musl.tar.xz}"
PACKAGE_REVISION="${PACKAGE_REVISION:-2}"
TARGET_ARCH="x86_64"
DEB_ARCH="amd64"

VERSION="${1:-${VERSION:-}}"
if [[ -z "$VERSION" ]]; then
    VERSION="$(curl --fail --silent --show-error --location --retry 3 "$VERSION_URL" | tr -d '[:space:]')"
fi

if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    echo "Invalid Brave Origin version: $VERSION" >&2
    exit 2
fi
if [[ ! "$PACKAGE_REVISION" =~ ^[0-9]+$ ]]; then
    echo "PACKAGE_REVISION must be a non-negative integer." >&2
    exit 2
fi
if [[ "$(uname -m)" != "$TARGET_ARCH" ]]; then
    echo "This builder targets x86_64 (runner reports $(uname -m))." >&2
    exit 1
fi

for cmd in curl tar xz ar objdump realpath grep sed awk find sha256sum; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "Missing build utility: $cmd" >&2
        exit 1
    }
done

mkdir -p "$TOOLS_DIR" "$DOWNLOAD_DIR"

# XDEB requires xbps-create and xbps-rindex. The Void bundle is statically
# linked against musl, so these build utilities can run on this Ubuntu/glibc
# runner; the package itself is still explicitly built as x86_64 for glibc Void.
if [[ ! -d "$STATIC_XBPS_DIR" ]] || ! find "$STATIC_XBPS_DIR" \( -type f -o -type l \) -name xbps-create -print -quit | grep -q .; then
    rm -rf "$STATIC_XBPS_DIR"
    mkdir -p "$STATIC_XBPS_DIR"
    archive="$TOOLS_DIR/xbps-static.tar.xz"
    echo "Downloading Void's static XBPS build tools..."
    curl --fail --silent --show-error --location --retry 3 "$XBPS_STATIC_URL" -o "$archive"
    tar -xJf "$archive" -C "$STATIC_XBPS_DIR"
fi

XBPS_CREATE="$(find "$STATIC_XBPS_DIR" \( -type f -o -type l \) -name xbps-create -print -quit)"
XBPS_RINDEX="$(find "$STATIC_XBPS_DIR" \( -type f -o -type l \) -name xbps-rindex -print -quit)"
XBPS_QUERY="$(find "$STATIC_XBPS_DIR" \( -type f -o -type l \) -name xbps-query -print -quit)"
if [[ -z "$XBPS_CREATE" || -z "$XBPS_RINDEX" || -z "$XBPS_QUERY" ]]; then
    echo "The Void static XBPS archive is missing xbps-create/rindex/query." >&2
    exit 1
fi
XBPS_BIN_DIR="$(dirname "$XBPS_CREATE")"
export PATH="$XBPS_BIN_DIR:$PATH"
export XBPS_ARCH="$TARGET_ARCH"

# Fetch XDEB's current source; check the hook interface before attempting a build.
echo "Downloading XDEB..."
curl --fail --silent --show-error --location --retry 3 "$XDEB_URL" -o "$XDEB_BIN"
chmod 0755 "$XDEB_BIN"
if ! "$XDEB_BIN" --help 2>&1 | grep -Fq -- '--post-extract='; then
    echo "Downloaded XDEB does not support --post-extract; refusing to build." >&2
    exit 1
fi

DEB_FILE="$DOWNLOAD_DIR/brave-origin_${VERSION}_${DEB_ARCH}.deb"
DEB_URL="https://github.com/brave/brave-browser/releases/download/v${VERSION}/brave-origin_${VERSION}_${DEB_ARCH}.deb"
if [[ ! -s "$DEB_FILE" ]]; then
    echo "Downloading official Brave Origin ${VERSION} DEB..."
    curl --fail --silent --show-error --location --retry 3 "$DEB_URL" -o "$DEB_FILE"
fi
[[ -s "$DEB_FILE" ]] || { echo "Downloaded DEB is empty." >&2; exit 1; }

# XDEB uses this POSIX shell file as a sourced hook. It adjusts the upstream
# files before XDEB scans ELF DT_NEEDED entries, so the optional Qt shims do
# not become mandatory Qt 5/Qt 6 XBPS dependencies in this GTK-only package.
cat > "$HOOK" <<'POST_EXTRACT'
BRAVE_DIR='opt/brave.com/brave-origin'

[ -x "$BRAVE_DIR/brave" ] || {
    echo "Missing executable $BRAVE_DIR/brave" >&2
    return 1
}
[ -x "$BRAVE_DIR/brave-origin" ] || {
    echo "Missing executable $BRAVE_DIR/brave-origin" >&2
    return 1
}
[ -f "$BRAVE_DIR/chrome-sandbox" ] || {
    echo "Missing $BRAVE_DIR/chrome-sandbox" >&2
    return 1
}

# GTK-only packaging: remove optional toolkit shims before XDEB dependency scan.
rm -f "$BRAVE_DIR/libqt5_shim.so" "$BRAVE_DIR/libqt6_shim.so"

# Keep the upstream launcher adjustment used by the Nixpkgs packaging recipe.
if grep -q 'CHROME_WRAPPER' "$BRAVE_DIR/brave-origin"; then
    sed -i 's/CHROME_WRAPPER/WRAPPER/g' "$BRAVE_DIR/brave-origin" || return 1
fi

# Provide both generic and Debian-style command names for compatibility.
mkdir -p usr/bin || return 1
cat > usr/bin/brave-origin <<'LAUNCHER'
#!/bin/sh
exec /opt/brave.com/brave-origin/brave-origin "$@"
LAUNCHER
chmod 0755 usr/bin/brave-origin || return 1
ln -sfn brave-origin usr/bin/brave-origin-stable || return 1

# Desktop launchers should use the packaged command, not assume a DEB-only path.
if [ -d usr/share/applications ]; then
    for desktop in usr/share/applications/*.desktop; do
        [ -f "$desktop" ] || continue
        sed -i \
            -e 's/brave-origin-stable/brave-origin/g' \
            "$desktop" || return 1
    done
fi

# Register upstream product logos in the standard hicolor icon theme.
for size in 16 24 32 48 64 128 256; do
    icon="$BRAVE_DIR/product_logo_${size}.png"
    if [ -f "$icon" ]; then
        icon_dir="usr/share/icons/hicolor/${size}x${size}/apps"
        mkdir -p "$icon_dir" || return 1
        ln -sfn \
            "/opt/brave.com/brave-origin/product_logo_${size}.png" \
            "$icon_dir/brave-origin.png" || return 1
    fi
done

# Prefer the host's XDG command implementations over the app-bundled copies.
for helper in xdg-settings xdg-mime; do
    rm -f "$BRAVE_DIR/$helper"
    ln -s "/usr/bin/$helper" "$BRAVE_DIR/$helper" || return 1
done

# Chromium setuid sandbox helper needs this mode for the setuid sandbox path.
chmod 4755 "$BRAVE_DIR/chrome-sandbox" || return 1

echo 'Prepared GTK-only Brave Origin payload, launchers, desktop files, icons and sandbox.' >&2
POST_EXTRACT

rm -rf "$XDEB_ROOT"
mkdir -p "$BINPKG_DIR"
export XDEB_PKGROOT="$XDEB_ROOT"
export XDEB_BINPKGS="$BINPKG_DIR"
export XDEB_SHLIBS="$XDEB_ROOT/shlibs"

PACKAGE_VERSION="brave-origin-${VERSION}_${PACKAGE_REVISION}"
LOG_FILE="$BUILD_ROOT/xdeb-build.log"
echo "Building ${PACKAGE_VERSION} for ${TARGET_ARCH}..."
(
    cd "$PROJECT_DIR"
    license='MPL-2.0' \
    maintainer='Brave Origin Void packaging' \
    short_desc='Brave Origin web browser' \
    long_desc='Brave Origin web browser, repackaged from the official Debian release for Void Linux.' \
    "$XDEB_BIN" \
        -SedF \
        --arch="$TARGET_ARCH" \
        --revision="$PACKAGE_REVISION" \
        --deps='bash>=0 coreutils>=0 xdg-utils>=0' \
        --not-deps='musl' \
        --post-extract="$HOOK" \
        "$DEB_FILE"
) 2>&1 | tee "$LOG_FILE"

PACKAGE_FILE="$BINPKG_DIR/${PACKAGE_VERSION}.${TARGET_ARCH}.xbps"
if [[ ! -s "$PACKAGE_FILE" ]]; then
    echo "Expected XBPS package was not produced: $PACKAGE_FILE" >&2
    echo "Generated binpkgs contents:" >&2
    find "$BINPKG_DIR" -maxdepth 1 -type f -printf '%f\n' >&2
    exit 1
fi

# Verify the GTK-only intent at the package metadata level before publishing.
DEPENDENCIES="$BUILD_ROOT/dependencies.txt"
"$XBPS_QUERY" -R -x --repository="$BINPKG_DIR" "$PACKAGE_VERSION" | tee "$DEPENDENCIES"
if grep -Eiq '(^|[[:space:]])qt[56]-' "$DEPENDENCIES"; then
    echo "Qt dependencies remain in the GTK-only package; refusing to publish." >&2
    exit 1
fi

DEB_SHA256="$(sha256sum "$DEB_FILE" | awk '{print $1}')"
cat > "$BUILD_ROOT/build-manifest.txt" <<MANIFEST
package=${PACKAGE_VERSION}
upstream_version=${VERSION}
revision=${PACKAGE_REVISION}
architecture=${TARGET_ARCH}
channel=release
ui_integration=gtk-only
source_deb=${DEB_URL}
source_deb_sha256=${DEB_SHA256}
xdeb_source=${XDEB_URL}
MANIFEST
printf '%s\n' "$VERSION" > "$BUILD_ROOT/version.txt"
printf '%s\n' "$PACKAGE_VERSION" > "$BUILD_ROOT/package-version.txt"
printf '%s\n' "$PACKAGE_FILE" > "$BUILD_ROOT/package-file.txt"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "version=$VERSION"
        echo "package_version=$PACKAGE_VERSION"
        echo "package_file=$PACKAGE_FILE"
    } >> "$GITHUB_OUTPUT"
fi

echo
echo "Build complete: $PACKAGE_FILE"
echo "Local unsigned XBPS repository: $BINPKG_DIR"
echo "Resolved dependencies: $DEPENDENCIES"
echo "Manifest: $BUILD_ROOT/build-manifest.txt"
