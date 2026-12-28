@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

if not "%~1"=="" (
    call :dispatch "%~1"
    exit /b !errorlevel!
)

:menu
cls
echo ==================================================
echo                Ondelo Dev CLI (.bat)
echo ==================================================
echo   [1] Compile SharedUI + JVM tests
echo   [2] Compile Desktop
echo   [3] Run Desktop App
echo   [4] Package Desktop Windows .exe
echo   [5] Compile Android + Unit Tests
echo   [6] Build Android Debug APK
echo   [7] Run ALL Compile + Test Checks
echo   [8] Git Status ^& Recent Commits
echo   [0] Exit
echo ==================================================
set /p "choice=Select an option: "

if "%choice%"=="1" call :shared
if "%choice%"=="2" call :desktop
if "%choice%"=="3" call :run_desktop
if "%choice%"=="4" call :package_exe
if "%choice%"=="5" call :android
if "%choice%"=="6" call :apk
if "%choice%"=="7" call :all
if "%choice%"=="8" call :git_info
if "%choice%"=="0" exit /b 0

echo.
pause
goto :menu

:dispatch
set "cmd=%~1"
if /i "%cmd%"=="shared"      goto :shared
if /i "%cmd%"=="desktop"     goto :desktop
if /i "%cmd%"=="run-desktop" goto :run_desktop
if /i "%cmd%"=="exe"         goto :package_exe
if /i "%cmd%"=="android"     goto :android
if /i "%cmd%"=="apk"         goto :apk
if /i "%cmd%"=="all"         goto :all
if /i "%cmd%"=="status"      goto :git_info
echo Unknown command: %cmd%
echo Usage: ondelo.bat [shared^|desktop^|run-desktop^|exe^|android^|apk^|all^|status]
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

:package_exe
echo.
echo [Desktop] Packaging Windows .exe...
call gradlew.bat :ondelo-desktop:packageExe -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:android
echo.
echo [Android] Compiling ProdDebug and running unit tests...
call gradlew.bat :app:compileProdDebugKotlin :app:testProdDebugUnitTest -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:apk
echo.
echo [Android] Building ProdDebug APK...
call gradlew.bat :app:assembleProdDebug -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:all
echo.
echo [All] Running SharedUI, Desktop, and Android compile + test checks...
call gradlew.bat :sharedUi:compileKotlinJvm :sharedUi:compileDebugKotlinAndroid :sharedUi:jvmTest :ondelo-desktop:compileKotlin :app:compileProdDebugKotlin :app:testProdDebugUnitTest -Pbitchord.bundleWear=false --console=plain
exit /b %errorlevel%

:git_info
echo.
git status -sb
echo.
git log -n 10 --oneline
exit /b %errorlevel%
