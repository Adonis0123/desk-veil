#!/bin/sh
# Quits DeskVeil, then removes DeskVeil.app and the desk-veil command link.
set -eu

APP_NAME="DeskVeil"
CLI_NAME="desk-veil"
BUNDLE_ID="io.github.adonis0123.deskveil"

APP_DIR="/Applications"
BIN_DIR=""
PURGE=0
DRY_RUN=0

usage() {
    cat <<EOF
Usage: sh scripts/uninstall.sh [options]

  --app-dir <dir>  Where $APP_NAME.app is installed (default: /Applications)
  --bin-dir <dir>  Where the $CLI_NAME command is linked
                   (default: /usr/local/bin, /opt/homebrew/bin and ~/.local/bin are all checked)
  --purge-state    Also remove the settings in ~/Library/Application Support/$APP_NAME
  --dry-run        Print what would be done and change nothing
  -h, --help       Show this help
EOF
}

die() {
    echo "uninstall.sh: $*" >&2
    exit 1
}

need_value() {
    [ "$#" -ge 2 ] || die "$1 needs a value"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --app-dir) need_value "$@"; APP_DIR="$2"; shift 2 ;;
        --bin-dir) need_value "$@"; BIN_DIR="$2"; shift 2 ;;
        --purge-state) PURGE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
done

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would run: $*"
    else
        "$@"
    fi
}

abs_path() {
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        *) printf '%s/%s\n' "$CALLER_PWD" "$1" ;;
    esac
}

CALLER_PWD="$(pwd -P)"
APP_DIR="$(abs_path "$APP_DIR")"
[ -z "$BIN_DIR" ] || BIN_DIR="$(abs_path "$BIN_DIR")"

TARGET="$APP_DIR/$APP_NAME.app"
HELPER="$TARGET/Contents/Helpers/$CLI_NAME"
STATE_DIR="${DESKVEIL_HOME:-$HOME/Library/Application Support/$APP_NAME}"

# Validate app identity before terminating any process or removing any command link.
if [ -e "$TARGET" ]; then
    found="$(plutil -extract CFBundleIdentifier raw "$TARGET/Contents/Info.plist" 2>/dev/null || true)"
    [ "$found" = "$BUNDLE_ID" ] || die "$TARGET is not DeskVeil (bundle identifier '$found'). Nothing was removed."
fi

# Prints the pids whose executable is exactly this path. Another copy elsewhere is not ours to stop.
pids_running_from() {
    ps -axo pid=,comm= | awk -v exe="$1" '{ pid = $1; sub(/^ *[0-9]+ /, ""); if ($0 == exe) print pid }'
}

# ---- Quit ---------------------------------------------------------------------------------------------

pids="$(pids_running_from "$TARGET/Contents/MacOS/$APP_NAME")"
if [ -n "$pids" ]; then
    echo "==> Quitting $APP_NAME (it restores every display first)"
    for pid in $pids; do
        run kill -TERM "$pid" || true
    done
    if [ "$DRY_RUN" -eq 0 ]; then
        tries=0
        while [ -n "$(pids_running_from "$TARGET/Contents/MacOS/$APP_NAME")" ]; do
            tries=$((tries + 1))
            [ "$tries" -le 50 ] || die "$APP_NAME did not quit. Run '$CLI_NAME off', quit it from the menu bar and try again."
            sleep 0.2
        done
    fi
fi

# ---- Settings: checked before anything is removed --------------------------------------------------------

if [ "$PURGE" -eq 1 ]; then
    if [ -n "$(pgrep -x "$APP_NAME" || true)" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "    Note: another $APP_NAME is running. A real run with --purge-state stops here until it quits."
        else
            die "Another $APP_NAME is still running and uses $STATE_DIR. Quit it first; nothing was removed."
        fi
    fi
    if [ -e "$STATE_DIR/recovery.json" ]; then
        die "A display is still owed its original settings ($STATE_DIR/recovery.json). Run '$CLI_NAME off' first; nothing was removed."
    fi
fi

# ---- Command link -------------------------------------------------------------------------------------

# Removes the link only when it points into the copy being uninstalled.
remove_link() {
    link="$1/$CLI_NAME"
    [ -L "$link" ] || return 0
    if [ "$(readlink "$link")" = "$HELPER" ]; then
        echo "==> Removing $link"
        run rm -f "$link"
    else
        echo "    Keeping $link: it points to another copy."
    fi
}

if [ -n "$BIN_DIR" ]; then
    remove_link "$BIN_DIR"
else
    for dir in /usr/local/bin /opt/homebrew/bin "$HOME/.local/bin"; do
        remove_link "$dir"
    done
fi

# ---- App ----------------------------------------------------------------------------------------------

if [ -d "$TARGET" ]; then
    echo "==> Removing $TARGET"
    run rm -rf "$TARGET"
else
    echo "    $TARGET is not installed."
fi

# ---- Settings -----------------------------------------------------------------------------------------

if [ "$PURGE" -eq 1 ]; then
    echo "==> Removing settings in $STATE_DIR"
    # recovery.lock stays: a lock file that is unlinked while someone holds it no longer locks anything.
    for name in config.json display-map.json control.sock; do
        if [ -e "$STATE_DIR/$name" ] || [ -L "$STATE_DIR/$name" ]; then
            run rm -f "$STATE_DIR/$name"
        fi
    done
    echo "    Kept $STATE_DIR/recovery.lock (empty). Delete the folder by hand if no copy of $APP_NAME remains."
fi

echo
if [ "$DRY_RUN" -eq 1 ]; then
    echo "Dry run: nothing was changed."
    exit 0
fi
echo "$APP_NAME is uninstalled."
if [ "$PURGE" -eq 0 ]; then
    echo "  Settings were kept in $STATE_DIR (pass --purge-state to remove them)."
fi
echo "  If Start at Login was on and $APP_NAME is still listed, remove it in System Settings > General > Login Items."
