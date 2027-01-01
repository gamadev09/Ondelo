#!/usr/bin/env bash
# Ondelo Dev & Release CLI for macOS/Unix (interactive menu + direct commands).
# Builds the Kotlin Compose Desktop app for macOS and packages it into a
# personalized .dmg using macOS/dmg-design/ + dmgbuild, alongside native iOS,
# Android, Android TV, Tizen, and webOS targets.
#
#   ./macOS/release.sh                  # Interactive menu
#   ./macOS/release.sh [command]        # Run a single command directly
#
# Also works when run from inside macOS/:
#   ./release.sh
#
# For a signed & notarized macOS DMG:
#
#   xcrun notarytool store-credentials ondelo   # once; keeps login in Keychain
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=ondelo ./macOS/release.sh macos
#
# The DMG window's look is in macOS/dmg-design/. Needs internet to fetch dmgbuild.
set -u

MACOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$MACOS_DIR/.." && pwd)"
cd "$ROOT_DIR" || exit 1
mkdir -p "$ROOT_DIR/release-out"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

run_gradle() {
    if [ ! -x "$ROOT_DIR/gradlew" ]; then
        chmod +x "$ROOT_DIR/gradlew" || return $?
    fi
    "$ROOT_DIR/gradlew" "$@" -Pbitchord.bundleWear=false --console=plain
}

require_xcode() {
    if [ "$(uname -s)" != "Darwin" ]; then
        echo "ERROR: Xcode builds require macOS."
        return 1
    fi
    if ! command -v xcodebuild >/dev/null 2>&1; then
        echo "ERROR: 'xcodebuild' not found in PATH. Install Xcode and Command Line Tools."
        return 1
    fi
}

require_pnpm() {
    if ! command -v pnpm >/dev/null 2>&1; then
        echo "ERROR: 'pnpm' not found in PATH. Install pnpm to build TV web apps."
        return 1
    fi
}

first_file() {
    local dir="$1"
    local pattern="$2"
    if [ ! -d "$dir" ]; then
        return 1
    fi
    find "$dir" -maxdepth 1 -type f -name "$pattern" | sort | head -n 1
}

# ---------------------------------------------------------------------------
# Compile & Test Commands
# ---------------------------------------------------------------------------

cmd_shared() {
    echo ""
    echo "[SharedUI] Compiling JVM + Android and running JVM tests..."
    run_gradle :sharedUi:compileKotlinJvm :sharedUi:compileDebugKotlinAndroid :sharedUi:jvmTest
}

cmd_desktop() {
    echo ""
    echo "[Desktop] Compiling Kotlin..."
    run_gradle :ondelo-desktop:compileKotlin
}

cmd_run_desktop() {
    echo ""
    echo "[Desktop] Launching Ondelo Desktop..."
    run_gradle :ondelo-desktop:run
}

cmd_android() {
    echo ""
    echo "[Android] Compiling ProdDebug and running unit tests..."
    run_gradle :app:compileProdDebugKotlin :app:testProdDebugUnitTest
}

cmd_ios_build() {
    echo ""
    echo "[iOS] Building Debug for Simulator (unsigned)..."
    require_xcode || return 1
    xcodebuild \
        -project "$ROOT_DIR/iOS/Ondelo.xcodeproj" \
        -target Ondelo \
        -configuration Debug \
        -sdk iphonesimulator \
        -derivedDataPath "$ROOT_DIR/build/xcode-ios-sim" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        build
}

cmd_all() {
    echo ""
    echo "[All] Running SharedUI, Desktop, and Android compile + test checks..."
    run_gradle \
        :sharedUi:compileKotlinJvm \
        :sharedUi:compileDebugKotlinAndroid \
        :sharedUi:jvmTest \
        :ondelo-desktop:compileKotlin \
        :app:compileProdDebugKotlin \
        :app:testProdDebugUnitTest || return $?

    if [ "$(uname -s)" = "Darwin" ] && command -v xcodebuild >/dev/null 2>&1; then
        cmd_ios_build || return $?
    else
        echo ""
        echo "[All] Note: Skipping iOS Xcode check (requires macOS + xcodebuild)."
    fi
}

