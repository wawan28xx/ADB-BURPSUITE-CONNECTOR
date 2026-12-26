# ADB-BURPSUITE-CONNECTOR

[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-blue)](#versi-connector)
[![Python](https://img.shields.io/badge/python-3.8%2B-yellow)](#persyaratan)
[![Use](https://img.shields.io/badge/use-authorized%20testing%20only-red)](#legal)

Hubungkan **Android via USB/ADB** ke **Burp Suite** dengan sekali jalan — mode **interaktif**
atau CLI, plus **short-leaf TLS forwarder** untuk mengatasi
`net::ERR_CERT_VALIDITY_TOO_LONG (-213)` pada Android WebView 159+ / Cronet / Play Integrity.

> 📊 **Flow kerja visual + panduan interaktif (HTML):** [workflow.html](workflow.html)
> 📖 **Referensi mendalam & troubleshooting lengkap:** [ADB_BURP_README.md](ADB_BURP_README.md)

---

## Daftar isi

- [Flow kerja visual (HTML)](#flow-kerja-visual-html)
- [Kenapa pakai ini](#kenapa-pakai-ini)
- [Versi connector](#versi-connector)
- [Persyaratan](#persyaratan)
- [Cara pakai tiap fitur](#cara-pakai-tiap-fitur)
  - [Menu [1] Connect — Normal (recommended)](#menu-1-connect--normal-recommended)
  - [Menu [1] Connect — ShortLeaf (fallback)](#menu-1-connect--shortleaf-fallback)
  - [Menu [1] Connect — LAN](#menu-1-connect--lan)
  - [Menu [2] Disconnect](#menu-2-disconnect)
  - [Menu [3] Status](#menu-3-status)
  - [Menu [4] Diagnosa cepat](#menu-4-diagnosa-cepat)
  - [Menu [5] Install CA cert](#menu-5-install-ca-cert)
  - [Menu [6] Generate / install Burp Short CA](#menu-6-generate--install-burp-short-ca)
  - [Menu [7] Ganti / pilih device](#menu-7-ganti--pilih-device)
  - [Helper: short_leaf_proxy.py](#helper-short_leaf_proxypy)
- [Peta flag per versi](#peta-flag-per-versi)
- [Arsitektur](#arsitektur)
- [Setup Short CA (pertama kali)](#setup-short-ca-pertama-kali)
- [Troubleshooting cepat](#troubleshooting-cepat)
- [Keamanan & GitHub hygiene](#keamanan--github-hygiene)
- [Legal](#legal)

---

## Flow kerja visual (HTML)

Buka **[workflow.html](workflow.html)** di browser (atau langsung di GitHub / GitHub Pages)
untuk diagram alur **Normal / ShortLeaf / LAN**, tab perintah PowerShell · CMD · Python · Bash
dengan tombol *copy*, langkah setup dari nol, ringkasan menu 1–7, dan pohon diagnosa
"HP gak ada internet". File tunggal, tanpa dependency eksternal.

---

## Kenapa pakai ini?

| Masalah | Solusi |
|---|---|
| Setting proxy Wi-Fi ribet & IP berubah-ubah | `adb reverse` lewat kabel USB → HP selalu ke `127.0.0.1:9090` |
| `adb reverse` putus tapi `http_proxy` tetap nyala → app "no internet" | Menu **[4] Diagnosa** langsung menunjukkan penyebab + perintah fix |
| Burp 2025 pakai leaf 365 hari → WebView / Cronet error `-213` | `short_leaf_proxy.py` terbitkan leaf ≤ 60 hari dari CA 90 hari, lalu teruskan ke Burp |
| Repetitif command connect/disconnect | Menu interaktif dengan default (cukup Enter) di 4 platform |

---

## Versi connector

Semua versi **berbagi fitur & perilaku yang sama** — pilih sesuai environment:

| File | Platform | Cara jalan | Keterangan |
|---|---|---|---|
| `adb_burp.ps1` | Windows | `.\adb_burp.ps1` | **Versi utama**, paling lengkap, PowerShell 5.1+ |
| `adb_burp.bat` | Windows CMD | `adb_burp.bat` | Wrapper CMD, bebas `ExecutionPolicy`, bisa double-click; meneruskan argumen ke `.ps1` |
| `adb_burp.py` | Windows / Linux / macOS | `python adb_burp.py` | Native Python, stdlib saja, cocok untuk CI / cross-platform |
| `adb_burp.sh` | Linux / macOS / Git Bash | `./adb_burp.sh` | Native Bash, ringan |

Pendukung:
- `short_leaf_proxy.py` — forwarder TLS `:9090 → Burp :8080` (butuh `pip install cryptography`)
- `gen_burp_short_ca.py` — generator Root CA 90 hari + installer CA Android (root)

---

## Persyaratan

- Android dengan **USB debugging** & `adb` di PATH (`adb devices` → `device`)
- **Burp Suite** listening `127.0.0.1:8080` (port bisa diubah)
- Untuk `-ShortLeaf`: **Python 3.8+** + `pip install cryptography`
- Untuk CA sistem agar app non-`networkSecurityConfig` trust Burp: **root / Magisk trustusercerts**

---

## Cara pakai tiap fitur

Buka menu interaktif dengan menjalankan connector **tanpa argumen**:

```powershell
.\adb_burp.ps1                         # PowerShell
```
```cmd
adb_burp.bat                           # CMD
```
```bash
python adb_burp.py                     # Python (semua OS)
./adb_burp.sh                          # Linux / macOS (chmod +x dulu)
```

Maka muncul:

```
========================================
   ADB <-> BURP  (INTERACTIVE)
========================================
  [1] Connect   (Normal / ShortLeaf / LAN)
  [2] Disconnect (matikan proxy & hapus reverse)
  [3] Status
  [4] Diagnosa cepat (kenapa gak ada internet?)
  [5] Install CA cert (push + buka dialog)
  [6] Generate / install Burp Short CA (root)
  [7] Ganti / pilih device
  [0] Keluar
```

> Semua prompt ada **default** — tekan Enter untuk menerima. Kalau >1 device nyambung,
> script akan minta nomor device terlebih dahulu.

---

### Menu [1] Connect — Normal (recommended)

**Fungsi:** langsung `adb reverse tcp:8080 tcp:8080 → Burp 127.0.0.1:8080`, tanpa
forwarder TLS tambahan. **Ini mode default & paling stabil** — satu lapis TLS
langsung ke Burp, HTTP/2 tetap jalan, dan tidak ada cert buatan forwarder yang
bikin Android menandai Wi-Fi sebagai *"No internet"*.

**Interaktif:** `[1]` → `[1] Normal` → Enter (port Burp `8080`).

**CLI:**
```powershell
.\adb_burp.ps1 -Action connect -Port 8080 -Serial <SERIAL>
```
```bash
python adb_burp.py -a connect -p 8080 -s <SERIAL>
./adb_burp.sh -a connect -p 8080 -s <SERIAL>
```

Ganti `-Port / -p` kalau Burp listener bukan `8080`.

**Verifikasi:** buka Burp → *Proxy → HTTP history*, request dari HP harus muncul.

---

### Menu [1] Connect — ShortLeaf (fallback)

**Fungsi:** jalanin `short_leaf_proxy.py` di `:9090` (forwarder lama selalu di-restart
biar pakai kode terbaru), matiin captive portal detection, bikin
`adb reverse tcp:9090 tcp:9090`, lalu set `http_proxy = 127.0.0.1:9090`.

**Kapan dipakai:** **hanya kalau Normal kena `net::ERR_CERT_VALIDITY_TOO_LONG (-213)`**
pada WebView 159+ / Cronet / Play Services, dan CA 90 hari sudah terpasang benar.
Bukan mode utama karena forwarder menambah satu lapis TLS + memaksa ALPN `http/1.1`,
lebih rapuh untuk koneksi Google/Play Services & HTTP/2.

**Interaktif:** `[1]` → `[2] ShortLeaf` → Enter (port Burp `8080`).

**CLI:**
```powershell
.\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
```
```cmd
adb_burp.bat -ShortLeaf -Action connect
```
```bash
python adb_burp.py --short-leaf -a connect -s <SERIAL>
./adb_burp.sh --short-leaf -a connect -s <SERIAL>
```

**Verifikasi:** `Proxy → HTTP history` muncul, dan WebView login / error `-213` hilang.

---

### Menu [1] Connect — LAN

**Fungsi:** menyetel proxy HP langsung ke `<IP-LAN-PC>:8080` (tanpa kabel USB).
**Wajib:** Burp di-bind ke **All interfaces** (`*:8080`), bukan `127.0.0.1` saja.

**Interaktif:** `[1]` → `[3] LAN` → isi port Burp → isi IP PC (Enter = auto-detect).

**CLI:**
```powershell
.\adb_burp.ps1 -Lan -LanHost 192.168.1.10 -Port 8080 -Serial <SERIAL>
```
```bash
python adb_burp.py --lan --lan-host 192.168.1.10 -p 8080 -s <SERIAL>
./adb_burp.sh --lan --lan-host 192.168.1.10 -p 8080 -s <SERIAL>
```

---

### Menu [2] Disconnect

**Fungsi:** set `http_proxy = :0`, hapus `adb reverse` (`8080` & `9090` sekaligus),
jadi aman dipakai setelah Normal maupun ShortLeaf.
Diperlukan supaya internet HP balik normal tanpa kabel/Burp.

**Interaktif:** `[2]` → Enter pada prompt port (default terdeteksi).

**CLI:**
```powershell
.\adb_burp.ps1 -ShortLeaf -Action disconnect -Serial <SERIAL>
```
```bash
python adb_burp.py --short-leaf -a disconnect -s <SERIAL>
./adb_burp.sh --short-leaf -a disconnect -s <SERIAL>
```

> **Catatan CLI:** `disconnect` sekarang selalu menghapus reverse `8080` **dan** `9090`,
> jadi `-ShortLeaf` tidak wajib lagi saat memutus.
> Disconnect **tidak mematikan** proses `short_leaf_proxy.py` di PC
> (menganggur di `:9090`, tidak mengganggu HP). Kalau mau bersihin manual:
> ```powershell
> Get-CimInstance Win32_Process -Filter "Name='python.exe'" |
>   Where-Object { $_.CommandLine -like '*short_leaf_proxy.py*' } |
>   ForEach-Object { Stop-Process -Id $_.ProcessId }
> ```

---

### Menu [3] Status

**Fungsi:** cetak nilai `http_proxy`, `adb reverse --list`, dan device aktif.

**Interaktif:** `[3]`.

**CLI:**
```powershell
.\adb_burp.ps1 -Action status -Serial <SERIAL>
```
```bash
python adb_burp.py -a status -s <SERIAL>
./adb_burp.sh -a status -s <SERIAL>
```

Contoh output sehat:
```
  http_proxy : 127.0.0.1:9090
  adb reverse : UsbFfs tcp:9090 tcp:9090
  device      : <SERIAL>
```

---

### Menu [4] Diagnosa cepat

**Fungsi:** cek `http_proxy`, `adb reverse`, listener PC `:9090` & `:8080`, proses
forwarder/Burp, jumlah & hash CA system (dibaca dari `ca-short/<hash>.0`), IP `wlan0`,
lalu kasih **kesimpulan + perintah perbaikan otomatis**. Ini jawaban untuk gejala
"HP gak ada internet padahal Wi-Fi & ping normal".

**Interaktif:** `[4]` (di `.ps1` / `.bat` / `.py` / `.sh`).
**CLI:**
```powershell
.\adb_burp.ps1 -Interactive -Serial <SERIAL>     # lalu pilih [4]
```
```bash
python adb_burp.py -a diagnose -s <SERIAL>
./adb_burp.sh -a diagnose -s <SERIAL>
```

Contoh ketika `adb reverse` hilang:
```
  http_proxy  : 127.0.0.1:9090
  adb reverse : -
  PC :9090    : LISTEN
  PC :8080    : LISTEN
Kesimpulan cepat:
[-] PENYEBAB: http_proxy aktif tapi adb reverse tcp:9090 HILANG -> app 'no internet'.
[*] Fix: python adb_burp.py --short-leaf -a connect -s <SERIAL>
```

---

### Menu [5] Install CA cert

**Fungsi:** push file `.crt/.cer` ke `/sdcard/burp-cert.crt` lalu buka dialog install
CA cert di Android (pilih *CA certificate*, butuh PIN).

**Interaktif:** `[5]` → masukkan path file (Enter = tampilkan instruksi manual).

**CLI:**
```powershell
.\adb_burp.ps1 -Action cert -CertPath C:\Burp\cacert.crt -Serial <SERIAL>
```
```bash
python adb_burp.py -a cert --cert-path C:/Burp/cacert.crt -s <SERIAL>
./adb_burp.sh -a cert --cert-path /path/cacert.crt -s <SERIAL>
```

**Tanpa file:** download cert langsung di browser HP lewat `http://burp`, rename
`.der → .crt`, buka file & install sebagai CA certificate. Untuk Android 7+ dengan
app non-`networkSecurityConfig`, pasang Magisk **trustusercerts** atau copy ke
`/system/etc/security/cacerts/<hash>.0` (`chmod 644`) lalu reboot.

---

### Menu [6] Generate / install Burp Short CA

**Fungsi:** panggil `gen_burp_short_ca.py` untuk bikin Root CA 90 hari (`Burp Short CA`)
dan — kalau diizinkan root — langsung pasang ke Android.

**Interaktif:** `[6]` → masa berlaku (default `90`) → hash CA lama yang mau dihapus
(opsional, cek daftar hash dari `ls /system/etc/security/cacerts/`, Enter = tidak hapus).

**CLI:**
```bash
# generate saja
python gen_burp_short_ca.py --days 90

# generate + install ke device root
python gen_burp_short_ca.py --days 90 --install --serial <SERIAL>

# sekalian hapus CA lama
python gen_burp_short_ca.py --days 90 --install --serial <SERIAL> --remove-old <OLD_HASH>
```

Output penting di `ca-short/`:
- `ca.der` + `server.key.pkcs8.der` → **import ke Burp** (*Proxy → Proxy settings →
  Import / export CA certificate → Import → Certificate and private key in DER format*)
- `<hash>.0` → file CA Android (`/system/etc/security/cacerts/`)

Selesai import: **restart Burp**, **reboot HP**, lalu jalankan Connect Normal
(ShortLeaf hanya kalau tetap kena `-213`).

---

### Menu [7] Ganti / pilih device

**Fungsi:** pilih ulang serial device dari daftar `adb devices` tanpa keluar dari menu
(berguna kalau colok 2 HP atau ganti kabel).

**Interaktif:** `[7]` → pilih nomor / ketik serial.

**CLI:** semua versi menerima `-Serial / -s / --serial`:
```powershell
.\adb_burp.ps1 -Action status -Serial <SERIAL>
```
```bash
python adb_burp.py -a status -s <SERIAL>
./adb_burp.sh -a status -s <SERIAL>
```

---

### Helper: `short_leaf_proxy.py`

Bisa dipakai **mandiri** kalau mau kontrol penuh (mis. port/Burp beda):

```bash
pip install cryptography
python short_leaf_proxy.py --port 9090 --burp 127.0.0.1:8080 --days 60
```
Lalu di terminal lain:
```bash
adb -s <SERIAL> reverse tcp:9090 tcp:9090
adb -s <SERIAL> shell settings put global http_proxy 127.0.0.1:9090
```

Forwarder ini membuat leaf ≤ 60 hari per host, lalu CONNECT + TLS ke Burp supaya
HTTP history / Intercept / Repeater tetap bekerja penuh. Pencatatan request/response
ke file **MATI by default** (tidak ada token/cookie yang ditulis ke disk); aktifkan
hanya kalau butuh debug dengan `--capture <path>` atau env `ADB_BURP_CAPTURE=<path>`
(**lokal, jangan di-commit**).

---

## Peta flag per versi

| Fitur | `adb_burp.ps1` / `.bat` | `adb_burp.py` | `adb_burp.sh` |
|---|---|---|---|
| Connect ShortLeaf | `-ShortLeaf -Action connect` | `--short-leaf -a connect` | `--short-leaf -a connect` |
| Connect Normal | `-Action connect` | `-a connect` | `-a connect` |
| Connect LAN | `-Lan -LanHost <ip>` | `--lan --lan-host <ip>` | `--lan --lan-host <ip>` |
| Port Burp | `-Port 8080` | `-p 8080` | `-p 8080` |
| Serial | `-Serial <id>` | `-s <id>` | `-s <id>` |
| Disconnect | `-ShortLeaf -Action disconnect` | `--short-leaf -a disconnect` | `--short-leaf -a disconnect` |
| Status | `-Action status` | `-a status` | `-a status` |
| Diagnosa | `-Interactive` → `[4]` | `-a diagnose` | `-a diagnose` |
| Install cert | `-Action cert -CertPath <file>` | `-a cert --cert-path <file>` | `-a cert --cert-path <file>` |
| Paksa menu | `-Interactive` | `-i` / `--interactive` | `-i` / `--interactive` |
| Path adb | `-Adb <path>` | `--adb <path>` | `--adb <path>` / `ADB_BURP_ADB` |

---

## Arsitektur (Normal default; ShortLeaf fallback)

```
Android app --TLS (leaf <=60d, CA 90d)--> 127.0.0.1:9090 (adb reverse / USB)
                                                  |
                                       short_leaf_proxy.py
                                                  |
                                                  v
                                     Burp 127.0.0.1:8080 --> Internet
```

**Normal (recommended):** `adb reverse tcp:8080 tcp:8080 → Burp 8080` (langsung, 1 lapis TLS).
Mode **LAN** menyetel proxy ke IP PC (Burp wajib bind `*:8080`).

---

## Setup Short CA (pertama kali)

```bash
python gen_burp_short_ca.py --days 90 --install --serial <SERIAL>
# import ca.der + server.key.pkcs8.der ke Burp, restart Burp, reboot HP
```

Detail lengkap ada di [ADB_BURP_README.md](ADB_BURP_README.md#setup-pertama-kali-burp-short-ca).

---

## Troubleshooting cepat

| Gejala | Fix |
|---|---|
| HP "no internet" di app, ping & Wi-Fi normal | Menu **[4] Diagnosa** → kalau `adb reverse` hilang, jalankan Connect lagi; kalau mau lepas Burp, jalankan **[2] Disconnect** |
| ShortLeaf bikin semua HTTPS gagal / HP "No internet" | Pakai **[1] → [1] Normal** (recommended). ShortLeaf itu fallback: dulu forwarder lama di `:9090` ngendap & memaksa ALPN `http/1.1`, jadi CONNECT abort; sekarang auto-restart tapi tetap lebih rapuh |
| `ERR_CERT_VALIDITY_TOO_LONG` / `-213` | Baru pakai **ShortLeaf** (mode [2]) + CA 90 hari; Normal tetap default |
| Play Store / download APK stuck 0% | `adb shell settings put global http_proxy :0`, update, lalu connect lagi |
| `adb reverse` kosong | Cek kabel USB & `adb devices`, jalankan Connect ulang |
| `:9090 MATI` / `:8080 MATI` di diagnosa | Nyalakan forwarder (Connect ShortLeaf) / nyalakan Burp |

---

## Keamanan & GitHub hygiene

File `ca-short/` **hanya lokal** (berisi private key CA & leaf). `.gitignore` sudah
mem-bloknya bersama `proxy_capture.log`, `*.burp`, `*.key`, `*.der`, `*.pem`, `*.crt`, `*.cer`.
Siapa pun yang clone repo harus generate CA miliknya sendiri.

```bash
git check-ignore -v ca-short/server.key.pkcs8.der
```

---

## Legal

Gunakan **hanya pada perangkat & akun milik sendiri** atau dengan izin tertulis
(bug bounty sesuai scope / lab). Tool ini tidak menyediakan bypass lisensi Burp
maupun circumvention otentikasi pihak ketiga.
