# ADB-BURPSUITE-CONNECTOR

[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-blue)](#versi-connector)
[![Python](https://img.shields.io/badge/python-3.8%2B-yellow)](#persyaratan)
[![License](https://img.shields.io/badge/use-authorized%20testing%20only-red)](#legal)

Hubungkan **Android via USB/ADB** ke **Burp Suite** dengan sekali jalan — mode **interaktif**
atau CLI, plus **short-leaf TLS forwarder** untuk mengatasi
`net::ERR_CERT_VALIDITY_TOO_LONG (-213)` pada Android WebView 159+ / Cronet / Play Integrity.

> 📖 **Dokumentasi lengkap:** [ADB_BURP_README.md](ADB_BURP_README.md)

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

Semua versi **berbagi fitur & perilaku yang sama** — pilih sesuai environment lu:

| File | Platform | Cara jalan | Keterangan |
|---|---|---|---|
| `adb_burp.ps1` | Windows | `.\adb_burp.ps1` | **Versi utama**, paling lengkap, PowerShell 5.1+ |
| `adb_burp.bat` | Windows CMD | `adb_burp.bat` | Wrapper CMD, bebas `ExecutionPolicy`, bisa double-click; meneruskan argumen ke `.ps1` |
| `adb_burp.py` | Windows / Linux / macOS | `python adb_burp.py` | Native Python, stdlib saja, cocok untuk CI / cross-platform |
| `adb_burp.sh` | Linux / macOS / Git Bash | `./adb_burp.sh` | Native Bash, ringan, butuh `adb` + `python3` untuk ShortLeaf |

Pendukung:
- `short_leaf_proxy.py` — forwarder TLS `:9090 → Burp :8080` (butuh `pip install cryptography`)
- `gen_burp_short_ca.py` — generator Root CA 90 hari + installer CA Android (root)

---

## Quick start

### Windows (PowerShell)
```powershell
.\adb_burp.ps1                 # menu interaktif
.\adb_burp.ps1 -ShortLeaf -Action connect -Serial <SERIAL>
.\adb_burp.ps1 -ShortLeaf -Action disconnect -Serial <SERIAL>
```

### Windows (CMD)
```cmd
adb_burp.bat
adb_burp.bat -ShortLeaf -Action connect
```

### Python (semua OS)
```bash
python adb_burp.py
python adb_burp.py --short-leaf -a connect -s <SERIAL>
python adb_burp.py --short-leaf -a disconnect -s <SERIAL>
```

### Linux / macOS / Git Bash
```bash
chmod +x adb_burp.sh
./adb_burp.sh
./adb_burp.sh --short-leaf -a connect -s <SERIAL>
./adb_burp.sh --short-leaf -a disconnect -s <SERIAL>
```

Menu interaktifnya:

```
  [1] Connect   (ShortLeaf / Normal / LAN)
  [2] Disconnect
  [3] Status
  [4] Diagnosa cepat
  [5] Install CA cert
  [6] Generate / install Burp Short CA (root)
  [7] Ganti / pilih device
  [0] Keluar
```

---

## Arsitektur (ShortLeaf)

```
Android app --TLS (leaf <=60d, CA 90d)--> 127.0.0.1:9090 (adb reverse / USB)
                                                  |
                                       short_leaf_proxy.py
                                                  |
                                                  v
                                     Burp 127.0.0.1:8080 --> Internet
```

Mode **Normal** langsung `adb reverse tcp:8080 tcp:8080 → Burp 8080`.
Mode **LAN** menyetel proxy ke IP PC (Burp wajib bind `*:8080`).

---

## Persyaratan

- Android dengan **USB debugging** & `adb` di PATH
- **Burp Suite** listening `127.0.0.1:8080` (port bisa diubah)
- Untuk `-ShortLeaf`: **Python 3.8+** + `pip install cryptography`
- Untuk CA sistem agar app non-`networkSecurityConfig` trust Burp: **root / Magisk trustusercerts**

---

## Setup Short CA (sekali saja)

```bash
python gen_burp_short_ca.py --days 90
# import ca.der + server.key.pkcs8.der ke Burp (Proxy > Proxy settings > Import CA),
# restart Burp, lalu pasang <hash>.0 ke /system/etc/security/cacerts/ (chmod 644) & reboot
python gen_burp_short_ca.py --days 90 --install --serial <SERIAL>
```

Detail langkah demi langkah ada di [ADB_BURP_README.md](ADB_BURP_README.md#setup-pertama-kali-burp-short-ca).

---

## ⚠️ Jangan upload private key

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
