@echo off
setlocal EnableExtensions EnableDelayedExpansion
title Vaultly - flutter run

rem ============================================================
rem  Vaultly one-click launcher
rem  Usage:
rem    run.bat               - ensure a device, then pub get + flutter run
rem    run.bat -d <device>   - run on a specific device
rem    run.bat --release     - extra args are passed to flutter run
rem
rem  Auto device: if no device is connected, starts the Android
rem  emulator (AVD below, default pixel6) and waits for boot.
rem  Wireless ADB connections are dropped on every run first, so
rem  only USB devices or a running emulator count as "existing".
rem  If a running emulator is found later, flutter run is pinned
rem  to it with -d so wireless phones that auto-reconnect (mDNS)
rem  cannot trigger the multi-device selection prompt.
rem
rem  NOTE: keep this file ASCII + CRLF. Chinese comments (UTF-8)
rem  get misparsed by cmd on a GBK console, and LF-only endings
rem  break batch parsing - both cause bogus "not recognized" errors.
rem ============================================================

set "AVD_NAME=pixel6"
set "BOOT_TIMEOUT_SECS=180"

rem ---- Locate Flutter SDK: project-pinned 3.47.9 (Dart 3.13.7), fallback PATH ----
set "FLUTTER=%USERPROFILE%\flutter-3.47.9\flutter\bin\flutter.bat"
if not exist "%FLUTTER%" (
    for /f "delims=" %%i in ('where flutter.bat 2^>nul') do set "FLUTTER=%%i"
)
if not exist "%FLUTTER%" (
    echo [X] Flutter SDK not found.
    echo     Expected: %USERPROFILE%\flutter-3.47.9\flutter\bin\flutter.bat
    echo     Or edit the FLUTTER variable in this file to your bin\flutter.bat.
    echo     Note: this project requires Dart SDK 3.13.7 - older SDKs will not work.
    pause
    exit /b 1
)

rem ---- Locate Android SDK / adb from android\local.properties (written by flutter pub get) ----
set "SDK_DIR="
if exist "android\local.properties" (
    for /f "tokens=1,* delims==" %%a in ('findstr /b "sdk.dir" android\local.properties') do set "SDK_DIR=%%b"
)
if defined SDK_DIR (
    set "SDK_DIR=!SDK_DIR:\:=:!"
    set "SDK_DIR=!SDK_DIR:\=\!"
)
set "ADB="
if defined SDK_DIR if exist "!SDK_DIR!\platform-tools\adb.exe" set "ADB=!SDK_DIR!\platform-tools\adb.exe"
if not defined ADB (
    for /f "delims=" %%i in ('where adb 2^>nul') do set "ADB=%%i"
)
set "EMU="
if defined SDK_DIR if exist "!SDK_DIR!\emulator\emulator.exe" set "EMU=!SDK_DIR!\emulator\emulator.exe"

rem ---- Drop all wireless ADB connections (incl. stale offline entries) ----
rem With no arguments this only touches TCP/IP connections, so USB
rem devices and an already-running emulator window are left alone.
if defined ADB (
    "%ADB%" disconnect >nul 2>&1
)

rem ---- Ensure a device is connected; auto-start emulator if not ----
rem EMU_SERIAL records the first emulator found (running or started
rem below) so flutter run can be pinned to it later. Serials that
rem contain ":" are IP:port wireless devices - ignored here, because
rem mDNS auto-reconnect can bring them back seconds after the
rem disconnect above and must not suppress the emulator launch.
set "DEVICE_READY=0"
set "EMU_SERIAL="
if defined ADB (
    for /f "skip=1 tokens=1,2" %%a in ('"%ADB%" devices 2^>nul') do (
        if "%%b"=="device" (
            echo %%a| findstr /c:":" >nul || (
                set "DEVICE_READY=1"
                echo %%a| findstr /b "emulator-" >nul && if not defined EMU_SERIAL set "EMU_SERIAL=%%a"
            )
        )
    )
)

