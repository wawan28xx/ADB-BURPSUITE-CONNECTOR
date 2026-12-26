# ADB BURP MOBILE — Android ↔ Burp Suite Connector

[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-blue)](#pilih-versi-connector)
[![Python](https://img.shields.io/badge/python-3.8%2B-yellow)](#dependensi-dari-nol)
[![Use](https://img.shields.io/badge/use-authorized%20testing%20only-red)](#legal)

**Tool ini jembatan antara HP Android dan Burp Suite lewat kabel USB.**

Biasanya biar traffic HP masuk ke Burp, orang menyetel proxy Wi-Fi dengan IP laptop yang
bisa berubah-ubah. Di sini cukup colok kabel USB, jalankan satu file, pilih menu **`[1] Connect`**
→ **`[1] Normal`** → Enter. Semua request HTTP/HTTPS dari aplikasi langsung muncul di
**Burp → Proxy → HTTP history**. Selesai testing, pilih **`[2] Disconnect`**, internet HP balik normal.

> **Default = Normal** (paling stabil, langsung ke Burp `:8080`).
> **ShortLeaf (`:9090`) = fallback**, hanya dipakai kalau muncul error
> `net::ERR_CERT_VALIDITY_TOO_LONG (-213)` di WebView 159+ / Cronet.

> 📊 **Panduan visual interaktif:** [workflow.html](workflow.html)
> 📖 **Panduan mendalam & troubleshooting lengkap:** [ADB_BURP_README.md](ADB_BURP_README.md)

---

## Daftar isi

- [Istilah orang awam (glosarium)](#istilah-orang-awam-glosarium)
- [Dependensi dari nol (instalasi lengkap)](#dependensi-dari-nol-instalasi-lengkap)
- [Cara pakai paling gampang (5 langkah)](#cara-pakai-paling-gampang-5-langkah)
- [Pilih versi connector](#pilih-versi-connector)
- [Menu interaktif](#menu-interaktif)
- [3 mode koneksi: Normal / ShortLeaf / LAN](#3-mode-koneksi-normal--shortleaf--lan)
- [Setup Burp Short CA (opsional)](#setup-burp-short-ca-opsional)
- [APEX CA inject: `-202` di Android 14 / Samsung Knox-safe](#apex-ca-inject-202-di-android-14--samsung-knox-safe)
- [Peta flag CLI](#peta-flag-cli)
- [Troubleshooting & FAQ](#troubleshooting--faq)
- [Keamanan & GitHub hygiene](#keamanan--github-hygiene)
- [Legal](#legal)

---

## Istilah orang awam (glosarium)

Kalau baru pertama kali pakai Burp + Android, pahami 8 istilah ini dulu supaya tidak bingung:

| Istilah | Arti sederhana |
|---|---|
| **ADB** (`adb.exe`) | "Remote control" resmi dari Google untuk ngatur HP Android lewat kabel USB. Tool ini memakai ADB untuk nyalakan/matikan proxy HP. |
| **USB debugging** | Izin di HP yang membolehkan komputer ngontrol HP lewat ADB. Harus diaktifkan dulu di *Developer options*. |
| **`adb reverse`** | Membuat "terowongan" dari HP ke komputer: saat HP menghubungi `127.0.0.1:8080`, sebenarnya ia menghubungi `127.0.0.1:8080` di PC (tempat Burp jalan). Tidak perlu tahu IP Wi-Fi. |
| **`http_proxy`** | Pengaturan di Android yang bilang: "semua traffic aplikasi lewat alamat ini dulu". Saat connect diisi `127.0.0.1:8080`; saat disconnect diisi `:0` (= mati). |
| **Burp listener** | "Pintu masuk" Burp (`127.0.0.1:8080` by default) yang menerima traffic dari HP. Kalau Burp mati, HP tidak ada internet saat proxy aktif. |
| **CA certificate** | "Kartu identitas" yang bikin HP percaya Burp boleh membuka (mengintip) HTTPS. Tanpa CA terpasang, aplikasi akan error sertifikat. |
| **Leaf cert / `-213`** | Sertifikat sementara per-domain yang dibuat Burp. Burp 2025 bikin umurnya 365 hari, sedangkan WebView 159+ menolak > 200 hari → error `-213`. Itu sebabnya ada mode **ShortLeaf** (leaf ≤ 60 hari). |
| **APEX Conscrypt / `-202`** | Di Android 14+, CA sistem pindah dari `/system/etc/security/cacerts` ke `/apex/com.android.conscrypt/cacerts` yang *read-only*. Kalau CA Burp cuma ada di `/system` atau user store, app targetSdk 34+ bilang `ERR_CERT_AUTHORITY_INVALID (-202)`. Menu **`[8] APEX CA inject`** menyuntikkan CA ke APEX **tanpa reboot**. |
| **Normal vs ShortLeaf** | **Normal** = HP → Burp langsung (`:8080`). **ShortLeaf** = HP → forwarder Python (`:9090`, bikin leaf pendek) → Burp (`:8080`). Normal default karena lebih stabil. |
| **Root / Magisk trustusercerts** | Android 7+ tidak mempercayai CA yang diinstall sebagai "user" oleh app yang tidak mengizinkan. Root + modul `trustusercerts` memindahkan CA ke *system store* supaya app tersebut ikut percaya. **Opsional**, tidak wajib untuk aplikasi yang sudah izin user CA. **Jangan aktifkan `trustusercerts` di Samsung/Knox + Magisk Kitsune sebelum reboot** (risiko bootloop). |

---

## Dependensi dari nol (instalasi lengkap)

Tabel cepat: **mana yang wajib, mana yang opsional**

| # | Dependensi | Wajib untuk | Kenapa perlu | Cara cek berhasil |
|---|---|---|---|---|
| 1 | **HP Android + kabel USB data** | Semua mode connect via USB | Kabel pengisi daya murah kadang cuma ada kabel listrik, tidak ada kabel data → `adb devices` kosong | `adb devices` muncul serial + `device` |
| 2 | **USB debugging ON** | Semua | Izinkan PC mengatur proxy HP | Muncul popup *"Allow USB debugging?"* → centang *Always allow* → Allow |
| 3 | **Android Platform Tools (`adb`)** | Semua | Alat komunikasi PC ↔ HP | `adb version` keluar versi, bukan *"not recognized"* |
| 4 | **Driver ADB (khusus Windows, kalau perlu)** | Windows yang belum terdeteksi | Biar Windows mengenali HP sebagai perangkat ADB | `adb devices` tidak kosong / tidak `offline` |
| 5 | **Burp Suite (Community atau Pro)** | Semua | Proxy yang membaca & mengubah traffic | Burp jalan, *Proxy → Proxy settings* ada `127.0.0.1:8080` **Running** |
| 6 | **PowerShell 5.1+ / Bash** | `.ps1`/`.bat` atau `.sh` | Menjalankan connector | `powershell $PSVersionTable` / `bash --version` |
| 7 | **Python 3.8+** | `adb_burp.py`, ShortLeaf, Short CA | Connector Python & generator sertifikat | `python --version` → `Python 3.x` |
| 8 | **`cryptography` (pip)** | **Hanya ShortLeaf & Short CA** | Membuat leaf cert ≤ 60 hari & Root CA 90 hari | `python -c "import cryptography; print(cryptography.__version__)"` |
| 9 | **Root + Magisk `trustusercerts`** | Opsional (app non-NSC / Android 7+) | Supaya app yang tidak percaya user CA tetap bisa di-intercept | `adb shell su -c "ls /system/etc/security/cacerts/"` muncul hash CA |
| 10 | **Root + `nsenter` (Magisk)** | Android 14+ & `-202` (menu `[8]`) | Menyuntik CA ke APEX Conscrypt + user CA store **tanpa reboot** | `adb shell su -c "command -v nsenter"` keluar path |

**Ringkasan per mode:**

| Mode | ADB | Burp | Python | `cryptography` | Root |
|---|---|---|---|---|---|
| **Normal** (default) | ✅ | ✅ | ❌ (kecuali pakai `adb_burp.py`) | ❌ | opsional |
| **ShortLeaf** (fallback `-213`) | ✅ | ✅ | ✅ | ✅ | ✅ (CA 90 hari di system store) |
| **LAN** (tanpa kabel) | ✅ (sekadar set proxy) | ✅ (bind `*:8080`) | ❌ | ❌ | opsional |
| **Menu [6] Short CA** | ✅ | ✅ | ✅ | ✅ | ✅ (kalau `--install`) |
| **Menu [8] APEX CA** (`-202`, Android 14) | ✅ | ✅ | ❌ (cukup `.ps1` / `.sh`) | ❌ | ✅ (`su` + `nsenter`) |

### 1. Aktifkan USB debugging di HP

1. Buka **Settings → About phone** → ketuk **Build number** 7 kali sampai muncul *"You are now a developer"*.
2. Buka **Settings → System → Developer options** → aktifkan **USB debugging**.
3. Colok kabel USB data ke PC. Di HP muncul popup **"Allow USB debugging?"** → centang *Always allow from this computer* → **Allow**.
4. Kalau HP mau mode file transfer, pilih **File Transfer / MTP** (jangan *Charge only*).

### 2. Pasang ADB (Android Platform Tools)

**Windows (paling umum):**

1. Download `platform-tools-latest-windows.zip` dari
   <https://developer.android.com/studio/releases/platform-tools> (tautan *Download SDK Platform-Tools for Windows*).
2. Extract ke `C:\platform-tools` → harus ada `C:\platform-tools\adb.exe`.
3. Tambahkan ke PATH supaya bisa ketik `adb` dari folder mana saja:
   - **Cara GUI:** Win + R → `sysdm.cpl` → *Advanced* → *Environment Variables* →
     di **User variables** pilih `Path` → *Edit* → *New* → isi `C:\platform-tools` → OK.
   - **Cara cepat (sesi PowerShell ini saja):**
     ```powershell
     $env:Path += ';C:\platform-tools'
     ```
   - **Cara permanen (PowerShell, butuh buka terminal baru):**
     ```powershell
     [Environment]::SetEnvironmentVariable('Path', [Environment]::GetEnvironmentVariable('Path','User') + ';C:\platform-tools', 'User')
     ```
4. Tutup & buka terminal baru, lalu cek:
   ```powershell
   adb version
   adb devices
   ```
   Output yang benar:
   ```
   List of devices attached
   <SERIAL>	device
   ```

> Connector juga otomatis cari `C:\platform-tools\adb.exe` walaupun PATH belum di-set,
> atau bisa dipaksa dengan `-Adb "C:\platform-tools\adb.exe"`.

**Kalau `adb devices` kosong / `unauthorized` / `offline` di Windows:**

| Gejala | Fix |
|---|---|
| `unauthorized` | Di HP muncul popup izin USB debugging → **Allow** (centang *Always allow*). Kalau popup hilang: *Developer options → Revoke USB debugging authorizations*, cabut-colok kabel. |
| `offline` | Cabut-colok kabel / ganti kabel data, lalu `adb kill-server; adb start-server; adb devices`. |
| Kosong sama sekali | Cek kabel data, mode MTP, dan **driver**: install *Google USB Driver* lewat Android SDK Manager atau *Universal ADB Driver*. Cek di *Device Manager* apakah muncul *Android ADB Interface*. |
| `adb` tidak dikenal | PATH belum Benar / terminal belum di-restart → cek `echo $env:Path` atau pakai `-Adb`. |

**macOS:**
```bash
brew install android-platform-tools
adb devices
```

**Linux (Debian/Ubuntu):**
```bash
sudo apt update && sudo apt install -y adb
adb devices
```
Kalau HP tidak terdeteksi, tambahkan aturan udev Google (`51-android.rules`) atau cek `lsusb`.

### 3. Pasang Burp Suite

1. Download **Burp Suite Community** (gratis, cukup untuk intercept/proxy dasar) di
   <https://portswigger.net/burp/communitydownload>, atau **Burp Suite Pro** (berlisensi)
   di <https://portswigger.net/burp/pro>. **Tool ini tidak menyediakan bypass lisensi Burp.**
2. Install & jalankan Burp → pilih **Temporary project** → **Use Burp defaults**.
3. Buka tab **Proxy → Proxy settings** → pastikan ada listener:
   ```
   Bind to port: 8080
   Bind to address: 127.0.0.1   (Loopback only)
   Running: ✔
   ```
   Kalau mati, centang / klik tombol *Running* (atau *Add* listener baru).
4. Di tab **Proxy → Intercept**, pastikan **Intercept is off** supaya request langsung lewat
   dan langsung terlihat di **Proxy → HTTP history**.
5. Buka <http://burp> di browser PC kalau ingin mengecek Burp hidup.

> Mode **LAN** butuh listener di-bind ke **All interfaces** (`*:8080`), bukan `127.0.0.1` saja.

### 4. Pasang Python + `cryptography` (hanya kalau pakai ShortLeaf / Short CA)

Mode **Normal** dan connector `.ps1` / `.bat` **tidak butuh Python sama sekali**.
Python dibutuhkan kalau:
- menjalankan `adb_burp.py`, **`atau`**
- memakai **ShortLeaf** (`short_leaf_proxy.py`), **`atau`**
- membuat **Burp Short CA** (`gen_burp_short_ca.py`).

**Windows:**
1. Download Python 3.10+ dari <https://www.python.org/downloads/>.
2. Saat install, **centang "Add python.exe to PATH"** → *Install Now*.
3. Buka terminal baru lalu jalankan:
   ```powershell
   python --version
   python -m pip install --upgrade pip
   python -m pip install cryptography
   python -c "import cryptography; print(cryptography.__version__)"
   ```
   Kalau `python` tidak dikenal, coba `py --version` (Windows Python Launcher).

**macOS / Linux:**
```bash
python3 --version
python3 -m pip install cryptography
python3 -c "import cryptography; print(cryptography.__version__)"
```
Di Linux, kalau `pip` tidak ada: `sudo apt install -y python3-pip python3-cryptography`.

### 5. CA certificate supaya HTTPS terbaca (opsional tapi penting)

Tanpa CA Burp, request **HTTP** tetap terlihat, tapi **HTTPS** akan error sertifikat di aplikasi.

- **Cara paling gampang (user CA):** buka `http://burp` di browser HP → unduh **CA Certificate** →
  rename `.der` menjadi `.crt` → buka file → install sebagai **CA certificate** (butuh PIN HP).
  Atau lewat menu **`[5] Install CA cert`** kalau sudah punya file `.crt/.cer`.
- **Android 7+ dengan app yang ketat:** CA user tidak dipercaya kecuali app punya
  `networkSecurityConfig` yang mengizinkan user CA. Kalau HP **root / Magisk**, pasang modul
  **MagiskTrustUserCerts** (`trustusercerts`) atau salin CA ke
  `/system/etc/security/cacerts/<hash>.0` (`chmod 644`) lalu reboot.
- **Kalau kena `-213` (WebView 159+ / Cronet):** butuh **Burp Short CA 90 hari** +
  mode **ShortLeaf** → lihat [Setup Burp Short CA](#setup-burp-short-ca-opsional).

> Semua langkah CA ini **hanya untuk HP / akun milik sendiri** atau lab yang diizinkan.

### 6. Dependensi opsional lain

| Tool | Perlu? | Fungsi |
|---|---|---|
| **PowerShell 5.1+** | Built-in di Windows 10/11 | Menjalankan `adb_burp.ps1` (tidak perlu install apa-apa) |
| **Bash** | Built-in Linux/macOS; Git Bash di Windows | Menjalankan `adb_burp.sh` |
| **OpenSSL** | ❌ tidak wajib | `gen_burp_short_ca.py` sudah menghitung hash CA Android sendiri |
| **Magisk + trustusercerts** | opsional, butuh root | Memindahkan user CA ke system CA store |

---

## Cara pakai paling gampang (5 langkah)

Contoh di **Windows PowerShell**, dari folder `ADB BURP MOBILE`:

**1. Pastikan Burp jalan** di `127.0.0.1:8080` (Intercept OFF) dan HP terdeteksi:
```powershell
adb devices
```
Expected:
```
List of devices attached
<SERIAL>	device
```

**2. Pasang CA Burp di HP** (sekali saja): buka `http://burp` di browser HP → download CA →
rename `.der` → `.crt` → install sebagai *CA certificate*.

**3. Jalankan connector tanpa argumen:**
```powershell
.\adb_burp.ps1
```
Expected menu:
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
  [8] APEX CA inject (Android 14 / -202 / Knox-safe, tanpa reboot)
  [0] Keluar
```

**4. Tekan `1` Enter → `1` Enter → Enter pada port 8080:**
```
  [1] Normal     (recommended: adb reverse -> Burp 127.0.0.1:8080 langsung)
  [2] ShortLeaf  (fallback: WebView 159+ / Cronet / -213; lewat forwarder :9090)
  [3] LAN        (proxy ke IP PC, Burp bind All interfaces)
```
Expected:
```
[*] adb reverse tcp:8080 tcp:8080  (device -> PC Burp 127.0.0.1:8080)
[+] Proxy aktif: 127.0.0.1:8080
```
Lalu buka aplikasi di HP → cek **Burp → Proxy → HTTP history**, request harus muncul.

**5. Selesai? Pilih `[2]` Disconnect:**
```
[+] Proxy dimatikan (http_proxy=':0'), tcp:8080 dihapus
```
Internet HP balik normal.

> **Semua prompt punya default** — cukup menekan Enter. Kalau ada >1 HP nyambung,
> script akan minta memilih nomor device dulu. Tanpa argumen di terminal otomatis buka menu;
> kalau dipanggil dari script/CI (stdin ter-redirect), otomatis pakai mode CLI.

---

## Pilih versi connector

Semua versi **fitur & perilakunya sama** — pilih sesuai sistem operasi:

| File | Platform | Cara jalan | Keterangan |
|---|---|---|---|
| `adb_burp.ps1` | Windows | `.\adb_burp.ps1` | **Versi utama**, PowerShell 5.1+ (sudah ada di Windows) |
| `adb_burp.bat` | Windows CMD | `adb_burp.bat` | Wrapper CMD, bebas `ExecutionPolicy`, bisa double-click, meneruskan argumen ke `.ps1` |
| `adb_burp.py` | Windows / Linux / macOS | `python adb_burp.py` | Native Python, stdlib saja untuk Normal, cocok untuk CI / cross-platform |
| `adb_burp.sh` | Linux / macOS / Git Bash | `./adb_burp.sh` | Native Bash, ringan (`chmod +x adb_burp.sh` dulu) |

File pendukung:
- `short_leaf_proxy.py` — forwarder TLS `:9090 → Burp :8080` (butuh `cryptography`)
- `gen_burp_short_ca.py` — generator Root CA 90 hari + installer CA Android (root)
- `apex_ca_inject.sh` — script on-device: tmpfs APEX CA + user CA store (tanpa reboot/boot script)
- `adb_apex_ca.py` — wrapper CLI mandiri untuk `apex_ca_inject.sh`
- `workflow.html` — diagram alur + tab perintah dengan tombol *copy*
- `ADB_BURP_README.md` — referensi lengkap & tabel troubleshooting

---

## Menu interaktif

| Menu | Yang dilakukan |
|---|---|
| **`[1] Connect`** | Pilih mode **`[1] Normal` (recommended)** / `[2] ShortLeaf` (fallback `-213`) / `[3] LAN`, port Burp, lalu `adb reverse` + set `http_proxy`. |
| **`[2] Disconnect`** | Set `http_proxy = :0` dan hapus reverse `8080` **&** `9090` yang aktif. Tidak perlu pilih port. |
| **`[3] Status`** | Cetak `http_proxy`, `adb reverse --list`, dan serial device aktif. |
| **`[4] Diagnosa cepat`** | Cek proxy, reverse, listener PC `:8080`/`:9090`, proses Burp/forwarder, CA sistem, IP `wlan0` → kasih **penyebab + perintah fix**. Dipakai kalau HP tiba-tiba "no internet". |
| **`[5] Install CA cert`** | Push `.crt/.cer` ke `/sdcard/burp-cert.crt` lalu buka dialog install CA (butuh PIN). Kosongkan path untuk instruksi manual. |
| **`[6] Generate / install Burp Short CA`** | Panggil `gen_burp_short_ca.py` (default 90 hari), opsional hapus hash CA lama. Butuh Python + `cryptography` + root untuk `--install`. |
| **`[7] Ganti / pilih device`** | Pilih ulang serial dari `adb devices` tanpa keluar menu. |
| **`[8] APEX CA inject`** | Android 14 / `-202` / Samsung Knox-safe: salin 1:1 CA APEX asli + CA Burp ke tmpfs terpisah, bind-mount ke namespace `init`/`zygote`, dan salin CA ke user store (Chrome 115+). **Tanpa reboot, tanpa boot script, tanpa ubah `/system` atau `/apex`.** Submenu: `[1] Inject core` (recommended), `[2] Inject all`, `[3] Status`, `[4] Cleanup`, `[5] Cleanup + hapus user CA`. |
| **`[0] Keluar`** | Tutup menu (**proxy HP tetap menyala** — jangan lupa `[2] Disconnect`). |

---

## 3 mode koneksi: Normal / ShortLeaf / LAN

### `[1] Normal` — RECOMMENDED / default

```
HP Android ──HTTPS──> 127.0.0.1:8080 (adb reverse via USB) ──> Burp 127.0.0.1:8080 ──> Internet
```
Langsung satu lapis TLS ke Burp, HTTP/2 & Play Services paling stabil.

```powershell
.\adb_burp.ps1 -Action connect -Serial <SERIAL>
```
```bash
python adb_burp.py -a connect -s <SERIAL>
./adb_burp.sh -a connect -s <SERIAL>
```

### `[2] ShortLeaf` — fallback, HANYA kalau kena `-213`

```
HP Android ──TLS leaf ≤60d──> 127.0.0.1:9090 (adb reverse)
        ──> short_leaf_proxy.py ──> Burp 127.0.0.1:8080 ──> Internet
```
Dipakai **hanya** kalau Normal menghasilkan `net::ERR_CERT_VALIDITY_TOO_LONG (-213)` pada
WebView 159+ / Cronet, dan CA 90 hari sudah terpasang. Forwarder lama di `:9090` otomatis
di-restart; captive portal detection dimatikan.

```powershell
.\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
```
```bash
python adb_burp.py --short-leaf -a connect -s <SERIAL>
./adb_burp.sh --short-leaf -a connect -s <SERIAL>
```

### `[3] LAN` — tanpa kabel USB

HP diset langsung ke `<IP-LAN-PC>:8080`. **Wajib:** Burp listener di-bind ke
**All interfaces** (`*:8080`) dan HP + PC satu jaringan.

```powershell
.\adb_burp.ps1 -Lan -LanHost 192.168.1.10 -Port 8080 -Serial <SERIAL>
```
```bash
python adb_burp.py --lan --lan-host 192.168.1.10 -p 8080 -s <SERIAL>
./adb_burp.sh --lan --lan-host 192.168.1.10 -p 8080 -s <SERIAL>
```

---

## Setup Burp Short CA (opsional)

**Lewati ini kalau mode Normal sudah lancar.** Diperlukan kalau WebView / Cronet menolak
leaf Burp 365 hari dengan error `-213`.

```powershell
# Butuh Python 3.8+ & cryptography; --install butuh root
python gen_burp_short_ca.py --days 90 --install --serial <SERIAL>
```

Output di `ca-short/` (**lokal, jangan di-commit**):

| File | Kegunaan |
|---|---|
| `ca.der` + `server.key.pkcs8.der` | Import ke Burp: *Proxy → Proxy settings → Import / export CA certificate → Import → Certificate and private key in DER format* |
| `ca.pem` | Referensi |
| `<hash>.0` | File CA Android untuk `/system/etc/security/cacerts/` |

Selesai import: **restart Burp** → **reboot HP** → coba **Normal** dulu; ShortLeaf hanya
kalau `-213` masih muncul. Detail lengkap ada di
[ADB_BURP_README.md](ADB_BURP_README.md#setup-pertama-kali-burp-short-ca).

---

## APEX CA inject: `-202` di Android 14 / Samsung Knox-safe

Kalau CA Burp sudah terpasang tapi aplikasi masih bilang **`ERR_CERT_AUTHORITY_INVALID (-202)`**,
kemungkinan besar HP pakai **Android 14+** yang menyimpan CA sistem di **APEX Conscrypt**
(`/apex/com.android.conscrypt/cacerts`, immutable). Selain itu **Chrome 115+ hanya percaya
user CA store** (`/data/misc/user/0/cacerts-added`), bukan `/system/etc/security/cacerts`.

Menu **`[8] APEX CA inject`** (atau `python adb_apex_ca.py`) menangani keduanya sekaligus:

1. Menyalin **semua CA APEX asli** + 1 file `<hash>.0` Burp ke tmpfs terpisah
   `/data/local/tmp/apex-ca` (tidak menulis `/system` / `/apex`).
2. Bind-mount tmpfs itu ke `/apex/com.android.conscrypt/cacerts` di mount namespace
   `init` + `zygote`/`zygote64` (`core`, default) atau semua namespace (`all`).
3. Menyalin `<hash>.0` yang sama ke `/data/misc/user/0/cacerts-added/` untuk Chrome 115+.

```powershell
.\adb_burp.ps1 -Action apex-ca -Serial <SERIAL> -ApexForceStop com.pinterest,com.android.chrome
.\adb_burp.ps1 -Action apex-ca -ApexAction status -Serial <SERIAL>
.\adb_burp.ps1 -Action apex-ca -ApexAction cleanup -Serial <SERIAL>
```
```bash
python adb_burp.py -a apex-ca -s <SERIAL> --apex-force-stop com.pinterest,com.android.chrome
./adb_burp.sh -a apex-ca -s <SERIAL> --apex-force-stop com.pinterest,com.android.chrome
python adb_apex_ca.py -s <SERIAL> inject --force-stop com.pinterest,com.android.chrome
```

**Kenapa aman untuk Samsung / Knox / Magisk Kitsune:**

- **TIDAK reboot** (bootloop biasanya datang dari boot script Magisk seperti `trustusercerts`
  yang jalan tiap boot, bukan dari CA statis).
- **TIDAK** membuat `post-fs-data.sh`, `service.sh`, atau modul Magisk baru; **TIDAK**
  mengaktifkan `trustusercerts`.
- **TIDAK** `mount -o rw /system` / `/apex`, **TIDAK** `resetprop`, **TIDAK** ubah `ro.*`.
- `cleanup` hanya me-unmount bind-mount yang `st_dev`-nya sama dengan tmpfs milik script ini.
- Injeksi ini **bersifat live-only**: kalau HP di-reboot penuh, jalankan inject ulang.

> ⚠️ **Peringatan Samsung:** sebelum reboot apa pun, pastikan modul `trustusercerts` dalam
> kondisi **disabled** dan siapkan Odin + firmware stock `SM-A055xx` untuk recovery.
> Urutan error juga penting: `-202` = CA belum dipercaya (menu `[8]`), sedangkan `-213`
> = leaf Burp terlalu lama (menu `[1] → [2] ShortLeaf`).

---

## Peta flag CLI

| Fitur | `adb_burp.ps1` / `.bat` | `adb_burp.py` | `adb_burp.sh` |
|---|---|---|---|
| Connect Normal (default) | `-Action connect` | `-a connect` | `-a connect` |
| Connect ShortLeaf | `-ShortLeaf -Action connect` | `--short-leaf -a connect` | `--short-leaf -a connect` |
| Connect LAN | `-Lan -LanHost <ip>` | `--lan --lan-host <ip>` | `--lan --lan-host <ip>` |
| Port Burp | `-Port 8080` | `-p 8080` | `-p 8080` |
| Serial device | `-Serial <id>` | `-s <id>` | `-s <id>` |
| Disconnect (hapus 8080 + 9090) | `-Action disconnect` | `-a disconnect` | `-a disconnect` |
| Status | `-Action status` | `-a status` | `-a status` |
| Diagnosa | `-Interactive` → `[4]` | `-a diagnose` | `-a diagnose` |
| Install cert | `-Action cert -CertPath <file>` | `-a cert --cert-path <file>` | `-a cert --cert-path <file>` |
| APEX CA inject (`-202`) | `-Action apex-ca [-ApexAction inject\|status\|cleanup] [-ApexScope core\|all] [-ApexForceStop <pkg,pkg>] [-ApexRemoveUserCa <hash.0>]` | `-a apex-ca [--apex-action inject\|status\|cleanup] [--apex-scope core\|all] [--apex-force-stop <pkg,pkg>] [--apex-remove-user-ca <hash.0>]` | `-a apex-ca [--apex-action inject\|status\|cleanup] [--apex-scope core\|all] [--apex-force-stop <pkg,pkg>] [--apex-remove-user-ca <hash.0>]` |
| Paksa menu | `-Interactive` | `-i` / `--interactive` | `-i` / `--interactive` |
| Path adb | `-Adb <path>` | `--adb <path>` | `--adb <path>` / `ADB_BURP_ADB` |

> `-ShortLeaf` **tidak perlu** saat disconnect: semua versi otomatis menghapus reverse
> `8080` dan `9090` yang ada.

---

## Troubleshooting & FAQ

| Gejala | Penyebab & Fix |
|---|---|
| HP "no internet" di app, padahal Wi-Fi & ping normal | `http_proxy` aktif tapi `adb reverse` hilang / Burp mati → pilih **`[4] Diagnosa`**, lalu **`[1] Connect → [1] Normal`**; kalau mau lepas Burp, pilih **`[2] Disconnect`** |
| `ERR_CERT_AUTHORITY_INVALID` / `-202` (Android 14+, terutama Samsung) | CA Burp belum ada di APEX Conscrypt / user CA store → **`[8] APEX CA inject`** (tanpa reboot; kalau masih -202 coba scope `all`), lalu force-stop app target |
| `ERR_CERT_VALIDITY_TOO_LONG` / `-213` | Leaf Burp 365 hari ditolak Chromium 159+ → pasang **CA 90 hari**, lalu pakai **`[2] ShortLeaf`** |
| ShortLeaf malah bikin semua HTTPS gagal | Balik ke **`[1] Normal`** (recommended). ShortLeaf auto-restart forwarder lama, tapi tetap lebih rapuh |
| HP Samsung bootloop / stuck boot | Boot script Magisk (`trustusercerts`, Kitsune) jalan tiap boot → **jangan reboot** saat modul itu aktif; matikan dulu, recovery pakai Odin + firmware stock `SM-A055xx` |
| Play Store / download stuck 0% | `adb shell settings put global http_proxy :0`, selesai update lalu connect lagi |
| `adb devices` kosong / `unauthorized` | Cek kabel data, popup *Allow USB debugging*, driver ADB, lalu `adb kill-server; adb start-server` |
| `python` / `cryptography` tidak ketemu saat ShortLeaf | Install Python 3.8+ (centang *Add to PATH*) lalu `python -m pip install cryptography` |
| `PC :8080 MATI` di diagnosa | Burp belum jalan atau listener bukan `127.0.0.1:8080` → nyalakan Burp / sesuaikan `-Port` |
| `PC :9090 MATI` di diagnosa | Forwarder ShortLeaf belum jalan → connect ShortLeaf ulang (auto-start) |
| Mode LAN gagal | Burp masih bind `127.0.0.1` saja → ganti ke **All interfaces** (`*:8080`), cek firewall |

**FAQ singkat:**

- **Apakah HP harus root?** Tidak untuk mode Normal + CA user. Root/Magisk `trustusercerts`
  hanya diperlukan kalau app Android 7+ menolak user CA, atau mau pasang Short CA ke system store.
  Untuk **`-202` di Android 14+**, root (`su` + `nsenter`) diperlukan oleh menu `[8] APEX CA inject`,
  tapi **tanpa mengaktifkan modul `trustusercerts`** dan **tanpa reboot**.
- **Kenapa Normal jadi default, bukan ShortLeaf?** Normal langsung ke Burp (satu lapis TLS,
  HTTP/2 aman). ShortLeaf menambah forwarder + memaksa `http/1.1`, lebih sering bikin
  Google/Play Services "No internet". ShortLeaf hanya obat `-213`.
- **Kenapa harus Disconnect?** Selama `http_proxy` mengarah ke proxy, HP bergantung kabel +
  Burp. Kalau salah satu putus, aplikasi kehilangan internet.
- **Apakah ini bisa dipakai untuk HP orang lain?** Tidak. Hanya perangkat & akun milik sendiri,
  atau dengan izin tertulis (bug bounty sesuai scope / lab).
- **Apakah ini bypass lisensi Burp?** Tidak. Gunakan Burp Community gratis atau Pro berlisensi.

---

## Keamanan & GitHub hygiene

Folder `ca-short/` **hanya lokal** (berisi private key CA & leaf). `.gitignore` sudah
mem-bloknya bersama `proxy_capture.log`, `*.burp`, `*.der`, `*.pem`, `*.key`, `*.crt`, `*.cer`,
dan `__pycache__/`. Siapa pun yang clone repo wajib generate CA miliknya sendiri.

Pencatatan traffic di `short_leaf_proxy.py` **MATI by default** (tidak ada token/cookie yang
ditulis ke disk). Aktifkan hanya untuk debug lokal dengan `--capture <path>` atau
`ADB_BURP_CAPTURE=<path>`, dan **jangan pernah di-commit**.

Cek sebelum push:
```bash
git status --short
git check-ignore -v ca-short/server.key.pkcs8.der
```

---

## Legal

Gunakan **hanya pada perangkat & akun milik sendiri** atau dengan izin tertulis
(bug bounty sesuai scope / lab). Tool ini tidak menyediakan bypass lisensi Burp
maupun circumvention otentikasi pihak ketiga.
