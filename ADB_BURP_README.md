# ADB BURP MOBILE — Panduan Teknis Lengkap (Android ↔ Burp Suite)

Toolkit untuk menghubungkan **Android lewat USB/ADB** ke **Burp Suite** tanpa setting
proxy Wi-Fi, dengan **mode interaktif** + CLI di 4 platform, **short-leaf TLS
forwarder** untuk mengatasi `net::ERR_CERT_VALIDITY_TOO_LONG (-213)` pada
Android WebView 159+ / Cronet / Play Integrity, serta **APEX Conscrypt CA inject**
(Knox-safe, tanpa reboot) untuk `ERR_CERT_AUTHORITY_INVALID (-202)` di Android 14+.

> 🟢 **Baru pertama kali?** Baca [README.md](README.md) untuk glosarium orang awam,
> instalasi dependensi dari nol (ADB, driver, Burp, Python/cryptography, CA), dan
> langkah copy-paste 5 menit. Panduan ini membahas detail teknis, arsitektur, CLI,
> setup Short CA, dan troubleshooting mendalam.
> 📊 **Diagram visual interaktif:** [workflow.html](workflow.html)

> ⚠️ **Legal:** Gunakan hanya pada perangkat, akun, dan aplikasi milik sendiri atau
> dengan izin tertulis (bug bounty sesuai scope / laboratory). Tool ini tidak melakukan
> bypass lisensi Burp maupun otentikasi pihak ketiga.

---

## Daftar isi