# ---------------------------------------------------------------------------
# Release / Export Commands -> release-out/
# ---------------------------------------------------------------------------

export_macos() {
    echo ""
    echo "[Release: macOS] Building Kotlin Compose Desktop app & packaging personalized DMG..."
    if [ "$(uname -s)" != "Darwin" ]; then
        echo "ERROR: Packaging the macOS DMG requires macOS."
        return 1
    fi

    run_gradle :ondelo-desktop:createDistributable || return $?

    local src_app="$ROOT_DIR/ondelo-desktop/build/compose/binaries/main/app/Ondelo.app"
    if [ ! -d "$src_app" ]; then
        src_app="$(find "$ROOT_DIR/ondelo-desktop/build/compose/binaries/main/app" -maxdepth 1 -type d -name "*.app" | sort | head -n 1)"
    fi
    if [ -z "$src_app" ] || [ ! -d "$src_app" ]; then
        echo "ERROR: No .app bundle found in ondelo-desktop/build/compose/binaries/main/app/"
        return 1
    fi

    local identity="${SIGN_IDENTITY:-}"
    local out="$MACOS_DIR/build"
    rm -rf "$out"
    mkdir -p "$out/dmg" || return $?

    local app="$out/dmg/Ondelo.app"
    ditto "$src_app" "$app" || return $?

    local icon_src="$ROOT_DIR/ondelo-desktop/resources/macos/AppIcon.icon"
    if [ -d "$icon_src" ] && command -v xcrun >/dev/null 2>&1; then
        echo "[Release: macOS] Compiling Liquid Glass AppIcon.icon with actool..."
        xcrun actool "$icon_src" \
            --compile "$app/Contents/Resources" \
            --output-format human-readable-text \
            --notices --warnings --errors \
            --output-partial-info-plist "$out/icon-info.plist" \
            --app-icon AppIcon \
            --include-all-app-icons \
            --enable-on-demand-resources NO \
            --development-region en \
            --target-device mac \
            --minimum-deployment-target 14.0 \
            --platform macosx || return $?
        /usr/libexec/PlistBuddy -c "Set :CFBundleIconName AppIcon" "$app/Contents/Info.plist" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$app/Contents/Info.plist" || return $?
        /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$app/Contents/Info.plist" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$app/Contents/Info.plist" || return $?
        rm -f "$app/Contents/Resources/Ondelo.icns"
        rm -rf "$app/Contents/app/resources/AppIcon.icon"
    fi

    if [ -n "$identity" ] && [ "$identity" != "-" ]; then
        codesign --force --deep --options runtime --timestamp --sign "$identity" "$app" || return $?
    fi

    local dmg="$out/Ondelo-macos.dmg"
    python3 -m venv "$out/tools" || return $?
    "$out/tools/bin/pip" install --quiet --disable-pip-version-check dmgbuild==1.6.5 || return $?
    "$out/tools/bin/dmgbuild" -s "$MACOS_DIR/dmg-design/settings.py" -D app="$app" \
        -D icon="$MACOS_DIR/dmg-design/disk.icns" \
        -D background="$MACOS_DIR/dmg-design/background.png" Ondelo "$dmg" > "$out/dmg.log" || return $?

    if [ -n "$identity" ] && [ "$identity" != "-" ]; then
        codesign --timestamp --sign "$identity" "$dmg" || return $?
        if [ -n "${NOTARY_PROFILE:-}" ]; then
            xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait || return $?
            xcrun stapler staple "$dmg" || return $?
        fi
    fi

    rm -rf "$out/dmg" "$out/tools"
    cp -f "$dmg" "$ROOT_DIR/release-out/Ondelo-macos.dmg" || return $?
    echo "Exported: release-out/Ondelo-macos.dmg (also at macOS/build/Ondelo-macos.dmg)"
}

