#!/bin/sh
# Builds DeskVeil from source, assembles and signs DeskVeil.app, installs it and links the desk-veil command.
# Needs only macOS and the Command Line Tools: no Xcode, no other repository, no certificate setup.
set -eu

APP_NAME="DeskVeil"
CLI_NAME="desk-veil"
BUNDLE_ID="io.github.adonis0123.deskveil"
DEFAULT_IDENTITY="DeskVeil Self-Signed Code Signing"

APP_DIR="/Applications"
BIN_DIR=""
IDENTITY=""
LAUNCH=1
DRY_RUN=0

usage() {
    cat <<EOF
Usage: sh scripts/install.sh [options]

  --app-dir <dir>    Where $APP_NAME.app goes (default: /Applications)
  --bin-dir <dir>    Where the $CLI_NAME command is linked
                     (default: /usr/local/bin or /opt/homebrew/bin if writable, else ~/.local/bin)
  --sign <identity>  Code signing identity, or - for an ad-hoc signature
                     (default: \$DESKVEIL_SIGN_IDENTITY, then "$DEFAULT_IDENTITY"
                     if the keychain has it, then ad-hoc)
  --no-launch        Do not open the app afterwards
  --dry-run          Print what would be done and change nothing
  -h, --help         Show this help

Environment: DESKVEIL_VERSION overrides the version written into the bundle.
EOF
}

die() {
    echo "install.sh: $*" >&2
    exit 1
}

need_value() {
    [ "$#" -ge 2 ] || die "$1 needs a value"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --app-dir) need_value "$@"; APP_DIR="$2"; shift 2 ;;
        --bin-dir) need_value "$@"; BIN_DIR="$2"; shift 2 ;;
        --sign) need_value "$@"; IDENTITY="$2"; shift 2 ;;
        --no-launch) LAUNCH=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
done

abs_path() {
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        *) printf '%s/%s\n' "$CALLER_PWD" "$1" ;;
    esac
}

CALLER_PWD="$(pwd -P)"
APP_DIR="$(abs_path "$APP_DIR")"
[ -z "$BIN_DIR" ] || BIN_DIR="$(abs_path "$BIN_DIR")"

cd "$(dirname "$0")/.."

# Prints the command in a dry run, runs it otherwise.
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "would run: $*"
    else
        "$@"
    fi
}

# ---- Checks -------------------------------------------------------------------------------------------

[ "$(uname -s)" = "Darwin" ] || die "DeskVeil runs on macOS only."
[ "$(uname -m)" = "arm64" ] || die "DeskVeil needs a Mac with Apple silicon."
OS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$OS_MAJOR" -ge 26 ] || die "DeskVeil needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))."
SDK_VERSION="$(xcrun --show-sdk-version 2>/dev/null || true)"
SDK_MAJOR="$(printf '%s' "$SDK_VERSION" | cut -d. -f1)"
case "$SDK_MAJOR" in
    '' | *[!0-9]*) die "Command Line Tools SDK was not found. Install with: xcode-select --install" ;;
esac
[ "$SDK_MAJOR" -ge 26 ] || die "DeskVeil needs the macOS 26 SDK or later (found SDK $SDK_VERSION). Update Command Line Tools."
swift --version >/dev/null 2>&1 \
    || die "Swift was not found. Install the Command Line Tools with: xcode-select --install"

if [ -z "$BIN_DIR" ]; then
    if [ -d /usr/local/bin ] && [ -w /usr/local/bin ]; then
        BIN_DIR="/usr/local/bin"
    elif [ -d /opt/homebrew/bin ] && [ -w /opt/homebrew/bin ]; then
        BIN_DIR="/opt/homebrew/bin"
    else
        BIN_DIR="$HOME/.local/bin"
    fi
fi

if [ -z "$IDENTITY" ]; then
    if [ -n "${DESKVEIL_SIGN_IDENTITY:-}" ]; then
        IDENTITY="$DESKVEIL_SIGN_IDENTITY"
    # Without -v: a self-signed certificate is not "valid" to the trust policy, but signs all the same.
    elif security find-identity -p codesigning 2>/dev/null | grep -Fq "\"$DEFAULT_IDENTITY\""; then
        IDENTITY="$DEFAULT_IDENTITY"
    else
        IDENTITY="-"
    fi
fi

TARGET="$APP_DIR/$APP_NAME.app"
LINK="$BIN_DIR/$CLI_NAME"
STAGE="build/install.noindex/$APP_NAME.app"

if [ -e "$LINK" ] && [ ! -L "$LINK" ]; then
    die "$LINK exists and is not a symbolic link. Move it away or pass --bin-dir."
fi
if [ -e "$TARGET" ]; then
    [ -f "$TARGET/Contents/Info.plist" ] || die "$TARGET exists but is not an app bundle. Move it away or pass --app-dir."
    EXISTING_ID="$(plutil -extract CFBundleIdentifier raw "$TARGET/Contents/Info.plist" 2>/dev/null || true)"
    [ "$EXISTING_ID" = "$BUNDLE_ID" ] \
        || die "$TARGET belongs to another app (bundle identifier '$EXISTING_ID'). Move it away or pass --app-dir."