- [Kenapa tool ini ada](#kenapa-tool-ini-ada)
- [Arsitektur](#arsitektur)
- [Struktur file](#struktur-file)
- [Dependensi & checklist instalasi](#dependensi--checklist-instalasi)
- [Quick start (interaktif)](#quick-start-interaktif)
- [Menu interaktif](#menu-interaktif)
- [Mode CLI / scripting](#mode-cli--scripting)
- [Setup pertama kali: Burp Short CA](#setup-pertama-kali-burp-short-ca)
- [APEX CA inject (Android 14 / `-202` / Knox-safe)](#apex-ca-inject-android-14---202--knox-safe)
- [Alur kerja harian](#alur-kerja-harian)
- [Troubleshooting](#troubleshooting)
- [Keamanan & GitHub hygiene](#keamanan--github-hygiene)
- [Referensi](#referensi)

---

## Kenapa tool ini ada

Tiga masalah klasik saat memasang proxy Burp di Android:

1. **Proxy Wi-Fi ribet & gampang putus.** `settings put global http_proxy <ip>:8080`
   bergantung IP LAN yang bisa berubah (apalagi kalau HP nyambung ke hotspot tether
   laptop). Solusinya **`adb reverse tcp:8080 tcp:8080`**, jadi HP selalu menuju
   `127.0.0.1:8080` yang diteruskan lewat kabel USB ke PC — tanpa peduli IP Wi-Fi.
2. **`adb reverse` bisa hilang** (kabel dicabut, adb daemon restart, reboot HP),
   sementara `global http_proxy` tetap nyala. Akibatnya semua app yang patuh proxy
   kehilangan internet, padahal `ping` & Wi-Fi normal. Menu **[4] Diagnosa** mendeteksi
   kondisi ini dalam sekali jalan.
3. **Burp 2025 memakai leaf cert 365 hari.** Chromium (Android System WebView 159+,
   Chrome 149+, Cronet / Finsky Play Integrity) menolak leaf > 200 hari dengan
   `net::ERR_CERT_VALIDITY_TOO_LONG` / error `-213`, walau Root CA sudah dipercaya.
   `short_leaf_proxy.py` menggantikan cert Burp di sisi device dengan **leaf ≤ 60 hari**
   yang ditandatangani **CA 90 hari** (`Burp Short CA`), lalu meneruskan request yang
   sudah didekripsi ke Burp sehingga HTTP history / Intercept / Repeater tetap penuh.
4. **Android 14+ memindahkan CA sistem ke APEX Conscrypt** (`/apex/com.android.conscrypt/cacerts`,
   immutable), dan **Chrome 115+ hanya baca user CA store**. CA Burp yang cuma ada di
   `/system/etc/security/cacerts` memicu `ERR_CERT_AUTHORITY_INVALID` / `-202` pada app
   targetSdk 34+. Menu **[8] APEX CA inject** menyelesaikannya lewat bind-mount tmpfs
   ke namespace `init`/`zygote` **tanpa reboot & tanpa boot script Magisk**.

---

## Arsitektur

### Mode Normal (`-Port 8080`, tanpa `-ShortLeaf`) — **RECOMMENDED / default**

```
Android app  --HTTP/HTTPS-->  127.0.0.1:8080 (adb reverse via USB)
                                     |
                                     v
                           Burp 127.0.0.1:8080  -->  Internet
```

Satu lapis TLS langsung ke Burp, HTTP/2 & Play Services stabil, tanpa forwarder tambahan.

### Mode ShortLeaf (`-ShortLeaf`, fallback hanya untuk `-213`)

```
Android app  --TLS (leaf <=60d, CA 90d)-->  127.0.0.1:9090 (adb reverse via USB)
                                                   |
                                         short_leaf_proxy.py (Python)
                                         - terminasi TLS dengan cert pendek
                                         - CONNECT + TLS ke Burp, absolute-form request
                                                   |
                                                   v
                                      Burp 127.0.0.1:8080  -->  Internet
```

Menambah satu lapis TLS + memaksa ALPN `http/1.1`; lebih rapuh untuk koneksi
Google/Play Services. **Pakai hanya kalau Normal kena `-213`** dan CA 90 hari terpasang.

### Mode LAN (`-Lan`)

```
Android app  --HTTP/HTTPS-->  <IP-LAN-PC>:8080  -->  Burp *:8080  -->  Internet
```

Burp wajib di-bind ke **All interfaces** (`*:8080`), bukan `127.0.0.1` saja.

### APEX Conscrypt CA inject (menu `[8]`, Android 14+ / `-202`)

```
tmpfs /data/local/tmp/apex-ca  =  salinan 1:1 /apex/com.android.conscrypt/cacerts/*
                                  + <hash>.0 (CA Burp)
        |
        | nsenter --mount=/proc/<pid>/ns/mnt -- mount --bind
        v
init (pid 1) + zygote/zygote64  :  /apex/com.android.conscrypt/cacerts
        |                             + /data/misc/user/0/cacerts-added/<hash>.0 (Chrome 115+)
        v
semua app yang fork dari zygote mempercayai CA Burp (tanpa reboot)
```

Tidak ada tulisan ke `/system` atau image `/apex`, tidak ada `post-fs-data.sh` /
`service.sh`, tidak ada `resetprop`. Menjumlahkan CA di namespace `zygote64` harus
`120 + 1 = 121` (atau sesuai jumlah CA APEX bawaan device + 1).

---

## Struktur file

| File | Fungsi |
|---|---|
| `adb_burp.ps1` | **Versi utama (Windows PowerShell)** — interaktif + CLI: connect/disconnect/status/diagnosa/cert |
| `adb_burp.bat` | **Versi CMD (Windows)** — wrapper menu + CLI passthrough ke `.ps1` (bebas ExecutionPolicy) |
| `adb_burp.py` | **Versi Python (Windows/Linux/macOS)** — implementasi native stdlib, menu & CLI mirip `.ps1` |
| `adb_burp.sh` | **Versi Bash (Linux/macOS/Git Bash)** — implementasi native, ringan |
| `short_leaf_proxy.py` | Forwarder TLS port `9090` → Burp `8080`, leaf ≤ 60 hari (`cryptography`) |
| `gen_burp_short_ca.py` | Generator Root CA 90 hari + installer CA ke Android (root, `cryptography`) |
| `apex_ca_inject.sh` | Script **on-device** (Android 14+): tmpfs APEX CA + user CA store, `status`/`inject`/`cleanup`, Knox-safe tanpa reboot |
| `adb_apex_ca.py` | Wrapper CLI mandiri untuk `apex_ca_inject.sh` (Python stdlib, tanpa `cryptography`) |
| `ca-short/` | **LOCAL ONLY, JANGAN DI-COMMIT** — private key CA & leaf sementara |
| `README.md` | Landing page GitHub: glosarium, dependensi dari nol, quick start |
| `ADB_BURP_README.md` | Dokumentasi teknis lengkap ini |
| `workflow.html` | Diagram alur visual + tab perintah dengan tombol *copy* |
| `.gitignore` | Mem-blok `ca-short/`, `proxy_capture.log`, kunci & sertifikat |

---

## Dependensi & checklist instalasi

Instalasi lengkap dari nol (cara download ADB,driver, Burp, Python, aktifkan USB debugging,
pasang CA) ada di **[README.md → Dependensi dari nol](README.md#dependensi-dari-nol-instalasi-lengkap)**.
Ringkasan teknis + perintah verifikasi:

| Kebutuhan | Wajib | Verifikasi |
|---|---|---|
| Kabel USB **data** + USB debugging | ✅ | `adb devices` → `<SERIAL>	device` (bukan `unauthorized` / `offline`) |
| Android Platform Tools (`adb`) | ✅ | `adb version`; di Windows otomatis dicari di `PATH` lalu `C:\platform-tools\adb.exe`, override `-Adb` |
| Burp Suite listener `127.0.0.1:8080` | ✅ | *Proxy → Proxy settings* **Running**, *Intercept is off* |
| PowerShell 5.1+ / Bash | ✅ (untuk `.ps1`/`.bat` atau `.sh`) | `$PSVersionTable.PSVersion` / `bash --version` |
| Python 3.8+ | hanya `.py`, ShortLeaf, Short CA | `python --version` |
| `cryptography` | **hanya ShortLeaf & Short CA** | `python -m pip install cryptography` |
| Root / Magisk `trustusercerts` | opsional (system CA Android 7+) | `adb shell su -c "ls /system/etc/security/cacerts/"` |
| Root + `nsenter` (Magisk) | `-202` Android 14+ (menu `[8]`) | `adb shell su -c "command -v nsenter"` |

```powershell
# Checklist cepat Windows
adb version
adb devices
python --version                                         # opsional (Normal tidak butuh)
python -m pip install cryptography                       # hanya jika ShortLeaf / Short CA
.\adb_burp.ps1 -Action status
```

> Mode **Normal** + `.ps1` / `.bat` **tidak membutuhkan Python atau `cryptography`**.

---

## Quick start (interaktif)

Buka PowerShell di folder ini, jalankan **tanpa argumen**:

```powershell
.\adb_burp.ps1
```

Kalau ada lebih dari satu device, script menampilkan daftar dan meminta nomor.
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
adb_burp.bat -Action connect

# Python (Windows / Linux / macOS)
python adb_burp.py
python adb_burp.py -a connect -s <SERIAL>

# Bash (Linux / macOS / Git Bash)
chmod +x adb_burp.sh
./adb_burp.sh -a connect -s <SERIAL>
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
  [8] APEX CA inject (Android 14 / -202 / Knox-safe, tanpa reboot)
  [0] Keluar
```

| Menu | Yang dilakukan |
|---|---|
| **1 — Connect** | Pilih **`[1] Normal` (recommended)** / `[2] ShortLeaf` (fallback `-213`) / `[3] LAN`, port Burp, lalu jalankan `adb reverse` + `settings put global http_proxy`. Pada ShortLeaf: forwarder lama di `:9090` di-restart, start ulang, dan captive portal detection dimatikan. |
| **2 — Disconnect** | Set `http_proxy :0`, hapus `adb reverse` `8080` **dan** `9090` yang benar-benar ada. Tidak ada prompt port. |
| **3 — Status** | Cetak `http_proxy`, `adb reverse --list`, device. |
| **4 — Diagnosa** | Cek proxy, reverse, listener PC `:8080`/`:9090`, proses `short_leaf_proxy.py`, proses Burp (`java`), CA terpasang, IP `wlan0`, lalu kesimpulan & perintah fix. |
| **5 — Install CA cert** | Push `.crt/.cer` ke `/sdcard/burp-cert.crt` dan buka dialog install CA. Kosongkan path untuk instruksi manual lewat `http://burp`. |
| **6 — Generate / install Short CA** | Panggil `gen_burp_short_ca.py --days N --install --serial <serial>` (opsional hapus hash CA lama). |
| **7 — Ganti device** | Pilih ulang serial dari daftar `adb devices`. |
| **8 — APEX CA inject** | Submenu `[1] Inject core` (init + zygote, recommended), `[2] Inject all` (semua mount namespace), `[3] Status`, `[4] Cleanup`, `[5] Cleanup + hapus user CA`. Bisa minta `force-stop` package setelah inject. **Tanpa reboot & tanpa boot script.** |
| **0 / q / exit** | Keluar (proxy HP **tidak** ikut dimatikan). |

Semua prompt punya **default** — cukup tekan Enter. Mode interaktif aktif otomatis bila
script dijalankan **tanpa argumen di terminal**; bila dipanggil dari script/CI (stdin
ter-redirect), perilaku tetap CLI. Paksa menu dengan `-Interactive`.

---

## Mode CLI / scripting

| Parameter (`.ps1` / `.bat`) | Python (`.py`) | Bash (`.sh`) | Default | Keterangan |
|---|---|---|---|---|
| `-Action` | `-a` / `--action` | `-a` / `--action` | `connect` | `connect` \| `disconnect` \| `status` \| `cert` \| `apex-ca` (`.py`/`.sh` juga `diagnose`) |
| `-Interactive` | `-i` / `--interactive` | `-i` / `--interactive` | off | Paksa buka menu interaktif |
| `-Serial` | `-s` / `--serial` | `-s` / `--serial` | auto | Serial `adb`; wajib bila >1 device di mode CLI |
| `-Port` | `-p` / `--port` | `-p` / `--port` | `8080` | Port listener Burp. Pada ShortLeaf = port Burp upstream (forwarder tetap `:9090`) |
| `-ShortLeaf` | `--short-leaf` | `--short-leaf` | off | Aktifkan forwarder leaf ≤ 60 hari |
| `-Lan` | `--lan` | `--lan` | off | Proxy langsung ke IP LAN PC |
| `-LanHost` | `--lan-host` | `--lan-host` | auto | Override IP LAN pada mode LAN |
| `-CertPath` | `--cert-path` | `--cert-path` | `''` | File `.crt/.cer` untuk action `cert` |
| `-Adb` | `--adb` | `--adb` / `ADB_BURP_ADB` | auto | Path `adb` |
| `-ApexAction` | `--apex-action` | `--apex-action` | `inject` | `inject` \| `status` \| `cleanup` (khusus `apex-ca`) |
| `-ApexScope` | `--apex-scope` | `--apex-scope` | `core` | `core` = init + zygote/zygote64; `all` = semua mount namespace |
| `-ApexCa` | `--apex-ca` | `--apex-ca` | `ca-short/<hash>.0` | File `<8hex>.0` yang disuntikkan |
| `-ApexForceStop` | `--apex-force-stop` | `--apex-force-stop` | `''` | Package di-force-stop setelah inject, pisah koma |
| `-ApexRemoveUserCa` | `--apex-remove-user-ca` | `--apex-remove-user-ca` | `''` | Hash `<8hex>.0` yang dihapus saat `cleanup` |

Contoh (PowerShell):

```powershell
# Normal (recommended / default: Burp langsung 8080)
.\adb_burp.ps1 -Action connect -Serial <SERIAL>
.\adb_burp.ps1 -Action disconnect -Serial <SERIAL>

# ShortLeaf (fallback kalau kena -213)
.\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
.\adb_burp.ps1 -Action disconnect -Serial <SERIAL>   # flag -ShortLeaf tidak diperlukan

# Cek status & diagnosa lewat menu
.\adb_burp.ps1 -Interactive -Serial <SERIAL>         # lalu pilih [3] atau [4]

# Mode LAN (Burp bind *:8080)
.\adb_burp.ps1 -Lan -Port 8080 -LanHost 192.168.1.10 -Serial <SERIAL>

# Install cert manual
.\adb_burp.ps1 -Action cert -CertPath C:\Burp\cacert.crt -Serial <SERIAL>

# APEX CA inject (-202 Android 14 / Knox-safe, tanpa reboot)
.\adb_burp.ps1 -Action apex-ca -Serial <SERIAL> -ApexForceStop com.pinterest,com.android.chrome
.\adb_burp.ps1 -Action apex-ca -ApexAction status -Serial <SERIAL>
.\adb_burp.ps1 -Action apex-ca -ApexAction cleanup -Serial <SERIAL>
```

Contoh (Python / Bash):

```bash
python adb_burp.py -a connect -s <SERIAL>
python adb_burp.py -a diagnose -s <SERIAL>
python adb_burp.py -a apex-ca -s <SERIAL> --apex-force-stop com.pinterest,com.android.chrome
./adb_burp.sh -a connect -s <SERIAL>
./adb_burp.sh -a diagnose -s <SERIAL>
./adb_burp.sh -a apex-ca -s <SERIAL> --apex-force-stop com.pinterest,com.android.chrome
python adb_apex_ca.py -s <SERIAL> inject --force-stop com.pinterest,com.android.chrome
```

---

## Setup pertama kali: Burp Short CA

**Lewati bagian ini kalau memakai mode Normal dan CA Burp biasa sudah terpasang.**

### 1. Generate CA 90 hari

```powershell
python .\gen_burp_short_ca.py --days 90
```

Butuh Python 3.8+ + `cryptography` (`python -m pip install cryptography`). Output di `ca-short/`:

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

## APEX CA inject (Android 14 / `-202` / Knox-safe)

### Kapan dipakai

| Error | Arti | Solusi |
|---|---|---|
| `-202 ERR_CERT_AUTHORITY_INVALID` (Android 14+, terutama Samsung) | CA Burp belum dipercaya di APEX Conscrypt / user CA store | **Menu `[8]` APEX CA inject** |
| `-213 ERR_CERT_VALIDITY_TOO_LONG` | CA dipercaya, tapi leaf Burp 365 hari ditolak Chromium 159+ | **CA 90 hari + ShortLeaf** (bukan menu `[8]`) |

Pada Android 14+, `system/etc/security/cacerts` bukan lagi satu-satunya sumber CA sistem:
Conscrypt membaca `/apex/com.android.conscrypt/cacerts` (APEX immutable, ~120 CA).
Chrome 115+ juga **hanya** membaca `/data/misc/user/0/cacerts-added` (user CA store),
bukan `/system/etc/security/cacerts`. Karena itu CA yang sama harus ada di **tiga tempat**:
system store (Magisk module statis), user store (Chrome), dan APEX namespace (app targetSdk 34+).

### Cara kerja `apex_ca_inject.sh`

Dijalankan lewat `adb shell su -c "sh /data/local/tmp/apex_ca_inject.sh ..."` oleh menu `[8]`,
`adb_apex_ca.py`, atau langsung:

1. `require_root` + `print_device_info` + `warn_boot_scripts`: cek `id -u = 0`, `nsenter`,
   keberadaan `/apex/com.android.conscrypt/cacerts`, tampilkan `ro.boot.warranty_bit` /
   `knox.kg.state`, dan **peringatkan** (tanpa mengubah) boot script Magisk yang aktif.
   Kalau `trustusercerts` aktif, beri peringatan **jangan reboot**.
2. Validasi input: nama file wajib `<8hex>.0` (Android subject hash) dan isi PEM certificate.
3. `cleanup` idempoten dulu (me-unmount hanya mount dengan `st_dev` milik script ini).
4. Salin `<hash>.0` ke `/data/misc/user/0/cacerts-added/` (`system:system`, `644`,
   `u:object_r:misc_user_data_file:s0`) → Chrome 115+.
5. `mount -t tmpfs tmpfs /data/local/tmp/apex-ca`, salin **salinan persis 1:1** semua CA APEX
   asli + `<hash>.0`, `chown system:system`, `chmod 644`,
   `chcon u:object_r:system_security_cacerts_file:s0`, simpan `st_dev` di
   `/data/local/tmp/apex-ca.state`.
6. `unique_mount_ns_pids core` = PID 1 (`init`) + `pidof zygote` / `zygote64` (satu PID per
   mount namespace unik). Untuk `--scope all`, tambah semua namespace yang punya direktori
   APEX. Lakukan `nsenter --mount=/proc/<pid>/ns/mnt -- mount --bind <tmpfs> <APEX>`.
7. Verifikasi dari namespace `zygote64` bahwa `<APEX>/<hash>.0` ada & ukurannya cocok.

### Samsung / Knox safety rails

- **TIDAK reboot** — `post-fs-data.sh` / boot script Magisk Kitsune (terutama
  `trustusercerts`) jalan tiap boot dan merupakan penyebab bootloop, bukan CA statis.
  Menyalakan `trustusercerts` + reboot "halus" **tetap** berisiko bootloop.
- **TIDAK** menulis `/data/adb/modules/*`, `post-fs-data.sh`, `service.sh`, `/data/adb/*.d/*`.
- **TIDAK** `mount -o rw /system` / `/apex`, **TIDAK** `resetprop`, **TIDAK** ubah `ro.*`.
- `cleanup` hanya me-unmount namespace dengan `st_dev` APEX == `st_dev` tmpfs milik script.
- Injeksi **live-only** (hilang saat reboot penuh) → jalankan inject ulang setelah reboot.
- **Odin + firmware stock `SM-A055xx` wajib disiapkan** sebelum tindakan root apa pun.

### Perintah & verifikasi

```powershell
.\adb_burp.ps1 -Action apex-ca -Serial <SERIAL> -ApexForceStop com.pinterest,com.android.chrome
.\adb_burp.ps1 -Action apex-ca -ApexAction status -Serial <SERIAL>
.\adb_burp.ps1 -Action apex-ca -ApexAction cleanup -Serial <SERIAL>
.\adb_burp.ps1 -Action apex-ca -ApexAction cleanup -ApexRemoveUserCa <hash>.0 -Serial <SERIAL>
```

Output sehat (A05 / SM-A055F, Android 14):

```
[*] Knox: warranty_bit=1, knox.kg.state=Completed
[*] CA Burp: <hash>.0 (1208 bytes), scope=core
[+] User CA store: /data/misc/user/0/cacerts-added/<hash>.0 (Chrome 115+)
[*] tmpfs /data/local/tmp/apex-ca: <N> CA (APEX asli + <hash>.0), st_dev=<dev>
[+] Bind-mount berhasil di 3 namespace (sudah terpasang: 0), scope=core
[+] VERIFIKASI zygote(pid=<pid>): /apex/com.android.conscrypt/cacerts/<hash>.0 ada, size=1208
```

Cek manual dari device:

```powershell
adb -s <SERIAL> shell su -c "nsenter --mount=/proc/1103/ns/mnt -- ls -l /apex/com.android.conscrypt/cacerts/<hash>.0"
adb -s <SERIAL> shell su -c "ls -l /data/misc/user/0/cacerts-added/<hash>.0"
```

Kalau masih `-202` dengan `scope=core`, coba `-ApexScope all`. Kalau error berubah jadi
`-213`, CA sudah dipercaya dan masalahnya pindah ke umur leaf → pakai **ShortLeaf**.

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

**Kenapa selalu disconnect?** Selama `global http_proxy = 127.0.0.1:8080` (Normal)
atau `127.0.0.1:9090` (ShortLeaf), semua HTTP/HTTPS app bergantung kabel USB + Burp
(+ forwarder pada ShortLeaf). Kalau salah satu putus, HP kelihatan *"tidak ada internet"*
walaupun Wi-Fi & ping normal.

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
| HP "no internet" di app, padahal Wi-Fi & `ping` normal | `http_proxy` masih mengarah ke proxy, tapi `adb reverse` hilang / listener mati | Menu **[4] Diagnosa**, lalu **[1] Connect → [1] Normal** atau `-Action disconnect` |
| ShortLeaf selalu bikin "No internet" / semua HTTPS gagal | Forwarder `:9090` lama ngendap (CONNECT 200 lalu TLS abort), atau ALPN `http/1.1` + double TLS ditolak app/Play Services | Pakai **[1] Connect → [1] Normal** (recommended). ShortLeaf sekarang auto-restart forwarder lama, tapi tetap hanya fallback |
| `ERR_CERT_AUTHORITY_INVALID` / `-202` di Android 14 (Samsung) | CA belum ada di APEX Conscrypt / user CA store | Menu **[8] APEX CA inject** (tanpa reboot); kalau masih -202 coba `-ApexScope all`. Lihat [APEX CA inject](#apex-ca-inject-android-14---202--knox-safe) |
| `net::ERR_CERT_VALIDITY_TOO_LONG` / `-213` / WebView error | Leaf Burp 365 hari ditolak Chromium 159+ | Baru pakai `-ShortLeaf` (mode [2]) + CA 90 hari (lihat [setup](#setup-pertama-kali-burp-short-ca)) |
| Play Store / download APK stuck 0% saat proxy aktif | Finsky terganggu proxy + captive portal | Matikan proxy sementara: `adb shell settings put global http_proxy :0`, selesai update nyalakan lagi; `captive_portal_mode=0` sudah di-set otomatis oleh `-ShortLeaf` |
| App tetap TLS error walau CA terpasang (Android < 14 / WebView lama) | CA hanya di user store / Magisk trustusercerts belum me-mount | Pasang CA statis ke modul Magisk `/data/adb/modules/<mod>/system/etc/security/cacerts/<hash>.0` (`644`, tanpa boot script), atau aktifkan `trustusercerts` **hanya** kalau siap recovery Odin |
| Samsung bootloop / stuck boot | Boot script Magisk Kitsune (`trustusercerts` / `post-fs-data.sh`) berjalan tiap boot | Jangan reboot saat modul itu aktif; recovery pakai Odin + firmware stock `SM-A055xx`; gunakan menu `[8]` yang **tanpa reboot & tanpa boot script** |
| `adb reverse` gagal / kosong | Kabel USB data putus, USB debugging belum authorize, atau adb server restart | `adb devices`, `adb reverse --list`, jalankan connect ulang |
| `PC :9090 MATI` saat ShortLeaf | Forwarder Python belum jalan / `cryptography` belum ada | `python -m pip install cryptography`, lalu connect ulang (auto-start forwarder) |
| `PC :8080 MATI` | Burp belum dibuka atau listener bukan `127.0.0.1:8080` | Buka Burp / sesuaikan `-Port` |
| Banyak device tapi mode CLI error | `-Serial` belum ditentukan | Pakai menu interaktif (`[7] Ganti device`) atau tambahkan `-Serial <serial>` |
| Port 9090 sudah dipakai proses lain | Konflik listener | Hentikan proses lama atau ubah `--port` pada `short_leaf_proxy.py` + `adb reverse` |
| Mode LAN tidak bisa connect | Burp bind `127.0.0.1` saja | Set Burp *Proxy settings → All interfaces*, cek firewall Windows |

Diagnosa otomatis:

```powershell
.\adb_burp.ps1 -Interactive
# pilih [4]
```

Contoh keluaran saat sehat (PID ilustrasi, tiap sesi berbeda):

```
=== DIAGNOSA ===
  http_proxy  : 127.0.0.1:8080
  adb reverse : UsbFfs tcp:8080 tcp:8080
  PC :9090    : LISTEN (PID <pid-forwarder>)
  PC :8080    : LISTEN (PID <pid-burp>)
  forwarder   : MATI
  Burp (java) : JALAN (PID <pid-burp>)
  system CA   : total=140  ShortCA=False (generate CA dulu)
  APEX CA     : total=121  ShortCA=True  userCA=True  (Android 14 / -202)
  IP wlan0    : inet <ip-lan>/<prefix> ...

Kesimpulan cepat:
[*] Proxy, reverse, dan listener PC kelihatan konsisten.
```

Kalau memakai ShortLeaf + CA 90 hari, baris `PC :9090` / `forwarder` akan `LISTEN` /
`JALAN` dan `ShortCA=True (<hash>.0)`.

---

## Keamanan & GitHub hygiene

**Jangan pernah meng-upload file berikut ke GitHub:**

- `ca-short/` — berisi **private key** CA (`server.key.pkcs8.der`) dan semua `leaf-*.key`
- `proxy_capture.log` — tangkapan request/response (bisa berisi token, cookie, JWE)
- Project Burp (`.burp`), export HTTP history, screenshot dengan token/email/FCM
- File `.env`, `*.db`, hasil scan, dan artefak runtime lainnya

`.gitignore` di direktori ini sudah mem-blok `ca-short/`, `proxy_capture.log`, `*.burp`,
`*.der`, `*.pem`, `*.key`, `*.crt`, `*.cer`, dan `__pycache__/`.
Orang yang clone repo harus **generate CA sendiri** dengan `gen_burp_short_ca.py`
(ini memang praktik yang benar: CA & private key bersifat per-device/per-tester).

Pencatatan traffic di `short_leaf_proxy.py` **MATI by default**; aktifkan hanya untuk
debug lokal dengan `--capture <path>` atau env `ADB_BURP_CAPTURE=<path>`.

Before push, cek cepat dari folder repo:

```powershell
git status --short
git check-ignore -v ca-short/server.key.pkcs8.der
```

---

## Referensi

- Chromium root store: batas validitas leaf 200 hari (certificate issued ≥ 2026-03-15),
  100 hari (≥ 2027-03-15), 47 hari (≥ 2029-03-15) → penyebab `-213`.
- Android `settings put global http_proxy` + `adb reverse` (developer.android.com).
- Android Platform Tools: <https://developer.android.com/studio/releases/platform-tools>.
- Burp Suite CA import: *Proxy → Proxy settings → Import / export CA certificate*.
- `openssl x509 -subject_hash_old -in ca.pem` / implementasi Python di
  `gen_burp_short_ca.py::android_subject_hash()` untuk nama file CA Android.
- Android 14 APEX Conscrypt CA store: `/apex/com.android.conscrypt/cacerts`;
  Chrome 115+ Root Store: hanya user CA store + Chrome Root Store (bukan system CA store).
- Teknik live inject: tmpfs terpisah + `nsenter --mount=/proc/<pid>/ns/mnt -- mount --bind`
  ke namespace `init` (pid 1) dan `zygote` / `zygote64` — tanpa reboot / boot script.