export_ios() {
    echo ""
    echo "[Release: iOS] Building unsigned Release .ipa..."
    require_xcode || return 1
    local ios_build="$ROOT_DIR/build/ios-release"
    local stage_dir="$ROOT_DIR/build/ios-ipa-stage"
    local out_ipa="$ROOT_DIR/release-out/Ondelo-ios.ipa"

    rm -rf "$ios_build" "$stage_dir"
    mkdir -p "$ios_build" "$stage_dir/Payload" || return $?

    xcodebuild \
        -project "$ROOT_DIR/iOS/Ondelo.xcodeproj" \
        -target Ondelo \
        -configuration Release \
        -sdk iphoneos \
        CONFIGURATION_BUILD_DIR="$ios_build" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGN_IDENTITY="" \
        AD_HOC_CODE_SIGNING_ALLOWED=YES \
        build || return $?

    if [ ! -d "$ios_build/Ondelo.app" ]; then
        echo "ERROR: Ondelo.app not found in $ios_build"
        return 1
    fi

    cp -R "$ios_build/Ondelo.app" "$stage_dir/Payload/" || return $?
    rm -f "$out_ipa"
    (cd "$stage_dir" && zip -qry "$out_ipa" Payload) || return $?
    rm -rf "$stage_dir"
    echo "Exported: release-out/Ondelo-ios.ipa"
}

export_linux() {
    echo ""
    echo "[Release: Linux] Building Desktop distributable & AppImage..."
    if [ "$(uname -s)" != "Linux" ]; then
        echo "ERROR: Linux AppImage packaging requires a Linux host."
        return 1
    fi
    run_gradle :ondelo-desktop:createDistributable || return $?

    local app_dir="$ROOT_DIR/build/AppDir"
    local out_appimage="$ROOT_DIR/release-out/Ondelo-linux.AppImage"
    rm -rf "$app_dir"
    mkdir -p "$app_dir/usr" || return $?
    cp -r "$ROOT_DIR/ondelo-desktop/build/compose/binaries/main/app/Ondelo/"* "$app_dir/usr/" || return $?
    cp "$ROOT_DIR/ondelo-desktop/src/main/resources/icon.png" "$app_dir/ondelo.png" || return $?

    cat > "$app_dir/Ondelo.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Ondelo
Exec=AppRun
Icon=ondelo
Categories=AudioVideo;Audio;Player;
EOF

    cat > "$app_dir/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "${0}")")"
exec "$HERE/usr/bin/Ondelo" "$@"
EOF
    chmod +x "$app_dir/AppRun" || return $?

    if command -v appimagetool >/dev/null 2>&1; then
        rm -f "$out_appimage"
        ARCH=x86_64 appimagetool --appimage-extract-and-run "$app_dir" "$out_appimage" || return $?
        echo "Exported: release-out/Ondelo-linux.AppImage"
    elif [ -x "$ROOT_DIR/appimagetool" ]; then
        rm -f "$out_appimage"
        ARCH=x86_64 "$ROOT_DIR/appimagetool" --appimage-extract-and-run "$app_dir" "$out_appimage" || return $?
        echo "Exported: release-out/Ondelo-linux.AppImage"
    else
        echo "ERROR: 'appimagetool' not found in PATH or repo root. AppDir staged at build/AppDir."
        return 1
    fi
}

export_android() {
    echo ""
    echo "[Release: Android Phone] Building ProdRelease APK..."
    run_gradle :app:assembleProdRelease || return $?
    local phone_apk="$ROOT_DIR/app/build/outputs/apk/prod/release/app-prod-universal-release.apk"
    if [ ! -f "$phone_apk" ]; then
        phone_apk="$(first_file "$ROOT_DIR/app/build/outputs/apk/prod/release" "*.apk")"
    fi
    if [ -z "$phone_apk" ] || [ ! -f "$phone_apk" ]; then
        echo "ERROR: No APK found in app/build/outputs/apk/prod/release/"
        return 1
    fi
    cp -f "$phone_apk" "$ROOT_DIR/release-out/Ondelo-android.apk" || return $?
    echo "Exported: release-out/Ondelo-android.apk"
}

