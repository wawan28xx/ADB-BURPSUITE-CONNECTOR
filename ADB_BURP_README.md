# adb_burp.ps1 — Android ↔ Burp Suite Proxy (Interaktif + Short-Leaf TLS)

Toolkit untuk menghubungkan **Android lewat USB/ADB** ke **Burp Suite** tanpa perlu
setting proxy Wi-Fi, dengan dukungan **mode interaktif** dan **short-leaf TLS forwarder**
untuk mengatasi `net::ERR_CERT_VALIDITY_TOO_LONG (-213)` pada Android WebView 159+ /
Cronet / Play Integrity.

> ⚠️ **Legal:** Gunakan hanya pada perangkat, akun, dan aplikasi milik sendiri atau
> dengan izin tertulis (bug bounty sesuai scope / laboratory). Tool ini tidak melakukan
> bypass lisensi Burp maupun otentikasi pihak ketiga.

---

## Daftar isi

- [Kenapa tool ini ada](#kenapa-tool-ini-ada)
- [Arsitektur](#arsitektur)
- [Struktur file](#struktur-file)
- [Persyaratan](#persyaratan)
- [Quick start (interaktif)](#quick-start-interaktif)
- [Menu interaktif](#menu-interaktif)
- [Mode CLI / scripting](#mode-cli--scripting)
- [Setup pertama kali: Burp Short CA](#setup-pertama-kali-burp-short-ca)
- [Alur kerja harian](#alur-kerja-harian)
- [Troubleshooting](#troubleshooting)
- [Keamanan & GitHub hygiene](#keamanan--github-hygiene)

---

## Kenapa tool ini ada

Tiga masalah klasik saat memasang proxy Burp di Android:

1. **Proxy Wi-Fi ribet & gampang putus.** `settings put global http_proxy <ip>:8080`
   bergantung IP LAN yang bisa berubah (apalagi kalau HP nyambung ke hotspot tether
   laptop). Solusinya `adb reverse tcp:9090 tcp:9090`, jadi HP selalu menuju
   `127.0.0.1:9090` yang diteruskan lewat kabel USB ke PC.
2. **`adb reverse` bisa hilang** (kabel dicabut, adb daemon restart, reboot HP),
   sementara `global http_proxy` tetap nyala. Akibatnya semua app yang patuh proxy
   kehilangan internet, padahal `ping` & Wi-Fi normal. Menu **Diagnosa** mendeteksi
   kondisi ini dalam sekali jalan.
3. **Burp 2025 memakai leaf cert 365 hari.** Chromium (Android System WebView 159+,
   Chrome 149+, Cronet / Finsky Play Integrity) menolak leaf > 200 hari dengan
   `net::ERR_CERT_VALIDITY_TOO_LONG` / error `-213`, walau Root CA sudah dipercaya.
   `short_leaf_proxy.py` menggantikan cert Burp di sisi device dengan **leaf ≤ 60 hari**
   yang ditandatangani **CA 90 hari** (`Burp Short CA`), lalu meneruskan request yang
   sudah didekripsi ke Burp sehingga HTTP history / Intercept / Repeater tetap penuh.

---

## Arsitektur

### Mode Normal (`-Port 8080`, tanpa `-ShortLeaf`) — **RECOMMENDED / default**
```
Android app  --HTTP/HTTPS-->  127.0.0.1:8080 (adb reverse via USB)
                                    |
                                    v
                          Burp 127.0.0.1:8080  -->  Internet
```

### Mode ShortLeaf (`-ShortLeaf`, fallback hanya untuk `-213`)
```
Android app  --TLS (leaf <=60d, CA 90d)-->  127.0.0.1:9090 (adb reverse via USB)
                                                  |
                                        short_leaf_proxy.py (Python)
                                        - terminasi TLS dengan cert pendek
                                        - CONNECT + TLS ke Burp, origin-form request
                                                  |
                                                  v
                                     Burp 127.0.0.1:8080  -->  Internet
```

### Mode LAN (`-Lan`)
```
Android app  --HTTP/HTTPS-->  <IP-LAN-PC>:8080  -->  Burp *:8080  -->  Internet
```
Burp wajib di-bind ke **All interfaces** (`*:8080`), bukan `127.0.0.1` saja.

---

## Struktur file

| File | Fungsi |
|---|---|
| `adb_burp.ps1` | **Versi utama (Windows PowerShell)** — interaktif + CLI: connect/disconnect/status/diagnosa/cert |
| `adb_burp.bat` | **Versi CMD (Windows)** — wrapper menu + CLI passthrough ke `.ps1` (bebas ExecutionPolicy) |
| `adb_burp.py` | **Versi Python (Windows/Linux/macOS)** — implementasi native stdlib, menu & CLI mirip `.ps1` |
| `adb_burp.sh` | **Versi Bash (Linux/macOS/Git Bash)** — implementasi native, ringan |
| `short_leaf_proxy.py` | Forwarder TLS port `9090` → Burp `8080`, leaf ≤ 60 hari |
| `gen_burp_short_ca.py` | Generator Root CA 90 hari + installer CA ke Android (root) |
| `ca-short/` | **LOCAL ONLY, JANGAN DI-COMMIT** — berisi private key CA & leaf |
| `README.md` | Landing page GitHub (ringkasan + quick start semua versi) |
| `ADB_BURP_README.md` | Dokumentasi lengkap ini |

---

## Persyaratan

| Kebutuhan | Wajib | Catatan |
|---|---|---|
| Windows + PowerShell 5.1+ | ✅ (untuk `.ps1` / `.bat`) | Murni built-in cmdlet; alternatif: `.py` (semua OS) atau `.sh` (Linux/macOS) |
| `adb.exe` | ✅ | Otomatis dicari di `PATH`, lalu `C:\platform-tools\adb.exe`; override `-Adb` |
| Android dengan USB debugging | ✅ | `adb devices` harus berstatus `device` |
| Burp Suite listening `127.0.0.1:8080` | ✅ | Bisa diganti `-Port` |
| Python 3.8+ + `cryptography` | hanya `-ShortLeaf` | `pip install cryptography` |
| Root / Magisk | untuk system CA | Supaya app non-`networkSecurityConfig` percaya CA Burp (Android 7+) |

---

## Quick start (interaktif)

Buka PowerShell, jalankan **tanpa argumen**:

```powershell
.\adb_burp.ps1
```

Kalau ada lebih dari satu device, script akan menampilkan daftar dan meminta nomor.
Pilih **`[1] Connect`** → **`[1] Normal` (recommended)** → Enter pada port default `8080`.

Atau langsung tanpa menu:

```powershell
.\adb_burp.ps1 -Action connect
.\adb_burp.ps1 -Action disconnect
```

**Versi lain (fitur sama):**

```powershell
# Windows CMD
adb_burp.bat
adb_burp.bat -ShortLeaf -Action connect

# Python (Windows / Linux / macOS)
python adb_burp.py
python adb_burp.py --short-leaf -a connect -s <SERIAL>

# Bash (Linux / macOS / Git Bash)
chmod +x adb_burp.sh
./adb_burp.sh --short-leaf -a connect -s <SERIAL>
```

---

## Menu interaktif

```
========================================
   ADB <-> BURP  (INTERACTIVE)
========================================
  Device aktif: <serial>
  [1] Connect   (Normal / ShortLeaf / LAN)
  [2] Disconnect (matikan proxy & hapus reverse)
  [3] Status
  [4] Diagnosa cepat (kenapa gak ada internet?)
  [5] Install CA cert (push + buka dialog)
  [6] Generate / install Burp Short CA (root)
  [7] Ganti / pilih device
  [0] Keluar
```

| Menu | Yang dilakukan |
|---|---|
| **1 — Connect** | Pilih mode **`[1] Normal` (recommended)** / `[2] ShortLeaf` (fallback `-213`) / `[3] LAN`, port Burp, lalu jalankan `adb reverse` + `settings put global http_proxy`. Pada ShortLeaf: forwarder lama di `:9090` di-restart, lalu start ulang, dan menonaktifkan captive portal detection. |
| **2 — Disconnect** | Auto-detect port reverse yang aktif, set `http_proxy :0`, hapus reverse `8080` **dan** `9090`. |
| **3 — Status** | Cetak `http_proxy`, `adb reverse --list`, device. |
| **4 — Diagnosa** | Cek proxy, reverse, listener PC `:9090`/`:8080`, proses `short_leaf_proxy.py`, proses Burp (`java`), CA terpasang, IP `wlan0`, lalu kasih kesimpulan & perintah fix. |
| **5 — Install CA cert** | Push `.crt/.cer` ke `/sdcard/burp-cert.crt` dan buka dialog install CA. Kosongkan path untuk instruksi manual lewat `http://burp`. |
| **6 — Generate / install Short CA** | Panggil `gen_burp_short_ca.py --days N --install --serial <serial>` (opsional hapus hash CA lama). |
| **7 — Ganti device** | Pilih ulang serial dari daftar `adb devices`. |
| **0 / q / exit** | Keluar. |

Semua prompt punya **default** — cukup tekan Enter untuk menerima nilai yang ditampilkan.
Mode interaktif otomatis aktif bila script dijalankan **tanpa argumen di terminal**;
bila dipanggil dari script/CI (stdin ter-redirect), perilaku tetap CLI seperti biasa.
Paksa menu dengan `-Interactive`.

---

## Mode CLI / scripting

| Parameter | Default | Keterangan |
|---|---|---|
| `-Action` | `connect` | `connect` \| `disconnect` \| `status` \| `cert` |
| `-Interactive` | off | Paksa buka menu interaktif |
| `-Serial` | auto | Serial `adb`; wajib bila >1 device (mode CLI) |
| `-Port` | `8080` | Port listener Burp di PC. Pada ShortLeaf = port Burp upstream (forwarder tetap `:9090`) |
| `-ShortLeaf` | off | Aktifkan forwarder leaf ≤ 60 hari |
| `-Lan` | off | Proxy langsung ke IP LAN PC |
| `-LanHost` | auto | Override IP LAN pada `-Lan` |
| `-CertPath` | `''` | File `.crt/.cer` untuk `-Action cert` |
| `-Adb` | auto | Path `adb.exe` |

Contoh:

```powershell
# Normal (recommended / default: Burp langsung 8080)
.\adb_burp.ps1 -Action connect -Serial <SERIAL>
.\adb_burp.ps1 -Action disconnect -Serial <SERIAL>

# ShortLeaf (fallback kalau kena -213)
.\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
.\adb_burp.ps1 -Action disconnect -Serial <SERIAL>

# Cek status & diagnosa lewat menu
.\adb_burp.ps1 -Interactive -Serial <SERIAL>

# Mode LAN (Burp bind *:8080)
.\adb_burp.ps1 -Lan -Port 8080 -LanHost 192.168.1.10 -Serial <SERIAL>

# Install cert manual
.\adb_burp.ps1 -Action cert -CertPath C:\Burp\cacert.crt -Serial <SERIAL>
```

---

## Setup pertama kali: Burp Short CA

Lewati bagian ini kalau memakai mode **Normal** dan CA Burp biasa sudah terpasang.

### 1. Generate CA 90 hari

```powershell
python .\gen_burp_short_ca.py --days 90
```

Output di `ca-short/`:

| File | Kegunaan |
|---|---|
| `ca.der` + `server.key.pkcs8.der` | Import ke Burp: *Proxy → Proxy settings → Import / export CA certificate → Import → Certificate and private key in DER format* |
| `ca.pem` | Referensi |
| `<subject_hash>.0` | File CA untuk Android (`/system/etc/security/cacerts/`) |

> CA berumur 90 hari membuat semua leaf yang digenerate Burp otomatis ≤ 90 hari.
> `short_leaf_proxy.py` membuat leaf sendiri ≤ 60 hari dari CA yang sama.

### 2. Pasang CA di Android (butuh root)

```powershell
python .\gen_burp_short_ca.py --days 90 --install --serial <SERIAL>
# kalau mau hapus CA lama:
python .\gen_burp_short_ca.py --days 90 --install --serial <SERIAL> --remove-old <HASH_LAMA>
```

Script menyalin file ke:
- `/data/misc/user/0/cacerts-added/<hash>.0`
- `/data/adb/modules/trustusercerts/system/etc/security/cacerts/<hash>.0`
- `/system/etc/security/cacerts/<hash>.0` (permission `644`)

Restart Burp setelah import, lalu **reboot device** agar Magisk `trustusercerts`
me-mount ulang system CA. Verifikasi:

```powershell
adb -s <SERIAL> shell su -c "ls -l /system/etc/security/cacerts/<hash>.0"
```

### 3. Hubungkan

```powershell
# Default: Normal (recommended, langsung ke Burp 8080)
.\adb_burp.ps1 -Action connect -Serial <SERIAL>

# Fallback hanya kalau WebView masih kena -213:
.\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
```

Cek di Burp: **Proxy → HTTP history** harus muncul request dari HP.

---

## Alur kerja harian

```powershell
# 1. Nyalakan Burp, colok HP, lalu:
.\adb_burp.ps1                      # menu -> [1] Connect -> [1] Normal (Enter)

# 2. Cek koneksi kalau ragu:
#    menu -> [4] Diagnosa cepat

# 3. Selesai testing -> matikan proxy supaya internet HP normal lagi:
.\adb_burp.ps1 -Action disconnect
```

**Kenapa selalu disconnect?** Selama `global http_proxy = 127.0.0.1:9090`,
semua HTTP/HTTPS app bergantung kabel USB + Burp + forwarder. Kalau salah satu
putus, HP kelihatan "tidak ada internet" walaupun Wi-Fi & ping normal.

Catatan: `-Action disconnect` **tidak mematikan** proses `short_leaf_proxy.py` di PC.
Proses itu menganggur di `:9090` dan tidak mengganggu HP. Kalau ingin membersihkannya:

```powershell
Get-CimInstance Win32_Process -Filter "Name='python.exe'" |
  Where-Object { $_.CommandLine -like '*short_leaf_proxy.py*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId }
```

---

## Troubleshooting

| Gejala | Penyebab paling umum | Fix |
|---|---|---|
| HP "no internet" di app, padahal Wi-Fi & `ping 8.8.8.8` normal | `http_proxy` masih mengarah ke proxy, tapi `adb reverse` hilang / listener mati | Menu **[4] Diagnosa**, lalu **[1] Connect → [1] Normal** atau `-Action disconnect` |
| ShortLeaf selalu bikin "No internet" / semua HTTPS gagal | Forwarder `:9090` lama ngendap (CONNECT 200 lalu TLS abort), atau ALPN `http/1.1` + double TLS ditolak app/Play Services | Pakai **[1] Connect → [1] Normal** (recommended). ShortLeaf sekarang auto-restart forwarder lama, tapi tetap hanya fallback |
| `net::ERR_CERT_VALIDITY_TOO_LONG` / `-213` / WebView error `Unexpected token '{'` | Leaf Burp 365 hari ditolak Chromium 159+ | Baru pakai `-ShortLeaf` (mode [2]) + CA 90 hari (lihat [setup](#setup-pertama-kali-burp-short-ca)) |
| Play Store / download APK stuck 0% saat proxy aktif | Finsky terganggu proxy + captive portal | Matikan proxy sementara: `adb shell settings put global http_proxy :0`, selesai update nyalakan lagi; `captive_portal_mode=0` sudah di-set otomatis oleh `-ShortLeaf` |
| App tetap TLS error walau CA terpasang | CA hanya di user store / Magisk trustusercerts belum me-mount | Pasang ke `/system/etc/security/cacerts/<hash>.0` (`644`), reboot |
| `adb reverse` gagal / kosong | Kabel USB data putus, USB debugging authorize, atau adb server restart | `adb devices`, `adb reverse --list`, jalankan connect ulang |
| `PC :9090 MATI` saat ShortLeaf | Forwarder Python belum jalan / `cryptography` belum ada | `pip install cryptography`, lalu connect ulang (auto-start forwarder) |
| `PC :8080 MATI` | Burp belum dibuka atau listener bukan `127.0.0.1:8080` | Buka Burp / sesuaikan `-Port` |
| Banyak device tapi mode CLI error | `-Serial` belum ditentukan | Pakai menu interaktif (`[7] Ganti device`) atau tambahkan `-Serial <serial>` |
| Port 9090 sudah dipakai proses lain | Konflik listener | Hentikan proses lama atau ubah `--port` pada `short_leaf_proxy.py` + `adb reverse` |
| Mode LAN tidak bisa connect | Burp bind `127.0.0.1` saja | Set Burp *Proxy settings → All interfaces*, cek firewall Windows |

Diagnosa otomatis:

```powershell
.\adb_burp.ps1 -Interactive
# pilih [4]
```

Contoh keluaran saat sehat:

```
=== DIAGNOSA ===
  http_proxy  : 127.0.0.1:9090
  adb reverse : UsbFfs tcp:9090 tcp:9090
  PC :9090    : LISTEN (PID 24800)
  PC :8080    : LISTEN (PID 8492)
  forwarder   : JALAN (PID 24800)
  Burp (java) : JALAN (PID 8492)
  system CA   : total=140  ShortCA=True (<hash>.0)
  IP wlan0    : inet 172.20.10.3/28 ...

Kesimpulan cepat:
[*] Proxy, reverse, dan listener PC kelihatan konsisten.
```

---

## Keamanan & GitHub hygiene

**Jangan pernah meng-upload file berikut ke GitHub:**

- `ca-short/` — berisi **private key** CA (`server.key.pkcs8.der`) dan semua `leaf-*.key`
- `proxy_capture.log` — tangkapan request/response (bisa berisi token, cookie, JWE)
- Project Burp (`.burp`), export HTTP history, screenshot dengan token/email/FCM
- File `.env`, `*.db`, hasil scan, dan artefak runtime lainnya

`.gitignore` di direktori ini sudah men-block `ca-short/` dan `proxy_capture.log`.
Orang yang clone repo harus **generate CA sendiri** dengan `gen_burp_short_ca.py`
(ini memang praktik yang benar: CA & private key bersifat per-device/per-tester).

Before push, cek cepat:

```powershell
git status --short
git check-ignore -v tools/mobile/ca-short/server.key.pkcs8.der
```

---

## Referensi

- Chromium root store: batas validitas leaf 200 hari (certificate issued ≥ 2026-03-15),
  100 hari (≥ 2027-03-15), 47 hari (≥ 2029-03-15) → penyebab `-213`.
- Android `settings put global http_proxy` + `adb reverse` (developer.android.com).
- Burp Suite CA import: *Proxy → Proxy settings → Import / export CA certificate*.
- `openssl x509 -subject_hash_old -in ca.pem` / implementasi Python di
  `gen_burp_short_ca.py::android_subject_hash()` untuk nama file CA Android.
