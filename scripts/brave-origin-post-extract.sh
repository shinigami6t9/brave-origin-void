# XDEB sources this file with its current directory set to the extracted DEB
# payload root. Keep this POSIX sh compatible.
BRAVE_DIR='opt/brave.com/brave-origin'
STABLE_LAUNCHER='usr/bin/brave-origin-stable'

if [ ! -x "$BRAVE_DIR/brave" ]; then
    echo 'Brave Origin payload is missing opt/brave.com/brave-origin/brave' >&2
    return 1
fi

if [ ! -x "$BRAVE_DIR/brave-origin" ]; then
    echo 'Brave Origin payload is missing its /opt launcher' >&2
    return 1
fi

if [ ! -f "$BRAVE_DIR/chrome-sandbox" ]; then
    echo 'Brave Origin payload is missing chrome-sandbox' >&2
    return 1
fi

if [ ! -x "$STABLE_LAUNCHER" ]; then
    echo 'Brave Origin payload is missing /usr/bin/brave-origin-stable' >&2
    return 1
fi

# Preserve Chromium's set-user-ID sandbox permission in the XBPS payload.
chmod 4755 "$BRAVE_DIR/chrome-sandbox" || return 1

# Provide the shorter command without replacing Brave's upstream launcher.
mkdir -p usr/bin || return 1
ln -sfn brave-origin-stable usr/bin/brave-origin || return 1
