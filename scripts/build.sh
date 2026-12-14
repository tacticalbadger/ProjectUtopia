#!/bin/sh
# Builds build/Utopia.app.
#
#   scripts/build.sh              build the app, signed for this Mac only
#   scripts/build.sh --run        build it, then open it
#   scripts/build.sh --release    sign it with your Developer ID under the hardened
#                                 runtime, ready for notarizing
#   scripts/build.sh --notarize   as --release, then have Apple notarize the app
#                                 and staple the ticket to it
#
# --release needs a "Developer ID Application" certificate in your keychain.
#
# --notarize needs your notary credentials, given one of two ways:
#   - a keychain profile, saved once with
#       xcrun notarytool store-credentials utopia-notary --apple-id <Apple ID> --team-id <Team ID>
#     (set UTOPIA_NOTARY_PROFILE if you saved it under another name); or
#   - the environment variables APPLE_ID, APPLE_TEAM_ID and APPLE_APP_PASSWORD
#     (an app-specific password). Nothing is written to disk in this case.
#
# Environment:
#   UTOPIA_SIGN_IDENTITY     the certificate to sign with, when the keychain has several
#   UTOPIA_NOTARY_PROFILE    the keychain profile's name (default: utopia-notary)
#   UTOPIA_UPDATE_REPO       the GitHub repository, as owner/name, whose releases the
#                            app updates itself from (default: this clone's origin)
#   UTOPIA_VERSION           the version to stamp on the app, for trying the updater
#                            with an "older" build (default: the one in core/Cargo.toml)
set -eu

cd "$(dirname "$0")/.."

fail() {
    echo "error: $*" >&2
    exit 1
}

step() {
    echo "==> $*"
}

RUN=no
RELEASE=no
NOTARIZE=no
for option in "$@"; do
    case "$option" in
        --run) RUN=yes ;;
        --release) RELEASE=yes ;;
        --notarize) RELEASE=yes; NOTARIZE=yes ;;
        *) fail "unknown option $option (see the top of scripts/build.sh)" ;;
    esac
done

VERSION=${UTOPIA_VERSION:-$(sed -n 's/^version = "\(.*\)"/\1/p' core/Cargo.toml | head -1)}
# The app looks for new versions among this repository's releases on GitHub.
UPDATE_REPO=${UTOPIA_UPDATE_REPO:-$(git remote get-url origin 2>/dev/null \
    | sed -n -E 's#^(https://github\.com/|git@github\.com:)([^/]+/[^/]+)$#\2#p' | sed 's/\.git$//')}
BUNDLE_ID="app.utopia.ide"
APP="build/Utopia.app"
export MACOSX_DEPLOYMENT_TARGET=14.0

# Settled before the build, so a missing certificate is reported straight away.
IDENTITY=-
if [ "$RELEASE" = yes ]; then
    IDENTITY=${UTOPIA_SIGN_IDENTITY:-}
    if [ -z "$IDENTITY" ]; then
        IDENTITY=$(security find-identity -v -p codesigning \
            | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)
    fi
    [ -n "$IDENTITY" ] || fail "no Developer ID Application certificate was found in your keychain"
fi

# Notary credentials are settled before the build too.
NOTARY_PROFILE=${UTOPIA_NOTARY_PROFILE:-utopia-notary}
notary() {
    command=$1
    shift
    if [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
        # "@env:" has notarytool read the password from the environment, so it
        # never appears in a command line.
        xcrun notarytool "$command" "$@" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "@env:APPLE_APP_PASSWORD"
    else
        xcrun notarytool "$command" "$@" --keychain-profile "$NOTARY_PROFILE"
    fi
}
if [ "$NOTARIZE" = yes ]; then
    if ! REPLY=$(notary history 2>&1); then
        # Apple's own words say which part was wrong.
        echo "$REPLY" | grep -v '^ *$' | head -5 >&2
        fail "Apple did not accept the notary credentials. See the top of scripts/build.sh for how to give them."
    fi
fi

step "Building the Rust core"
cargo build --release --manifest-path core/Cargo.toml

step "Building the app"
swift build -c release --product Utopia

step "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Utopia "$APP/Contents/MacOS/Utopia"

# The extension host is a Node program that ships inside the app.
mkdir -p "$APP/Contents/Resources/exthost"
cp Resources/exthost/*.js "$APP/Contents/Resources/exthost/"

# The script that puts a downloaded update in place once the app has quit.
mkdir -p "$APP/Contents/Resources/update"
cp Resources/update/install.sh "$APP/Contents/Resources/update/"

ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Utopia</string>
    <key>CFBundleDisplayName</key>
    <string>Utopia</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>
    <string>Utopia</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MACOSX_DEPLOYMENT_TARGET}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>UtopiaUpdateRepository</key>
    <string>${UPDATE_REPO}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Folder</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Text</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.text</string>
                <string>public.source-code</string>
                <string>public.data</string>
            </array>
        </dict>
    </array>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Utopia opens the folders you choose, and the terminal and git commands you run in it work on their files.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Utopia opens the folders you choose, and the terminal and git commands you run in it work on their files.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Utopia opens the folders you choose, and the terminal and git commands you run in it work on their files.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Utopia opens the folders you choose, and the terminal and git commands you run in it work on their files.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>Utopia opens the folders you choose, and the terminal and git commands you run in it work on their files.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Utopia connects to the copy of Utopia on another of your machines when the two are in an alliance.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>A program you ran in Utopia's terminal wants to control another app.</string>
</dict>
</plist>
EOF

step "Signing"
if [ "$RELEASE" = yes ]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
else
    codesign --force --options runtime --sign - "$APP"
fi

if [ "$NOTARIZE" = yes ]; then
    step "Notarizing (Apple usually takes a few minutes)"
    ZIP="build/Utopia-notarize.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    LOG="build/notary.log"
    notary submit "$ZIP" --wait 2>&1 | tee "$LOG"
    rm -f "$ZIP"
    if ! grep -q "status: Accepted" "$LOG"; then
        ID=$(sed -n 's/^ *id: *//p' "$LOG" | head -1)
        [ -n "$ID" ] && notary log "$ID" "build/notary-$ID.json" >/dev/null 2>&1 \
            && echo "Apple's report is in build/notary-$ID.json" >&2
        fail "Apple did not accept the app for notarization"
    fi
    step "Stapling the ticket"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
fi

echo "Built $APP (version $VERSION)"
if [ "$RUN" = yes ]; then
    open "$APP"
fi