fi

if [ "$IDENTITY" = "-" ]; then
    echo "==> Installing $TARGET (ad-hoc signature)"
else
    echo "==> Installing $TARGET (signed as \"$IDENTITY\")"
fi

# ---- Build --------------------------------------------------------------------------------------------

echo "==> Building release binaries"
run sh scripts/stage.sh

# ---- Assemble -----------------------------------------------------------------------------------------

echo "==> Assembling $APP_NAME.app"
SPARKLE_SRC=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
SPARKLE_LICENSE=".build/artifacts/sparkle/Sparkle/LICENSE"
if [ "$DRY_RUN" -eq 0 ]; then
    rm -rf "build/install.noindex"
    mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Helpers" "$STAGE/Contents/Resources/Licenses"
    install -m 755 "build/bin.noindex/$APP_NAME" "$STAGE/Contents/MacOS/$APP_NAME"
    install -m 755 "build/bin.noindex/$CLI_NAME" "$STAGE/Contents/Helpers/$CLI_NAME"
    install -m 644 Resources/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
    install -m 644 LICENSE "$STAGE/Contents/Resources/Licenses/$APP_NAME.txt"
    install -m 644 Resources/Info.plist "$STAGE/Contents/Info.plist"
    if [ -d "$SPARKLE_SRC" ]; then
        mkdir -p "$STAGE/Contents/Frameworks"
        ditto "$SPARKLE_SRC" "$STAGE/Contents/Frameworks/Sparkle.framework"
        [ ! -f "$SPARKLE_LICENSE" ] || install -m 644 "$SPARKLE_LICENSE" "$STAGE/Contents/Resources/Licenses/Sparkle.txt"
        # Ensure DeskVeil resolves bundled Sparkle.framework from Contents/Frameworks.
        if ! otool -l "$STAGE/Contents/MacOS/$APP_NAME" | grep -Fq "@executable_path/../Frameworks"; then
            install_name_tool -add_rpath "@executable_path/../Frameworks" "$STAGE/Contents/MacOS/$APP_NAME"
        fi
    fi
    if [ -n "${DESKVEIL_VERSION:-}" ]; then
        plutil -replace CFBundleShortVersionString -string "$DESKVEIL_VERSION" "$STAGE/Contents/Info.plist"
    fi
    if [ -n "${DESKVEIL_SPARKLE_PUBLIC_KEY:-}" ]; then
        plutil -replace SUPublicEDKey -string "$DESKVEIL_SPARKLE_PUBLIC_KEY" "$STAGE/Contents/Info.plist"
        plutil -replace SUFeedURL -string "${DESKVEIL_FEED_URL:-https://github.com/Adonis0123/desk-veil/releases/latest/download/appcast.xml}" "$STAGE/Contents/Info.plist"
    else
        plutil -remove SUPublicEDKey "$STAGE/Contents/Info.plist" >/dev/null 2>&1 || true
        plutil -remove SUFeedURL "$STAGE/Contents/Info.plist" >/dev/null 2>&1 || true
    fi
    # The build number follows the commit count, so a newer checkout never looks older to macOS.
    COMMITS="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
    if [ "$COMMITS" -gt 0 ]; then
        plutil -replace CFBundleVersion -string "$COMMITS" "$STAGE/Contents/Info.plist"
    fi
    [ "$(plutil -extract CFBundleIdentifier raw "$STAGE/Contents/Info.plist")" = "$BUNDLE_ID" ] \
        || die "Resources/Info.plist does not carry the bundle identifier $BUNDLE_ID."
    # codesign refuses resource forks and Finder information.
    xattr -cr "$STAGE"
else
    echo "would assemble $STAGE from build/bin.noindex, Resources/, Sparkle.framework and LICENSE"
fi

# ---- Sign ---------------------------------------------------------------------------------------------

echo "==> Signing"
# Inside out: Sparkle framework components, helper, then the main bundle that seals everything.
if [ "$DRY_RUN" -eq 0 ] && [ -d "$STAGE/Contents/Frameworks/Sparkle.framework" ]; then
    SPARKLE_FW="$STAGE/Contents/Frameworks/Sparkle.framework"
    for comp in "Versions/B/XPCServices/Installer.xpc" "Versions/B/Autoupdate" "Versions/B/Updater.app"; do
        [ ! -e "$SPARKLE_FW/$comp" ] || codesign --force --sign "$IDENTITY" --options runtime "$SPARKLE_FW/$comp"
    done
    [ ! -e "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc" ] \
        || codesign --force --sign "$IDENTITY" --options runtime --preserve-metadata=entitlements "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc"
    codesign --force --sign "$IDENTITY" --options runtime "$SPARKLE_FW"
