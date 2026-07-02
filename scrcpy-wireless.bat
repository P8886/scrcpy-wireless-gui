@echo off
setlocal
cd /d "%~dp0"

set "PHONE_IP=192.168.124.23"
set "ADB_PORT=5555"
set "USB_SERIAL="

for /f "skip=1 tokens=1,2" %%A in ('adb devices') do (
    if "%%B"=="device" (
        echo %%A | find ":" >nul
        if errorlevel 1 set "USB_SERIAL=%%A"
    )
)

if defined USB_SERIAL (
    for /f "tokens=9" %%I in ('adb -s %USB_SERIAL% shell ip route ^| findstr /c:" dev wlan0 " ^| findstr /c:" src "') do set "PHONE_IP=%%I"
    adb -s %USB_SERIAL% tcpip %ADB_PORT%
    timeout /t 2 /nobreak >nul
)

adb connect %PHONE_IP%:%ADB_PORT%
scrcpy -s %PHONE_IP%:%ADB_PORT%