export_android_tv() {
    echo ""
    echo "[Release: Android TV] Building Release APK..."
    run_gradle :ondelo-tv:assembleRelease || return $?
    local tv_apk
    tv_apk="$(first_file "$ROOT_DIR/ondelo-tv/build/outputs/apk/release" "*.apk")"
    if [ -z "$tv_apk" ] || [ ! -f "$tv_apk" ]; then
        echo "ERROR: No APK found in ondelo-tv/build/outputs/apk/release/"
        return 1
    fi
    cp -f "$tv_apk" "$ROOT_DIR/release-out/Ondelo-android-tv.apk" || return $?
    echo "Exported: release-out/Ondelo-android-tv.apk"
}

export_tizen() {
    echo ""
    echo "[Release: Samsung Tizen] Building & packaging .wgt..."
    require_pnpm || return 1
    (cd "$ROOT_DIR/ondelo-tizen" && pnpm run build) || return $?

    local out_wgt="$ROOT_DIR/release-out/Ondelo-tizen.wgt"
    if command -v tizen >/dev/null 2>&1; then
        (cd "$ROOT_DIR/ondelo-tizen" && tizen package -t wgt -- dist) || return $?
        local tizen_wgt
        tizen_wgt="$(first_file "$ROOT_DIR/ondelo-tizen/dist" "*.wgt")"
        if [ -z "$tizen_wgt" ]; then
            tizen_wgt="$(first_file "$ROOT_DIR/ondelo-tizen" "*.wgt")"
        fi
        if [ -z "$tizen_wgt" ] || [ ! -f "$tizen_wgt" ]; then
            echo "ERROR: No .wgt found in ondelo-tizen/"
            return 1
        fi
        cp -f "$tizen_wgt" "$out_wgt" || return $?
        echo "Exported: release-out/Ondelo-tizen.wgt"
    else
        echo "Note: 'tizen' CLI not found in PATH. Packaging unsigned .wgt via zip..."
        rm -f "$out_wgt"
        (cd "$ROOT_DIR/ondelo-tizen/dist" && zip -qry "$out_wgt" .) || return $?
        echo "Exported (unsigned): release-out/Ondelo-tizen.wgt"
    fi
}

export_webos() {
    echo ""
    echo "[Release: LG webOS] Building & packaging .ipk..."
    require_pnpm || return 1
    (cd "$ROOT_DIR/ondelo-webos" && pnpm run build) || return $?
    if ! command -v ares-package >/dev/null 2>&1; then
        echo "ERROR: 'ares-package' CLI not found in PATH. Install @webos-tools/cli (npm install -g @webos-tools/cli)."
        return 1
    fi
    (cd "$ROOT_DIR/ondelo-webos" && ares-package dist -o dist) || return $?
    local webos_ipk
    webos_ipk="$(first_file "$ROOT_DIR/ondelo-webos/dist" "*.ipk")"
    if [ -z "$webos_ipk" ]; then
        webos_ipk="$(first_file "$ROOT_DIR/ondelo-webos" "*.ipk")"
    fi
    if [ -z "$webos_ipk" ] || [ ! -f "$webos_ipk" ]; then
        echo "ERROR: No .ipk found in ondelo-webos/"
        return 1
    fi
    cp -f "$webos_ipk" "$ROOT_DIR/release-out/Ondelo-webos.ipk" || return $?
    echo "Exported: release-out/Ondelo-webos.ipk"
}

export_all() {
    echo ""
    echo "[Release: ALL] Building and exporting platforms for $(uname -s) to release-out/..."
    if [ "$(uname -s)" = "Darwin" ]; then
        export_macos      || return $?
        export_ios        || return $?
    elif [ "$(uname -s)" = "Linux" ]; then
        export_linux      || return $?
    fi
    export_android    || return $?
    export_android_tv || return $?
    export_tizen      || return $?
    export_webos      || return $?
    echo ""
    echo "All binaries exported to release-out/:"
    ls -lh "$ROOT_DIR/release-out"
}

cmd_git_info() {
    echo ""
    git status -sb
    echo ""
    git log -n 10 --oneline
}

