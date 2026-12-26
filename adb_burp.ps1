<#
.SYNOPSIS
    Hubungkan / putuskan Android (USB/ADB) ke Burp Suite proxy — interaktif atau CLI.
.DESCRIPTION
    Mode default (tanpa argumen di terminal): menu interaktif dengan pilihan
    Connect / Disconnect / Status / Diagnosa / Install CA / Generate Short CA.
    Semua parameter lama tetap bekerja untuk scripting & otomasi (non-interaktif).

    Connect default: adb reverse (device 127.0.0.1:<Port> -> PC 127.0.0.1:<Port>)
    lalu set global http_proxy. Cocok buat Burp listener default 127.0.0.1:8080.

    -ShortLeaf (fallback, bukan default): jalankan forwarder short_leaf_proxy.py
    (127.0.0.1:9090 -> Burp 8080) dengan leaf cert <=60 hari, hanya kalau Normal
    kena net::ERR_CERT_VALIDITY_TOO_LONG / -213 pada WebView 159+ / Cronet.

    -Action apex-ca: inject CA Burp ke APEX Conscrypt (/apex/com.android.conscrypt/cacerts)
    + user CA store lewat tmpfs di namespace init/zygote — tanpa reboot & tanpa boot script
    (Knox / Magisk Kitsune safe), untuk mengatasi -202 ERR_CERT_AUTHORITY_INVALID pada Android 14.

    Mode -Lan: set proxy langsung ke IP LAN PC (Burp harus bind All interfaces).
.PARAMETER Action
    connect (default) | disconnect | status | cert | apex-ca
.PARAMETER ApexAction
    inject (default) | status | cleanup (khusus -Action apex-ca)
.PARAMETER ApexScope
    core = init + zygote/zygote64 (default) | all = semua mount namespace
.PARAMETER ApexCa
    Path file <hash>.0 (default: ca-short/<hash>.0)
.PARAMETER ApexForceStop
    Package yang di-force-stop setelah inject, pisah koma (mis. com.pinterest,com.android.chrome)
.PARAMETER ApexRemoveUserCa
    Hash <8hex>.0 yang dihapus dari user CA store saat cleanup
.PARAMETER Interactive
    Paksa buka menu interaktif (biarpun ada parameter lain sebagai default).
.PARAMETER Serial
    Serial device kalau >1 Android nyambung. Kosong = auto pilih satu-satunya device.
.PARAMETER Port
    Port Burp listener (default 8080). Pada -ShortLeaf, ini port Burp upstream;
    forwarder selalu listen di 9090.
.PARAMETER Lan
    Pakai IP LAN PC instead of adb reverse (Burp wajib bind *:<Port>).
.PARAMETER ShortLeaf
    Aktifkan short-leaf TLS forwarder (leaf <=60 hari).
.PARAMETER LanHost
    Override IP LAN PC saat memakai -Lan.
.PARAMETER CertPath
    Path file .crt/.cer Burp buat di-push & dibuka dialog install CA.
.PARAMETER Adb
    Path adb.exe (auto: PATH lalu C:\platform-tools\adb.exe).
.EXAMPLE
    .\adb_burp.ps1                                # menu interaktif
    .\adb_burp.ps1 -Interactive                   # paksa menu interaktif
    .\adb_burp.ps1 -Action connect -Serial <SERIAL>
    .\adb_burp.ps1 -Action disconnect -Serial <SERIAL>
    .\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
    .\adb_burp.ps1 -Action status -Serial <SERIAL>
    .\adb_burp.ps1 -Action cert -CertPath C:\Burp\cacert.crt
    .\adb_burp.ps1 -Action apex-ca -Serial <SERIAL>
    .\adb_burp.ps1 -Action apex-ca -ApexAction status -Serial <SERIAL>
    .\adb_burp.ps1 -Action apex-ca -ApexAction cleanup -Serial <SERIAL>
    .\adb_burp.ps1 -Lan -Port 8081 -Serial <SERIAL>
.NOTES
    Dokumentasi lengkap: ADB_BURP_README.md (direktori yang sama).
    Hanya gunakan pada perangkat & akun milik sendiri / dengan izin tertulis.
