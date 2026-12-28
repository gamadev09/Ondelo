@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"
if not exist "release-out" mkdir "release-out"

if not "%~1"=="" (
    call :dispatch "%~1"
    exit /b !errorlevel!
)

:menu
cls
echo ==========================================================
echo                  Ondelo Dev ^& Release CLI
echo ==========================================================
echo   [1] Compile SharedUI + JVM Tests
echo   [2] Compile Desktop
echo   [3] Run Desktop App
echo   [4] Compile Android + Unit Tests
echo   [5] Run ALL Compile + Test Checks
echo  ----------------------------------------------------------
echo   [6] Build ^& Export Windows Desktop  -^> release-out\Ondelo-windows.exe
echo   [7] Build ^& Export Android Phone    -^> release-out\Ondelo-android.apk
echo   [8] Build ^& Export Android TV       -^> release-out\Ondelo-android-tv.apk
echo   [9] Build ^& Export Tizen TV (.wgt)  -^> release-out\Ondelo-tizen.wgt
echo  [10] Build ^& Export webOS TV (.ipk)  -^> release-out\Ondelo-webos.ipk
echo  [11] Build ^& Export ALL Platforms    -^> release-out\
echo  ----------------------------------------------------------
echo  [12] Git Status ^& Recent Commits
echo   [0] Exit
echo ==========================================================
set /p "choice=Select an option: "

if "%choice%"=="1"  call :shared
if "%choice%"=="2"  call :desktop
if "%choice%"=="3"  call :run_desktop
if "%choice%"=="4"  call :android
if "%choice%"=="5"  call :all
if "%choice%"=="6"  call :export_windows
if "%choice%"=="7"  call :export_android
if "%choice%"=="8"  call :export_android_tv
if "%choice%"=="9"  call :export_tizen
if "%choice%"=="10" call :export_webos
if "%choice%"=="11" call :export_all
if "%choice%"=="12" call :git_info
if "%choice%"=="0"  exit /b 0

echo.
pause
goto :menu

:dispatch
set "cmd=%~1"
if /i "%cmd%"=="shared"      goto :shared
if /i "%cmd%"=="desktop"     goto :desktop
if /i "%cmd%"=="run-desktop" goto :run_desktop
if /i "%cmd%"=="android"     goto :android
if /i "%cmd%"=="all"         goto :all
if /i "%cmd%"=="windows"     goto :export_windows
if /i "%cmd%"=="exe"         goto :export_windows
if /i "%cmd%"=="apk"         goto :export_android
if /i "%cmd%"=="android-tv"  goto :export_android_tv
if /i "%cmd%"=="tizen"       goto :export_tizen
if /i "%cmd%"=="webos"       goto :export_webos
if /i "%cmd%"=="release"     goto :export_all
if /i "%cmd%"=="status"      goto :git_info
echo Unknown command: %cmd%
echo Usage: ondelo.bat [shared^|desktop^|run-desktop^|android^|all^|windows^|apk^|android-tv^|tizen^|webos^|release^|status]
exit /b 1

:shared
echo.
echo [SharedUI] Compiling JVM + Android and running JVM tests...
call gradlew.bat :sharedUi:compileKotlinJvm :sharedUi:compileDebugKotlinAndroid :sharedUi:jvmTest -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:desktop
echo.
echo [Desktop] Compiling Kotlin...
call gradlew.bat :ondelo-desktop:compileKotlin -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:run_desktop
echo.
echo [Desktop] Launching Ondelo Desktop...
call gradlew.bat :ondelo-desktop:run -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:android
echo.
echo [Android] Compiling ProdDebug and running unit tests...
call gradlew.bat :app:compileProdDebugKotlin :app:testProdDebugUnitTest -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:all
echo.
echo [All] Running SharedUI, Desktop, and Android compile + test checks...
call gradlew.bat :sharedUi:compileKotlinJvm :sharedUi:compileDebugKotlinAndroid :sharedUi:jvmTest :ondelo-desktop:compileKotlin :app:compileProdDebugKotlin :app:testProdDebugUnitTest -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:export_windows
echo.
echo [Release: Windows] Building Desktop distributable...
call gradlew.bat :ondelo-desktop:createDistributable -Pbitchord.bundleWear=false --console=plain
if errorlevel 1 exit /b %errorlevel%
set "ISCC_CMD="
for /f "delims=" %%I in ('where iscc 2^>nul') do if not defined ISCC_CMD set "ISCC_CMD=%%I"
if not defined ISCC_CMD if exist "%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe" set "ISCC_CMD=%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe"
if not defined ISCC_CMD if exist "%ProgramFiles%\Inno Setup 6\ISCC.exe" set "ISCC_CMD=%ProgramFiles%\Inno Setup 6\ISCC.exe"
if not defined ISCC_CMD if exist "%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe" set "ISCC_CMD=%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe"
if not defined ISCC_CMD (
    echo ERROR: Inno Setup 6 ^(ISCC.exe^) not found in PATH or standard Program Files paths.
    exit /b 1
)
echo [Release: Windows] Compiling personalized Inno Setup installer...
"!ISCC_CMD!" "ondelo-desktop\installer\Ondelo.iss"
if errorlevel 1 exit /b %errorlevel%
echo Exported: release-out\Ondelo-windows.exe
exit /b 0