if "!DEVICE_READY!"=="1" (
    echo [device] USB device or running emulator detected, skipping emulator launch.
) else if defined EMU (
    echo [device] none found - starting Android emulator "%AVD_NAME%" ...
    echo          ^(first cold boot can take 1-2 minutes; the window that opens is the emulator^)
    start "Vaultly-emulator" "!EMU!" -avd %AVD_NAME%
    if defined ADB call :WAIT_BOOT
) else (
    echo [!] No device connected and emulator.exe was not located.
    echo     Start an emulator from Android Studio Device Manager, or plug in a
    echo     phone with USB debugging on, then run this script again.
)

rem ---- China mirrors for pub deps and Flutter engine artifacts ----
set "PUB_HOSTED_URL=https://pub.flutter-io.cn"
set "FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn"

rem ---- Run from the directory this script lives in (project root) ----
cd /d "%~dp0"

echo.
echo ==============================================
echo   Vaultly  ^(Flutter: %FLUTTER%^)
echo ==============================================
echo.
echo [1/2] pub get ...
call "%FLUTTER%" pub get
if errorlevel 1 (
    echo [X] pub get failed. Check network / mirror settings and retry.
    pause
    exit /b 1
)

rem Pin flutter run to the emulator when one is known and the caller
rem did not pass -d as the first argument; a wireless phone that
rem auto-reconnects mid-run must not trigger device selection.
set "RUN_DEVICE_ARGS="
if defined EMU_SERIAL if not "%~1"=="-d" set "RUN_DEVICE_ARGS=-d !EMU_SERIAL!"

echo.
echo [2/2] flutter run  ^(press r for hot reload, q to quit^)
call "%FLUTTER%" run %* !RUN_DEVICE_ARGS!
set "RC=%ERRORLEVEL%"

echo.
if not "%RC%"=="0" (
    echo [!] flutter run exited with code %RC%.
    echo     Common causes:
    echo     1. Emulator failed to start - check the emulator window for errors,
    echo       or start one manually from Android Studio Device Manager.
    echo     2. Platform-channel changes need a full reinstall - hot reload
    echo        does not apply them.
)
pause
exit /b %RC%

rem ---- Subroutine: wait for the emulator we just started to finish booting ----
rem All adb calls target the emulator serial explicitly: wireless phones
rem can auto-reconnect via mDNS at any moment, and a plain "adb shell"
rem with 2+ devices attached fails with "more than one device" (stderr
rem suppressed), which used to spin the dots long after boot completed.
rem TRIES/MAXTRIES budget (BOOT_TIMEOUT_SECS/3 polls) covers both the
rem wait-for-serial and the wait-for-boot phases together.
:WAIT_BOOT
set "EMU_SERIAL="
set /a MAXTRIES=%BOOT_TIMEOUT_SECS% / 3
set /a TRIES=0

:WAIT_SERIAL
set /a TRIES+=1
if !TRIES! GEQ !MAXTRIES! (
    echo.
    echo [!] Emulator did not appear in adb within %BOOT_TIMEOUT_SECS%s - continuing anyway.
    goto :eof
)
for /f "skip=1 tokens=1,2" %%a in ('"%ADB%" devices 2^>nul') do (
    if "%%b"=="device" echo %%a| findstr /b "emulator-" >nul && if not defined EMU_SERIAL set "EMU_SERIAL=%%a"
)
if not defined EMU_SERIAL (
    <nul set /p "=."
    ping -n 4 127.0.0.1 >nul
    goto WAIT_SERIAL
)

:WAIT_LOOP
set /a TRIES+=1
set "BOOTED="
for /f "delims=" %%b in ('"%ADB%" -s !EMU_SERIAL! shell getprop sys.boot_completed 2^>nul') do set "BOOTED=%%b"
if "!BOOTED:~0,1!"=="1" (
    echo.
    echo [device] emulator boot completed ^(serial: !EMU_SERIAL!^).
    timeout /t 3 /nobreak >nul 2>&1
    goto :eof
)
if !TRIES! GEQ !MAXTRIES! (
    echo.
    echo [!] Emulator boot wait timed out after %BOOT_TIMEOUT_SECS%s - continuing anyway.
    goto :eof
)
<nul set /p "=."
ping -n 4 127.0.0.1 >nul
goto WAIT_LOOP
