#!/usr/bin/env bash
set -Eeuo pipefail

# Check Brave's official Origin release feed against the package version
# published by this repository. This script does not build or deploy anything.

VERSION_URL="${BRAVE_VERSION_URL:-https://versions.brave.com/latest/origin-release-linux-x64.version}"
PACKAGE_REVISION="${PACKAGE_REVISION:-2}"
FORCE="${FORCE:-false}"
PAGES_BASE_URL="${PAGES_BASE_URL:-}"

if [[ ! "$PACKAGE_REVISION" =~ ^[0-9]+$ ]]; then
    echo "PACKAGE_REVISION must be a non-negative integer." >&2
    exit 2
fi

if [[ -z "$PAGES_BASE_URL" && -n "${GITHUB_REPOSITORY:-}" ]]; then
    owner="${GITHUB_REPOSITORY%%/*}"
    repo="${GITHUB_REPOSITORY#*/}"
    if [[ "$repo" == "$owner.github.io" ]]; then
        PAGES_BASE_URL="https://${owner}.github.io/"
    else
        PAGES_BASE_URL="https://${owner}.github.io/${repo}/"
    fi
fi

if [[ -z "$PAGES_BASE_URL" ]]; then
    echo "Set PAGES_BASE_URL (the GitHub Pages site URL) or run in GitHub Actions." >&2
    exit 2
fi
PAGES_BASE_URL="${PAGES_BASE_URL%/}/"

latest_version="$(curl --fail --silent --show-error --location --retry 3 "$VERSION_URL" | tr -d '[:space:]')"
if [[ ! "$latest_version" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    echo "Unexpected Brave Origin version response: ${latest_version@Q}" >&2
    exit 1
fi

# package-version.txt lets us detect a packaging-revision bump even when Brave
# has not released a new upstream version. Missing file means first publish or
# migration from the older site layout, so trigger one build.
published_version="$(curl --fail --silent --show-error --location --retry 2 \
    "${PAGES_BASE_URL}version.txt" 2>/dev/null | tr -d '[:space:]' || true)"
published_package_version="$(curl --fail --silent --show-error --location --retry 2 \
    "${PAGES_BASE_URL}package-version.txt" 2>/dev/null | tr -d '[:space:]' || true)"
expected_package_version="brave-origin-${latest_version}_${PACKAGE_REVISION}"

update_available=false
if [[ "$FORCE" == "true" || "$published_package_version" != "$expected_package_version" ]]; then
    update_available=true
fi

printf 'Brave Origin upstream:       %s\n' "$latest_version"
printf 'Published upstream:          %s\n' "${published_version:-<not published>}"
printf 'Published XBPS package:      %s\n' "${published_package_version:-<not published>}"
printf 'Expected XBPS package:       %s\n' "$expected_package_version"
printf 'Forced run:                  %s\n' "$FORCE"
printf 'Update/build required:       %s\n' "$update_available"

output="version=${latest_version}
published_version=${published_version}
published_package_version=${published_package_version}
expected_package_version=${expected_package_version}
update_available=${update_available}"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s\n' "$output" >> "$GITHUB_OUTPUT"
else
    printf '%s\n' "$output"
fi