#>
param(
    [ValidateSet('connect', 'disconnect', 'status', 'cert', 'apex-ca')]
    [string]$Action = 'connect',
    [switch]$Interactive,
    [string]$Serial = '',
    [int]$Port = 8080,
    [switch]$Lan,
    [switch]$ShortLeaf,
    [string]$LanHost = '',
    [string]$CertPath = '',
    [string]$Adb = '',
    [ValidateSet('inject', 'status', 'cleanup')]
    [string]$ApexAction = 'inject',
    [ValidateSet('core', 'all')]
    [string]$ApexScope = 'core',
    [string]$ApexCa = '',
    [string]$ApexForceStop = '',
    [string]$ApexRemoveUserCa = ''
)

$ErrorActionPreference = 'Stop'

function Write-Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Write-Err($m)  { Write-Host "[-] $m" -ForegroundColor Red }

# --- cari adb ---
if (-not $Adb) {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { $Adb = $cmd.Source }
    elseif (Test-Path 'C:\platform-tools\adb.exe') { $Adb = 'C:\platform-tools\adb.exe' }
    else { Write-Err 'adb.exe nggak ketemu. Pasang -Adb "C:\path\adb.exe"'; exit 1 }
}
if (-not (Test-Path $Adb)) { Write-Err "adb nggak ada: $Adb"; exit 1 }

function Invoke-Adb([string[]]$AdbArgs, [switch]$Quiet) {
    # pakai Process + RedirectStandardError supaya pesan error adb (mis. "device tidak ditemukan")
    # tetap terbaca di Windows PowerShell 5.1 maupun 7 (2>&1 + SilentlyContinue menyembunyikannya di 5.1)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Adb
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $quoted = foreach ($a in $AdbArgs) {
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    $psi.Arguments = $quoted -join ' '
    $proc = [System.Diagnostics.Process]::Start($psi)
    $errTask = $proc.StandardError.ReadToEndAsync()
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $errTask.GetAwaiter().GetResult()
    $proc.WaitForExit()
    $code = $proc.ExitCode
    $proc.Dispose()
    $out = "$stdout$stderr".Trim()
    if ($code -ne 0) {
        if (-not $Quiet) { Write-Err "adb gagal: adb $($AdbArgs -join ' ') -> $out" }
        return $null
    }
    return $out
}

function Get-Devices {
    $devRaw = Invoke-Adb @('devices')
    if ($null -eq $devRaw) { return @() }
    return @($devRaw -split "`r?`n" | Select-Object -Skip 1 | ForEach-Object {
        if ($_ -match '^(\S+)\s+(device|unauthorized|offline|recovery|sideload)\s*$') {
            [pscustomobject]@{ Serial = $Matches[1]; State = $Matches[2] }
        }
    } | Where-Object { $_.State -eq 'device' })
}

function Resolve-Serial {
    param([string]$Wanted = '', [switch]$AllowPrompt)
    $devices = @(Get-Devices)

    if ($Wanted) {
        if ($devices.Serial -notcontains $Wanted) {
            Write-Err "Serial $Wanted nggak ada di daftar device:"
            $devices | Format-Table -AutoSize | Out-Host
            return $null
        }
        return $Wanted
    }
    if ($devices.Count -eq 0) {
        Write-Err 'Nggak ada device Android yang ready (cek USB debugging / authorize)'
        return $null
    }
    if ($devices.Count -eq 1) {
        Write-Info "Auto-pilih satu-satunya device: $($devices[0].Serial)"
        return $devices[0].Serial
    }
    if (-not $AllowPrompt) {
        Write-Err "Ada $($devices.Count) device, tentukan -Serial:"
        $devices | Format-Table -AutoSize | Out-Host
        return $null
    }

    Write-Host "`nPilih device (ketik nomor, Enter = 1):" -ForegroundColor Cyan
    for ($i = 0; $i -lt $devices.Count; $i++) {
        $label = $devices[$i].Serial
        try {
            $model = Invoke-Adb (@('-s', $label, 'shell', 'getprop', 'ro.product.model')) -Quiet
            if ($model) { $label = "$label  ($model)" }
        } catch {}
        Write-Host ("  [{0}] {1}" -f ($i + 1), $label)
    }
    $raw = (Read-Host "Nomor [1]").Trim()
    if (-not $raw) { $raw = '1' }
    $idx = 0
    if (-not [int]::TryParse($raw, [ref]$idx) -or $idx -lt 1 -or $idx -gt $devices.Count) {
        Write-Warn "Pilihan '$raw' nggak valid, pakai device pertama"
        $idx = 1
    }
    return $devices[$idx - 1].Serial
}

function Show-DeviceInfo([string]$S) {
    $adbBase = @('-s', $S)
    $model = Invoke-Adb ($adbBase + @('shell', 'getprop', 'ro.product.model')) -Quiet
    $android = Invoke-Adb ($adbBase + @('shell', 'getprop', 'ro.build.version.release')) -Quiet
    Write-Info "Device: $S ($model, Android $android)"
    return [pscustomobject]@{ Model = $model; Android = $android }
}

function Get-LanIPv4 {
    $ips = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.PrefixOrigin -ne 'WellKnown' } |
        Sort-Object -Property InterfaceIndex
    return @($ips | Select-Object -ExpandProperty IPAddress)
}