fi
run codesign --force --sign "$IDENTITY" --options runtime "$STAGE/Contents/Helpers/$CLI_NAME"
MAIN_ENTITLEMENTS=""
if [ "$DRY_RUN" -eq 0 ] && [ -d "$STAGE/Contents/Frameworks/Sparkle.framework" ] && [ "$IDENTITY" != "-" ]; then
    case "$IDENTITY" in
        "Developer ID Application:"*) ;;
        *)
            # Self-signed community builds with hardened runtime need this to load bundled Sparkle.framework.
            MAIN_ENTITLEMENTS="build/install.noindex/community.entitlements.plist"
            cat > "$MAIN_ENTITLEMENTS" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.cs.disable-library-validation</key>
    <true/>
</dict>
</plist>
ENT
            ;;
    esac
fi
if [ -n "$MAIN_ENTITLEMENTS" ]; then
    run codesign --force --sign "$IDENTITY" --options runtime --entitlements "$MAIN_ENTITLEMENTS" "$STAGE"
    rm -f "$MAIN_ENTITLEMENTS"
else
    run codesign --force --sign "$IDENTITY" --options runtime "$STAGE"
fi
run codesign --verify --deep --strict "$STAGE"

# ---- Install ------------------------------------------------------------------------------------------

# Prints the pids whose executable is exactly this copy of the app. Another copy elsewhere is not ours to stop.
pids_running_from() {
    ps -axo pid=,comm= | awk -v exe="$1" '{ pid = $1; sub(/^ *[0-9]+ /, ""); if ($0 == exe) print pid }'
}

quit_installed_copy() {
    pids="$(pids_running_from "$TARGET/Contents/MacOS/$APP_NAME")"
    [ -n "$pids" ] || return 0
    echo "==> Quitting the running $APP_NAME (it restores every display first)"
    for pid in $pids; do
        run kill -TERM "$pid" || true
    done
    [ "$DRY_RUN" -eq 0 ] || return 0
    tries=0
    while [ -n "$(pids_running_from "$TARGET/Contents/MacOS/$APP_NAME")" ]; do
        tries=$((tries + 1))
        [ "$tries" -le 50 ] || die "$APP_NAME did not quit. Run '$CLI_NAME off', quit it from the menu bar and try again."
        sleep 0.2
    done
}

echo "==> Installing"
quit_installed_copy
if [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$APP_DIR" || die "Cannot create $APP_DIR."
    [ -w "$APP_DIR" ] || die "$APP_DIR is not writable. Pass --app-dir \"\$HOME/Applications\" or fix its permissions."
    # Copied next to the destination first, so the swap is two renames on one volume.
    INCOMING="$APP_DIR/.$APP_NAME.incoming.$$"
    OUTGOING="$APP_DIR/.$APP_NAME.outgoing.$$"
    rm -rf "$INCOMING" "$OUTGOING"
    ditto "$STAGE" "$INCOMING"
    if [ -e "$TARGET" ]; then
        mv "$TARGET" "$OUTGOING"
    fi
    restore_outgoing() {
        rm -rf "$TARGET" "$INCOMING"
        [ ! -e "$OUTGOING" ] || mv "$OUTGOING" "$TARGET"
    }
    if ! mv "$INCOMING" "$TARGET"; then
        restore_outgoing
        die "Could not move the new app into place. The previous one was put back."
    fi
    if ! codesign --verify --deep --strict "$TARGET"; then
        restore_outgoing
        die "Installed bundle failed signature verification. The previous one was put back."
    fi

    if ! (mkdir -p "$BIN_DIR" && ln -s "$TARGET/Contents/Helpers/$CLI_NAME" "$LINK.$$" && mv -f "$LINK.$$" "$LINK"); then
        rm -f "$LINK.$$"
        restore_outgoing
        die "Could not link $LINK. The previous app was put back."
    fi
    rm -rf "$OUTGOING"
else
    echo "would replace $TARGET with $STAGE"
    echo "would link $LINK -> $TARGET/Contents/Helpers/$CLI_NAME"
fi

case "$APP_DIR" in
    /Applications | /Applications/ | "$HOME/Applications" | "$HOME/Applications/")
        # Makes the app show up in Spotlight at once instead of after the next index pass.
        run mdimport "$TARGET" || true
        ;;
esac

if [ "$LAUNCH" -eq 1 ]; then
    echo "==> Opening $APP_NAME"
    run open "$TARGET"
fi

# ---- Summary ------------------------------------------------------------------------------------------

echo
if [ "$DRY_RUN" -eq 1 ]; then
    echo "Dry run: nothing was changed. A real run would leave:"
else
    echo "$APP_NAME is installed."
fi
echo "  App:      $TARGET"
echo "  Command:  $LINK"
echo "  Veil:     Control-Option-L (or '$CLI_NAME on')      Reveal: Esc (or '$CLI_NAME off')"
case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *)
        echo "  Note: $BIN_DIR is not in PATH. Add it with: export PATH=\"$BIN_DIR:\$PATH\""
        echo "  Emergency reveal without PATH: $TARGET/Contents/Helpers/$CLI_NAME off"
        ;;
esac
if [ "$IDENTITY" = "-" ]; then
    echo "  Note: ad-hoc signature. macOS asks for Accessibility again after each rebuild; a stable identity passed with --sign keeps it."
fi