:export_android
echo.
echo [Release: Android Phone] Building ProdRelease APK...
call gradlew.bat :app:assembleProdRelease -Pbitchord.bundleWear=false --console=plain
if errorlevel 1 exit /b %errorlevel%
set "PHONE_APK=app\build\outputs\apk\prod\release\app-prod-universal-release.apk"
if not exist "!PHONE_APK!" (
    for %%F in ("app\build\outputs\apk\prod\release\*.apk") do set "PHONE_APK=%%~fF"
)
if not exist "!PHONE_APK!" (
    echo ERROR: No APK found in app\build\outputs\apk\prod\release\
    exit /b 1
)
copy /y "!PHONE_APK!" "release-out\Ondelo-android.apk" >nul
echo Exported: release-out\Ondelo-android.apk
exit /b 0

:export_android_tv
echo.
echo [Release: Android TV] Building Release APK...
call gradlew.bat :ondelo-tv:assembleRelease -Pbitchord.bundleWear=false --console=plain
if errorlevel 1 exit /b %errorlevel%
set "TV_APK="
for %%F in ("ondelo-tv\build\outputs\apk\release\*.apk") do set "TV_APK=%%~fF"
if not defined TV_APK (
    echo ERROR: No APK found in ondelo-tv\build\outputs\apk\release\
    exit /b 1
)
copy /y "!TV_APK!" "release-out\Ondelo-android-tv.apk" >nul
echo Exported: release-out\Ondelo-android-tv.apk
exit /b 0

:export_tizen
echo.
echo [Release: Samsung Tizen] Building ^& packaging .wgt...
pushd ondelo-tizen
call pnpm run build
if errorlevel 1 (
    popd
    exit /b 1
)
where tizen >nul 2>&1
if errorlevel 1 (
    echo ERROR: 'tizen' CLI not found in PATH. Install Tizen Studio CLI to package .wgt.
    popd
    exit /b 1
)
call tizen package -t wgt -- dist
if errorlevel 1 (
    popd
    exit /b 1
)
popd
set "TIZEN_WGT="
for %%F in ("ondelo-tizen\dist\*.wgt") do set "TIZEN_WGT=%%~fF"
if not defined TIZEN_WGT (
    for %%F in ("ondelo-tizen\*.wgt") do set "TIZEN_WGT=%%~fF"
)
if not defined TIZEN_WGT (
    echo ERROR: No .wgt found in ondelo-tizen\
    exit /b 1
)
copy /y "!TIZEN_WGT!" "release-out\Ondelo-tizen.wgt" >nul
echo Exported: release-out\Ondelo-tizen.wgt
exit /b 0

:export_webos
echo.
echo [Release: LG webOS] Building ^& packaging .ipk...
pushd ondelo-webos
call pnpm run build
if errorlevel 1 (
    popd
    exit /b 1
)
where ares-package >nul 2>&1
if errorlevel 1 (
    echo ERROR: 'ares-package' CLI not found in PATH. Install @webos-tools/cli to package .ipk.
    popd
    exit /b 1
)
call ares-package dist -o dist
if errorlevel 1 (
    popd
    exit /b 1
)
popd
set "WEBOS_IPK="
for %%F in ("ondelo-webos\dist\*.ipk") do set "WEBOS_IPK=%%~fF"
if not defined WEBOS_IPK (
    for %%F in ("ondelo-webos\*.ipk") do set "WEBOS_IPK=%%~fF"
)
if not defined WEBOS_IPK (
    echo ERROR: No .ipk found in ondelo-webos\
    exit /b 1
)
copy /y "!WEBOS_IPK!" "release-out\Ondelo-webos.ipk" >nul
echo Exported: release-out\Ondelo-webos.ipk
exit /b 0

:export_all
echo.
echo [Release: ALL] Building and exporting every platform to release-out\...
call :export_windows    || exit /b 1
call :export_android    || exit /b 1
call :export_android_tv || exit /b 1
call :export_tizen      || exit /b 1
call :export_webos      || exit /b 1
echo.
echo All binaries exported to release-out\:
dir /b release-out
exit /b 0

:git_info
echo.
git status -sb
echo.
git log -n 10 --oneline
exit /b %errorlevel%