function Get-ShortCAFile {
    $f = Get-ChildItem (Join-Path $PSScriptRoot 'ca-short') -Filter '*.0' -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -match '^[0-9a-f]{8}$' } | Select-Object -First 1
    if ($f) { return $f.FullName }
    return ''
}

function Get-ShortCAHash {
    $f = Get-ShortCAFile
    if ($f) { return [IO.Path]::GetFileNameWithoutExtension($f) }
    return ''
}

# --- aksi ---
function Invoke-Connect {
    param([string]$S, [int]$P, [switch]$SL, [switch]$UseLan, [string]$HostOverride)

    if ($SL -and $UseLan) { Write-Err 'ShortLeaf tidak bisa digabung dengan LAN; pilih salah satu mode'; return }

    if ($SL) {
        $proxyScript = Join-Path $PSScriptRoot 'short_leaf_proxy.py'
        if (-not (Test-Path $proxyScript)) { Write-Err "Forwarder nggak ada: $proxyScript"; return }
        # Forwarder lama (path lama / kode lama) sering bikin HTTPS abort -> selalu restart
        $listeners = @(Get-NetTCPConnection -LocalPort 9090 -State Listen -ErrorAction SilentlyContinue)
        foreach ($c in $listeners) {
            $pr = Get-CimInstance Win32_Process -Filter "ProcessId=$($c.OwningProcess)" -ErrorAction SilentlyContinue
            if ($pr -and $pr.CommandLine -like '*short_leaf_proxy.py*') {
                Write-Warn "Restart forwarder lama (PID $($pr.ProcessId)) agar pakai kode terbaru"
                Stop-Process -Id $pr.ProcessId -Force -ErrorAction SilentlyContinue
            }
        }
        Start-Sleep -Milliseconds 500
        if (-not (Get-NetTCPConnection -LocalPort 9090 -State Listen -ErrorAction SilentlyContinue)) {
            Write-Info "Start short_leaf_proxy.py (127.0.0.1:9090 -> Burp 127.0.0.1:$P)"
            $py = (Get-Command python -ErrorAction SilentlyContinue).Source
            if (-not $py) { Write-Err 'python nggak ketemu di PATH (butuh cryptography)'; return }
            Start-Process -FilePath $py -ArgumentList @('-u', "`"$proxyScript`"", '--port', '9090', '--burp', "127.0.0.1:$P", '--days', '60') -WindowStyle Hidden
            Start-Sleep -Seconds 2
        }
        if (-not (Get-NetTCPConnection -LocalPort 9090 -State Listen -ErrorAction SilentlyContinue)) {
            Write-Err 'Forwarder :9090 gagal jalan (cek: pip install cryptography)'
            return
        }
        $P = 9090
        # Captive portal detection sering mengganggu Finsky/Play Integrity saat proxy berubah
        $null = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'put', 'global', 'captive_portal_mode', '0')) -Quiet
        $null = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'put', 'global', 'captive_portal_detection_enabled', '0')) -Quiet
        $caHash = Get-ShortCAHash
        if ($caHash) {
            Write-Warn "Pastikan CA $caHash.0 (Burp Short CA) terpasang di /system/etc/security/cacerts/"
        }
        else {
            Write-Warn 'Pastikan CA Burp Short (menu [6]) terpasang di /system/etc/security/cacerts/'
        }
    }
    if ($UseLan) {
        if ($HostOverride) {
            $hostIp = $HostOverride
        }
        else {
            $ips = Get-LanIPv4
            if ($ips.Count -eq 0) { Write-Err 'IP LAN nggak ketemu, kasih -LanHost <ip>'; return }
            $hostIp = $ips[0]
            if ($ips.Count -gt 1) { Write-Warn "Beberapa IP LAN: $($ips -join ', ') -> pakai $hostIp (ganti -LanHost kalau perlu)" }
        }
        Write-Warn "Mode LAN: pastikan Burp Proxy listener bind ke All interfaces (*:$P), bukan 127.0.0.1 saja"
        $proxyTarget = "${hostIp}:$P"
    }
    else {
        Write-Info "adb reverse tcp:$P tcp:$P  (device -> PC Burp 127.0.0.1:$P)"
        $null = Invoke-Adb (@('-s', $S) + @('reverse', "tcp:$P", "tcp:$P"))
        $proxyTarget = "127.0.0.1:$P"
    }

    $null = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'put', 'global', 'http_proxy', $proxyTarget))
    $check = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'get', 'global', 'http_proxy'))
    if ($check -eq $proxyTarget) { Write-Ok "Proxy aktif: $check" }
    else { Write-Err "Proxy nggak ke-set. Hasil: $check"; return }

    Write-Warn 'HTTPS butuh CA Burp terpasang. Buka http://burp di device, atau: .\adb_burp.ps1 -Action cert'
    Write-Warn 'Android 7+ cuma percaya user CA kalau app punya networkSecurityConfig trust user / cert dipindah ke system store'
    Write-Info 'NEXT: buka Burp > Proxy > Intercept OFF, lalu Proxy > HTTP history untuk lihat request.'
    Write-Info '      Buka aplikasi target di HP sekarang. Kalau request sudah muncul, lanjut uji di Repeater/Intruder sesuai scope.'
    Write-Info 'SELESAI? Matikan proxy supaya internet HP normal: pilih menu [2] Disconnect, atau jalankan: .\adb_burp.ps1 -Action disconnect'
}

function Invoke-Disconnect {
    param([string]$S, [int]$P = 8080)
    $null = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'put', 'global', 'http_proxy', ':0')) -Quiet
    # Hapus hanya reverse yang benar-benar ada (8080 & 9090), jadi nggak muncul
    # "adb.exe: error: listener 'tcp:8080' not found" saat pakai ShortLeaf.
    $rev = Invoke-Adb (@('-s', $S) + @('reverse', '--list')) -Quiet
    $removed = @()
    foreach ($rp in (@($P, 8080, 9090) | Select-Object -Unique)) {
        if ($rev -match "tcp:$rp\b") {
            $null = Invoke-Adb (@('-s', $S) + @('reverse', '--remove', "tcp:$rp")) -Quiet
            $removed += "tcp:$rp"
        }
    }
    $check = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'get', 'global', 'http_proxy'))
    $revInfo = if ($removed.Count) { ($removed -join ', ') + ' dihapus' } else { 'reverse sudah bersih' }
    Write-Ok "Proxy dimatikan (http_proxy='$check'), $revInfo"
    Write-Info 'Catatan: proses short_leaf_proxy.py di PC tetap jalan (tidak mengganggu internet HP).'
}

function Invoke-Status {
    param([string]$S)
    $proxy = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'get', 'global', 'http_proxy'))
    Write-Host "  http_proxy : $proxy"
    $rev = Invoke-Adb (@('-s', $S) + @('reverse', '--list')) -Quiet
    $revOneLine = if ($rev) { ($rev -split "`r?`n") -join '; ' } else { '-' }
    Write-Host "  adb reverse : $revOneLine"
    $tcp = Invoke-Adb (@('-s', $S) + @('shell', 'getprop', 'net.tcp.buffersize.default')) -Quiet
    Write-Host "  device      : $S"
}

function Invoke-Cert {
    param([string]$S, [string]$C)
    if ($C) {
        if (-not (Test-Path $C)) { Write-Err "File cert nggak ada: $C"; return }
        Write-Info 'Push cert -> /sdcard/burp-cert.crt'
        $null = Invoke-Adb (@('-s', $S) + @('push', $C, '/sdcard/burp-cert.crt'))
        $null = Invoke-Adb (@('-s', $S) + @('shell', 'am', 'start',
            '-a', 'android.intent.action.VIEW',
            '-t', 'application/x-x509-ca-cert',
            '-d', 'file:///sdcard/burp-cert.crt'))
        Write-Ok 'Dialog install CA cert dibuka di device (pilih CA certificate, butuh PIN)'
    }
    else {
        Write-Info 'Download cert lewat browser device: http://burp (atau http://127.0.0.1:<port>/cer)'
        Write-Info 'Lalu rename .der -> .crt, buka file & install sebagai CA certificate'
        Write-Info 'Atau kasih path: .\adb_burp.ps1 -Action cert -CertPath C:\Burp\cacert.crt'
    }
    Write-Warn 'Root/Magisk: pasang MagiskTrustUserCerts supaya app non-NSC trust user CA (Android 7+)'
}

function Invoke-Diagnose {
    param([string]$S)
    Write-Host "`n=== DIAGNOSA ===" -ForegroundColor Cyan
    $proxy = Invoke-Adb (@('-s', $S) + @('shell', 'settings', 'get', 'global', 'http_proxy')) -Quiet
    $rev = Invoke-Adb (@('-s', $S) + @('reverse', '--list')) -Quiet
    Write-Host "  http_proxy  : $proxy"
    Write-Host "  adb reverse : $(if ($rev) { ($rev -split "`r?`n") -join '; ' } else { '-' })"

    $p9090 = Get-NetTCPConnection -LocalPort 9090 -State Listen -ErrorAction SilentlyContinue
    $p8080 = Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue
    Write-Host "  PC :9090    : $(if ($p9090) { 'LISTEN (PID ' + ($p9090[0].OwningProcess -join ',') + ')' } else { 'MATI' })"
    Write-Host "  PC :8080    : $(if ($p8080) { 'LISTEN (PID ' + ($p8080[0].OwningProcess -join ',') + ')' } else { 'MATI' })"

    $fw = Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*short_leaf_proxy.py*' }
    Write-Host "  forwarder   : $(if ($fw) { 'JALAN (PID ' + ($fw.ProcessId -join ',') + ')' } else { 'MATI' })"
    $burp = Get-Process -Name java -ErrorAction SilentlyContinue
    Write-Host "  Burp (java) : $(if ($burp) { 'JALAN (PID ' + ($burp.Id -join ',') + ')' } else { 'MATI' })"

    $cas = Invoke-Adb (@('-s', $S) + @('shell', 'su', '-c', 'ls /system/etc/security/cacerts/')) -Quiet
    $apexCas = Invoke-Adb (@('-s', $S) + @('shell', 'su', '-c', 'ls /apex/com.android.conscrypt/cacerts/')) -Quiet
    $userCas = Invoke-Adb (@('-s', $S) + @('shell', 'su', '-c', 'ls /data/misc/user/0/cacerts-added/')) -Quiet
    $caHash = Get-ShortCAHash
    if ($cas) {
        $hashes = @($cas -split "`r?`n" | Where-Object { $_ -match '^[0-9a-f]{8}\.0$' })
        $hasShort = if ($caHash) { $hashes -contains "$caHash.0" } else { $false }
        $label = if ($caHash) { "ShortCA=$hasShort ($caHash.0)" } else { 'ShortCA=(generate CA dulu)' }
        Write-Host "  system CA   : total=$($hashes.Count)  $label"
    }
    if ($apexCas) {
        $apexHashes = @($apexCas -split "`r?`n" | Where-Object { $_ -match '^[0-9a-f]{8}\.0$' })
        $apexShort = if ($caHash) { $apexHashes -contains "$caHash.0" } else { $false }
        $userShort = if ($caHash -and $userCas) { ($userCas -split "`r?`n") -contains "$caHash.0" } else { $false }
        Write-Host "  APEX CA     : total=$($apexHashes.Count)  ShortCA=$apexShort  userCA=$userShort  (Android 14 / -202)"
    }

    $ipRaw = Invoke-Adb (@('-s', $S) + @('shell', 'ip', 'addr', 'show', 'wlan0')) -Quiet
    $ipMatch = ($ipRaw -split "`r?`n") | Select-String 'inet ' | Select-Object -First 1
    $ipLine = if ($ipMatch) { $ipMatch.Line.Trim() } else { '-' }
    Write-Host "  IP wlan0    : $ipLine"

    Write-Host "`nKesimpulan cepat:"
    if ($proxy -eq ':0' -or -not $proxy) {
        Write-Ok 'Proxy device MATI -> internet app seharusnya normal (tanpa Burp).'
    }
    elseif ($proxy -match '127\.0\.0\.1:9090' -and $rev -notmatch 'tcp:9090') {
        Write-Err 'PENYEBAB: http_proxy aktif tapi adb reverse tcp:9090 HILANG -> app "no internet".'
        Write-Info "Fix: .\adb_burp.ps1 -Action connect -Serial $S (Normal, recommended), atau -ShortLeaf kalau butuh -213"
    }
    elseif ($proxy -match '127\.0\.0\.1:9090' -and -not $p9090) {
        Write-Err 'PENYEBAB: forwarder short_leaf_proxy.py (:9090) di PC MATI.'
        Write-Info "Fix: .\adb_burp.ps1 -Action connect -Serial $S (Normal, recommended), atau -ShortLeaf kalau butuh -213"
    }
    elseif ($proxy -match '127\.0\.0\.1:8080' -and $rev -notmatch 'tcp:8080') {
        Write-Err 'PENYEBAB: http_proxy aktif tapi adb reverse tcp:8080 HILANG -> app "no internet".'
        Write-Info "Fix: .\adb_burp.ps1 -Action connect -Serial $S"
    }
    elseif ($proxy -match '127\.0\.0\.1:8080' -and -not $p8080) {
        Write-Err 'PENYEBAB: Burp (:8080) di PC MATI.'
        Write-Info "Fix: nyalakan Burp, atau matikan proxy: .\adb_burp.ps1 -Action disconnect -Serial $S"
    }
    elseif ($caHash -and $apexCas -and (($apexCas -split "`r?`n") -notcontains "$caHash.0" -or -not $userCas -or ($userCas -split "`r?`n") -notcontains "$caHash.0")) {
        Write-Warn 'PENYEBAB: CA Burp belum ada di APEX Conscrypt atau user CA store -> -202 ERR_CERT_AUTHORITY_INVALID'
        Write-Info "Fix: .\adb_burp.ps1 -Action apex-ca -Serial $S  (tanpa reboot, Knox-safe)"
    }
    else {
        Write-Info 'Proxy, reverse, dan listener PC kelihatan konsisten. Kalau masih gagal: cek CA / Burp TLS errors.'
    }
    Write-Host ''
}

function Invoke-ShortCA {
    param([string]$S)
    $script = Join-Path $PSScriptRoot 'gen_burp_short_ca.py'
    if (-not (Test-Path $script)) { Write-Err "Script nggak ada: $script"; return }
    $days = (Read-Host "Masa berlaku CA (hari) [90]").Trim()
    if (-not $days) { $days = '90' }
    $remove = (Read-Host 'Hapus hash CA lama? (cek: ls /system/etc/security/cacerts/; Enter = tidak)').Trim()
    $argList = @($script, '--days', $days, '--install', '--serial', $S)
    if ($remove) { $argList += @('--remove-old', $remove) }
    Write-Info "Jalankan: python $($argList -join ' ')"
    & python @argList
    Write-Warn 'Import ca.der + server.key.pkcs8.der ke Burp, restart Burp, reboot device, lalu connect ulang.'
}

function Invoke-ConscryptCA {
    param(
        [string]$S, [string]$Op = 'inject', [string]$Scope = 'core',
        [string]$Ca = '', [string]$ForceStop = '', [string]$RemoveUserCa = ''
    )
    $script = Join-Path $PSScriptRoot 'apex_ca_inject.sh'
    if (-not (Test-Path $script)) { Write-Err "Script nggak ada: $script"; return }
    $remote = '/data/local/tmp/apex_ca_inject.sh'
    if ($null -eq (Invoke-Adb (@('-s', $S, 'push', $script, $remote)))) { return }
    if ($null -eq (Invoke-Adb (@('-s', $S, 'shell', 'su', '-c', "chmod 700 $remote")))) {
        Write-Err 'su -c gagal (butuh root / Magisk)'
        return
    }

    if ($Op -eq 'status') {
        $out = Invoke-Adb (@('-s', $S, 'shell', 'su', '-c', "sh $remote status"))
        if ($out) { Write-Host $out }
        return
    }
    if ($Op -eq 'cleanup') {
        $extra = ''
        if ($RemoveUserCa) {
            if ($RemoveUserCa -notmatch '^[0-9a-f]{8}\.0$') { Write-Err 'Hash user CA harus <8hex>.0'; return }
            $extra = " --remove-user-ca $RemoveUserCa"
        }
        $out = Invoke-Adb (@('-s', $S, 'shell', 'su', '-c', "sh $remote cleanup$extra"))
        if ($out) { Write-Host $out }
        $null = Invoke-Adb (@('-s', $S, 'shell', 'su', '-c', "rm -f $remote")) -Quiet
        return
    }

    # inject
    $caFile = if ($Ca) { $Ca } else { Get-ShortCAFile }
    if (-not $caFile -or -not (Test-Path $caFile)) {
        Write-Err 'CA <hash>.0 nggak ada. Generate dulu: python .\gen_burp_short_ca.py --days 90'
        return
    }
    $hashFile = [IO.Path]::GetFileName($caFile)
    if ($hashFile -notmatch '^[0-9a-f]{8}\.0$') { Write-Err "Nama file CA harus <8hex>.0: $hashFile"; return }
    $remoteCa = "/data/local/tmp/$hashFile"
    if ($null -eq (Invoke-Adb (@('-s', $S, 'push', $caFile, $remoteCa)))) { return }
    $out = Invoke-Adb (@('-s', $S, 'shell', 'su', '-c', "sh $remote inject $remoteCa $Scope"))
    $null = Invoke-Adb (@('-s', $S, 'shell', 'su', '-c', "rm -f $remoteCa")) -Quiet
    if ($out) { Write-Host $out }
    foreach ($pkg in ($ForceStop -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9_.:-]+$' })) {
        $null = Invoke-Adb (@('-s', $S, 'shell', 'am', 'force-stop', $pkg)) -Quiet
        Write-Info "am force-stop $pkg"
    }
    Write-Warn 'Tanpa reboot & tanpa boot script. Kalau HP di-reboot penuh, jalankan inject ulang.'
    Write-Warn 'Masih -202? coba -ApexScope all. Berubah ke -213? itu leaf 365 hari -> ShortLeaf ([1] -> [2]).'
}

# --- menu interaktif ---
function Start-InteractiveMenu {
    $curSerial = $Serial
    while ($true) {
        Write-Host ''
        Write-Host '========================================' -ForegroundColor Cyan
        Write-Host '   ADB <-> BURP  (INTERACTIVE)' -ForegroundColor Cyan
        Write-Host '========================================' -ForegroundColor Cyan
        if ($curSerial) { Write-Host "  Device aktif: $curSerial" -ForegroundColor DarkGray }
        Write-Host '  [1] Connect   (Normal / ShortLeaf / LAN)'
        Write-Host '  [2] Disconnect (matikan proxy & hapus reverse)'
        Write-Host '  [3] Status'
        Write-Host '  [4] Diagnosa cepat (kenapa gak ada internet?)'
        Write-Host '  [5] Install CA cert (push + buka dialog)'
        Write-Host '  [6] Generate / install Burp Short CA (root)'
        Write-Host '  [7] Ganti / pilih device'
        Write-Host '  [8] APEX CA inject (Android 14 / -202 / Knox-safe, tanpa reboot)'
        Write-Host '  [0] Keluar'
        $choice = (Read-Host "`nPilih menu [1]").Trim()
        if ($choice -eq '0' -or $choice -eq 'q' -or $choice -eq 'exit') { break }

        if ($choice -ne '7' -and -not $curSerial) {
            $curSerial = Resolve-Serial -AllowPrompt
            if (-not $curSerial) { continue }
            $null = Show-DeviceInfo $curSerial
        }

        switch ($choice) {
            '' { $choice = '1' }
            '1' {
                Write-Host "`n-- Mode connect --" -ForegroundColor Cyan
                Write-Host '  [1] Normal     (recommended: adb reverse -> Burp 127.0.0.1:8080 langsung)'
                Write-Host '  [2] ShortLeaf  (fallback: WebView 159+ / Cronet / -213; lewat forwarder :9090)'
                Write-Host '  [3] LAN        (proxy ke IP PC, Burp bind All interfaces)'
                $m = (Read-Host 'Pilih mode [1=Normal / 2=ShortLeaf / 3=LAN, Enter=1]').Trim()
                if (-not $m) { $m = '1' }
                $sl = ($m -eq '2'); $lan = ($m -eq '3')
                $defPort = '8080'
                $pRaw = (Read-Host "Port listener Burp di PC (biasanya 8080; Enter=$defPort)").Trim()
                $p = 8080
                if ($pRaw -and -not [int]::TryParse($pRaw, [ref]$p)) { Write-Warn 'Port nggak valid, pakai 8080'; $p = 8080 }
                $hostOverride = ''
                if ($lan) { $hostOverride = (Read-Host 'IP LAN PC (kosongkan = auto-detect)').Trim() }
                if ($sl) {
                    Write-Info "Akan: start forwarder 127.0.0.1:9090 -> Burp 127.0.0.1:$p, lalu adb reverse tcp:9090 tcp:9090, lalu set http_proxy=127.0.0.1:9090"
                } elseif ($lan) {
                    Write-Info "Akan: set http_proxy ke IP LAN PC:$p (Burp wajib bind All interfaces)"
                } else {
                    Write-Info "Akan: adb reverse tcp:$p tcp:$p, lalu set http_proxy=127.0.0.1:$p"
                }
                Invoke-Connect -S $curSerial -P $p -SL:$sl -UseLan:$lan -HostOverride $hostOverride
            }
            '2' {
                Write-Info 'Mematikan proxy device + menghapus adb reverse (8080 & 9090 kalau ada)...'
                Invoke-Disconnect -S $curSerial
            }
            '3' { Invoke-Status -S $curSerial }
            '4' { Invoke-Diagnose -S $curSerial }
            '5' {
                $c = (Read-Host 'Path file .crt/.cer (kosongkan = instruksi manual)').Trim()
                Invoke-Cert -S $curSerial -C $c
            }
            '6' { Invoke-ShortCA -S $curSerial }
            '7' {
                $newSerial = Resolve-Serial -AllowPrompt
                if ($newSerial) { $curSerial = $newSerial; $null = Show-DeviceInfo $curSerial }
            }
            '8' {
                Write-Host "`n-- APEX CA (Android 14 / -202 / Knox-safe, tanpa reboot) --" -ForegroundColor Cyan
                Write-Host '  [1] Inject (core: init + zygote, recommended)'
                Write-Host '  [2] Inject ALL (semua mount namespace)'
                Write-Host '  [3] Status'
                Write-Host '  [4] Cleanup (lepas bind-mount APEX)'
                Write-Host '  [5] Cleanup + hapus user CA'
                $op = (Read-Host 'Pilih [1-5, Enter=1]').Trim()
                if (-not $op) { $op = '1' }
                switch ($op) {
                    '1' {
                        $fs = (Read-Host 'Force-stop package setelah inject, pisah koma (Enter = tidak)').Trim()
                        Invoke-ConscryptCA -S $curSerial -Op inject -Scope core -ForceStop $fs
                    }
                    '2' {
                        $fs = (Read-Host 'Force-stop package setelah inject, pisah koma (Enter = tidak)').Trim()
                        Invoke-ConscryptCA -S $curSerial -Op inject -Scope all -ForceStop $fs
                    }
                    '3' { Invoke-ConscryptCA -S $curSerial -Op status }
                    '4' { Invoke-ConscryptCA -S $curSerial -Op cleanup }
                    '5' {
                        $h = (Read-Host 'Hash user CA <8hex>.0 yang mau dihapus (Enter = tidak hapus)').Trim()
                        Invoke-ConscryptCA -S $curSerial -Op cleanup -RemoveUserCa $h
                    }
                    default { Write-Warn "Pilihan '$op' nggak dikenal" }
                }
            }
            default { Write-Warn "Menu '$choice' nggak dikenal" }
        }
    }
}

# --- entry point ---
$autoInteractive = ($PSBoundParameters.Count -eq 0 -and -not [Console]::IsInputRedirected)
if ($Interactive -or $autoInteractive) {
    Start-InteractiveMenu
    exit 0
}

$resolved = Resolve-Serial -Wanted $Serial
if (-not $resolved) { exit 1 }
$Serial = $resolved
$null = Show-DeviceInfo $Serial

switch ($Action) {
    'connect'    { Invoke-Connect -S $Serial -P $Port -SL:$ShortLeaf -UseLan:$Lan -HostOverride $LanHost }
    'disconnect' { Invoke-Disconnect -S $Serial -P $Port }
    'status'     { Invoke-Status -S $Serial }
    'cert'       { Invoke-Cert -S $Serial -C $CertPath }
    'apex-ca'    {
        Invoke-ConscryptCA -S $Serial -Op $ApexAction -Scope $ApexScope -Ca $ApexCa `
            -ForceStop $ApexForceStop -RemoveUserCa $ApexRemoveUserCa
    }
}
