@echo off
setlocal EnableExtensions
chcp 65001 >nul
title ADB ^<^> Burp Suite Connector (CMD)

set "HERE=%~dp0"
set "PS1=%HERE%adb_burp.ps1"
set "DEVLIST=%TEMP%\adb_burp_devices.tmp"
set "SERIAL="

if not exist "%PS1%" (
  echo [-] adb_burp.ps1 tidak ditemukan di %HERE%
  exit /b 1
)

rem --- CLI passthrough: semua argumen diteruskan ke versi PowerShell ---
if not "%~1"=="" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
  exit /b %ERRORLEVEL%
)

rem --- Hindari loop tak terbatas bila stdin di-pipe / non-interaktif ---
for /f %%I in ('powershell -NoProfile -Command "[Console]::IsInputRedirected" ^<nul') do set "STDIN_REDIR=%%I"
if /I "%STDIN_REDIR%"=="True" (
  echo [!] Mode non-interaktif terdeteksi ^(stdin ter-redirect^).
  echo     Menu interaktif butuh terminal asli; gunakan argumen CLI, misalnya:
  echo       adb_burp.bat -Action connect
  exit /b 1
)

call :ListDevices
goto Menu

:ListDevices
rem Tulis ke file dengan stdin=<nul supaya tidak memakan input menu saat di-pipe
adb devices <nul >"%DEVLIST%" 2>nul
exit /b

:AutoSerial
set "SERIAL="
set "DEVICE_COUNT=0"
for /f "skip=1 tokens=1,2" %%A in ('type "%DEVLIST%"') do (
  if "%%B"=="device" (
    set /a DEVICE_COUNT+=1
    set "SERIAL=%%A"
  )
)
exit /b

:Menu
cls
echo ========================================
echo    ADB ^<^> BURP  (INTERACTIVE / CMD)
echo ========================================
if defined SERIAL echo   Device aktif: %SERIAL%
echo.
echo   [1] Connect   (Normal / ShortLeaf / LAN)
echo   [2] Disconnect
echo   [3] Status
echo   [4] Diagnosa cepat
echo   [5] Install CA cert
echo   [6] Generate / install Burp Short CA (root)
echo   [7] Ganti Serial device
echo   [8] APEX CA inject (Android 14 / -202 / Knox-safe, tanpa reboot)
echo   [0] Keluar
echo.
set "C=1"
set /p "C=Pilih menu [1]: "
if /I "%C%"=="0" exit /b 0
if /I "%C%"=="q" exit /b 0
if /I "%C%"=="exit" exit /b 0

if "%C%"=="7" goto PilihSerial
if not defined SERIAL (
  call :AutoSerial
  if not defined SERIAL (
    echo [-] Tidak ada device Android yang ready. Cek USB debugging / authorize.
    pause
    goto Menu
  )
  if not "%DEVICE_COUNT%"=="1" (
    echo [!] Ada %DEVICE_COUNT% device, pilih satu lewat menu [7].
    pause
    goto Menu
  )
)

if "%C%"=="1" goto Connect
if "%C%"=="2" goto Disconnect
if "%C%"=="3" goto Status
if "%C%"=="4" goto Diagnose
if "%C%"=="5" goto Cert
if "%C%"=="6" goto ShortCA
if "%C%"=="8" goto ApexCA
echo [!] Menu '%C%' tidak dikenal
pause
goto Menu

:PilihSerial
call :ListDevices
echo.
echo Daftar device:
for /f "skip=1 tokens=1,2" %%A in ('type "%DEVLIST%"') do if "%%B"=="device" echo   %%A
set "SERIAL="
set /p "SERIAL=Masukkan serial (kosongkan = auto): "
if not defined SERIAL call :AutoSerial
goto Menu

:Connect
echo.
echo -- Mode connect --
echo   [1] Normal     (recommended: adb reverse -^> Burp 127.0.0.1:8080 langsung)
echo   [2] ShortLeaf  (fallback: WebView 159+ / -213, lewat forwarder :9090)
echo   [3] LAN        (proxy ke IP PC, Burp bind All interfaces)
set "M=1"
set /p "M=Pilih mode [1=Normal / 2=ShortLeaf / 3=LAN, Enter=1]: "
set "PORT=8080"
set /p "PORT=Port listener Burp di PC (biasanya 8080; Enter=8080): "
if not defined PORT set "PORT=8080"
if /I "%M%"=="2" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -ShortLeaf -Action connect -Port %PORT% -Serial %SERIAL%
) else if /I "%M%"=="3" (
  set "HOSTLAN="
  set /p "HOSTLAN=IP LAN PC (kosongkan = auto): "
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Lan -Action connect -Port %PORT% -LanHost "%HOSTLAN%" -Serial %SERIAL%
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action connect -Port %PORT% -Serial %SERIAL%
)
echo.
pause
goto Menu

:Disconnect
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action disconnect -Serial %SERIAL%
echo.
pause
goto Menu

:Status
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action status -Serial %SERIAL%
echo.
pause
goto Menu

:Diagnose
(echo 4^& echo 0) | powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Interactive -Serial %SERIAL%
echo.
pause
goto Menu

:Cert
set "CP="
set /p "CP=Path file .crt/.cer (kosongkan = instruksi manual): "
if defined CP (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action cert -CertPath "%CP%" -Serial %SERIAL%
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action cert -Serial %SERIAL%
)
echo.
pause
goto Menu

:ShortCA
set "DAYS=90"
set /p "DAYS=Masa berlaku CA (hari) [90]: "
if not defined DAYS set "DAYS=90"
python "%HERE%gen_burp_short_ca.py" --days %DAYS% --install --serial %SERIAL%
echo.
pause
goto Menu

:ApexCA
echo.
echo -- APEX CA (Android 14 / -202 / Knox-safe, tanpa reboot) --
echo   [1] Inject (core: init + zygote, recommended)
echo   [2] Inject ALL (semua mount namespace)
echo   [3] Status
echo   [4] Cleanup (lepas bind-mount APEX)
echo   [5] Cleanup + hapus user CA
set "OP=1"
set /p "OP=Pilih [1-5, Enter=1]: "
if not defined OP set "OP=1"
if "%OP%"=="1" goto ApexInjectCore
if "%OP%"=="2" goto ApexInjectAll
if "%OP%"=="3" goto ApexStatus
if "%OP%"=="4" goto ApexCleanup
if "%OP%"=="5" goto ApexCleanupUser
echo [!] Pilihan '%OP%' tidak dikenal
goto ApexDone

:ApexInjectCore
set "FS="
set /p "FS=Force-stop package setelah inject, pisah koma (Enter = tidak): "
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action apex-ca -ApexAction inject -ApexScope core -ApexForceStop "%FS%" -Serial %SERIAL%
goto ApexDone

:ApexInjectAll
set "FS="
set /p "FS=Force-stop package setelah inject, pisah koma (Enter = tidak): "
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action apex-ca -ApexAction inject -ApexScope all -ApexForceStop "%FS%" -Serial %SERIAL%
goto ApexDone

:ApexStatus
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action apex-ca -ApexAction status -Serial %SERIAL%
goto ApexDone

:ApexCleanup
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action apex-ca -ApexAction cleanup -Serial %SERIAL%
goto ApexDone

:ApexCleanupUser
set "UC="
set /p "UC=Hash user CA ^<8hex^>.0 yang mau dihapus (Enter = tidak hapus): "
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Action apex-ca -ApexAction cleanup -ApexRemoveUserCa "%UC%" -Serial %SERIAL%

:ApexDone
echo.
pause
goto Menu