print_usage() {
    cat <<'EOF'
Usage: ./macOS/release.sh [command]

Compile & Test Commands:
  shared                 Compile SharedUI (JVM + Android) & run JVM tests
  desktop                Compile Kotlin Desktop (macOS/Win/Linux)
  run-desktop            Launch Ondelo Kotlin Desktop app
  android                Compile Android ProdDebug & run unit tests
  ios-build | ios-sim    Build iOS Debug for Simulator (unsigned, macOS)
  all                    Run SharedUI, Desktop, Android (+ iOS on macOS)

Release / Export Commands (-> release-out/):
  macos | dmg            Build Kotlin Desktop & export personalized macOS DMG
  ios | ipa              Build & export unsigned iOS Release .ipa
  linux | appimage       Build & export Linux .AppImage (Linux only)
  apk                    Build & export Android Phone ProdRelease .apk
  android-tv             Build & export Android TV Release .apk
  tizen                  Build & export Samsung Tizen .wgt (unsigned zip if no CLI)
  webos                  Build & export LG webOS .ipk (requires ares-package)
  release                Build & export all platforms supported on this host

Other:
  status                 Show git status & last 10 commits
  help | -h | --help     Show this help message
EOF
}

dispatch() {
    local raw_cmd="$1"
    local cmd
    cmd="$(printf '%s' "$raw_cmd" | tr '[:upper:]' '[:lower:]')"
    case "$cmd" in
        shared)                cmd_shared ;;
        desktop)               cmd_desktop ;;
        run-desktop)           cmd_run_desktop ;;
        android)               cmd_android ;;
        ios-build|ios-sim)     cmd_ios_build ;;
        all)                   cmd_all ;;
        macos|dmg)             export_macos ;;
        ios|ipa)               export_ios ;;
        linux|appimage)        export_linux ;;
        apk)                   export_android ;;
        android-tv)            export_android_tv ;;
        tizen)                 export_tizen ;;
        webos)                 export_webos ;;
        release)               export_all ;;
        status)                cmd_git_info ;;
        help|-h|--help)        print_usage ;;
        *)
            echo "Unknown command: $raw_cmd"
            echo ""
            print_usage
            return 1
            ;;
    esac
}

show_menu() {
    if [ -t 1 ]; then
        clear
    fi
    cat <<'EOF'
==========================================================
                 Ondelo Dev & Release CLI
==========================================================
  [1] Compile SharedUI + JVM Tests
  [2] Compile Desktop (Kotlin — macOS/Win/Linux)
  [3] Run Desktop App (Kotlin)
  [4] Compile Android + Unit Tests
  [5] Compile iOS App (Simulator, Debug)
  [6] Run ALL Compile + Test Checks
 ----------------------------------------------------------
  [7] Build & Export macOS (.dmg)       -> release-out/Ondelo-macos.dmg
  [8] Build & Export iOS (.ipa)         -> release-out/Ondelo-ios.ipa
  [9] Build & Export Android Phone      -> release-out/Ondelo-android.apk
 [10] Build & Export Android TV         -> release-out/Ondelo-android-tv.apk
 [11] Build & Export Tizen TV (.wgt)    -> release-out/Ondelo-tizen.wgt
 [12] Build & Export webOS TV (.ipk)    -> release-out/Ondelo-webos.ipk
 [13] Build & Export ALL Platforms      -> release-out/
 ----------------------------------------------------------
 [14] Git Status & Recent Commits
  [0] Exit
==========================================================
EOF
}

if [ $# -gt 0 ]; then
    dispatch "$1"
    exit $?
fi

while true; do
    show_menu
    if ! IFS= read -r -p "Select an option: " choice; then
        echo ""
        exit 0
    fi

    case "$choice" in
        1)  cmd_shared ;;
        2)  cmd_desktop ;;
        3)  cmd_run_desktop ;;
        4)  cmd_android ;;
        5)  cmd_ios_build ;;
        6)  cmd_all ;;
        7)  export_macos ;;
        8)  export_ios ;;
        9)  export_android ;;
        10) export_android_tv ;;
        11) export_tizen ;;
        12) export_webos ;;
        13) export_all ;;
        14) cmd_git_info ;;
        0)  exit 0 ;;
        *)  echo "Invalid option: $choice" ;;
    esac

    echo ""
    if ! IFS= read -r -p "Press Enter to continue..." _; then
        echo ""
        exit 0
    fi
done
