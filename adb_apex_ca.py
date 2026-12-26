#!/usr/bin/env python3
"""
adb_apex_ca.py — PC wrapper untuk apex_ca_inject.sh (Android 14+ APEX Conscrypt CA).

Menangani -202 ERR_CERT_AUTHORITY_INVALID pada device Android 14 (khususnya Samsung
Knox / Magisk Kitsune) TANPA reboot, TANPA boot script Magisk, TANPA menyentuh
/system atau /apex image:
  * bind-mount tmpfs berisi salinan CA APEX asli + CA Burp ke namespace init/zygote
  * salin CA yang sama ke user CA store (dibutuhkan Chrome 115+)

Stdlib Python saja (tidak butuh `cryptography`).

Usage:
  python adb_apex_ca.py -s <SERIAL> status
  python adb_apex_ca.py -s <SERIAL> inject                 # auto pilih ca-short/<hash>.0
  python adb_apex_ca.py -s <SERIAL> inject --ca <file|hash> --scope core
  python adb_apex_ca.py -s <SERIAL> cleanup
  python adb_apex_ca.py -s <SERIAL> inject --force-stop com.pinterest,com.android.chrome
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REMOTE_SCRIPT = "/data/local/tmp/apex_ca_inject.sh"
REMOTE_CA = "/data/local/tmp/burp-apex-ca.0"
HASH_RE = re.compile(r"^[0-9a-f]{8}\.0$")

C = "\033[36m"; G = "\033[32m"; Y = "\033[33m"; R = "\033[31m"; E = "\033[0m"


def info(m): print(f"{C}[*]{E} {m}", flush=True)
def ok(m): print(f"{G}[+]{E} {m}", flush=True)
def warn(m): print(f"{Y}[!]{E} {m}", flush=True)
def err(m): print(f"{R}[-]{E} {m}", flush=True)


def find_adb(override: str = "") -> str:
    if override:
        return override
    found = shutil.which("adb")
    if found:
        return found
    for cand in (r"C:\platform-tools\adb.exe", str(HERE.parent.parent.parent / "platform-tools" / "adb.exe")):
        if Path(cand).is_file():
            return cand
    err("adb tidak ditemukan. Pasang Android Platform Tools atau gunakan --adb <path>")
    sys.exit(1)


def adb(adb_bin: str, serial: str, args: list, quiet: bool = False):
    cmd = [adb_bin] + (["-s", serial] if serial else []) + list(args)
    try:
        p = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True,
                           text=True, errors="replace", timeout=60)
    except (OSError, subprocess.TimeoutExpired) as e:
        if not quiet:
            err(f"adb gagal: {' '.join(cmd)} -> {e}")
        return None
    if p.returncode != 0:
        if not quiet:
            err(f"adb gagal: {' '.join(cmd)} -> {(p.stderr or p.stdout).strip()}")
        return None
    return (p.stdout or "").strip()


def resolve_serial(adb_bin: str, wanted: str = "") -> str:
    raw = adb(adb_bin, "", ["devices"], quiet=True) or ""
    devices = []
    for line in raw.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[1] == "device":
            devices.append(parts[0])
    if wanted:
        if wanted not in devices:
            err(f"Serial {wanted} tidak ada di daftar device: {devices}")
            sys.exit(1)
        return wanted
    if not devices:
        err("Tidak ada device Android yang ready (cek USB debugging / authorize)")
        sys.exit(1)
    if len(devices) > 1:
        err(f"Ada {len(devices)} device, tentukan -s <serial>: {devices}")
        sys.exit(1)
    info(f"Auto-pilih device: {devices[0]}")
    return devices[0]


def pick_ca(ca_arg: str) -> Path:
    if ca_arg:
        p = Path(ca_arg)
        if HASH_RE.match(ca_arg) or re.match(r"^[0-9a-f]{8}\.0$", Path(ca_arg).name):
            cand = HERE / "ca-short" / Path(ca_arg).name
            p = cand if cand.is_file() else (HERE / ca_arg)
    else:
        files = sorted((HERE / "ca-short").glob("*.0"))
        if not files:
            err("ca-short/<hash>.0 tidak ada. Generate dulu: python gen_burp_short_ca.py --days 90")
            sys.exit(1)
        p = files[0]
    if not p.is_file():
        err(f"File CA tidak ada: {p}")
        sys.exit(1)
    if not HASH_RE.match(p.name):
        err(f"Nama file CA harus <8hex>.0 (Android subject hash): {p.name}")
        sys.exit(1)
    if not p.read_bytes().lstrip().startswith(b"-----BEGIN CERTIFICATE-----"):
        err(f"File bukan PEM certificate: {p}")
        sys.exit(1)
    return p


def push_script(adb_bin: str, serial: str):
    local = HERE / "apex_ca_inject.sh"
    if not local.is_file():
        err(f"Script on-device tidak ada: {local}")
        sys.exit(1)
    if adb(adb_bin, serial, ["push", str(local), REMOTE_SCRIPT]) is None:
        sys.exit(1)
    if adb(adb_bin, serial, ["shell", "su", "-c", f"chmod 700 {REMOTE_SCRIPT}"]) is None:
        err("su -c gagal (butuh root / Magisk yang memberi akses su)")
        sys.exit(1)


def main():
    ap = argparse.ArgumentParser(description="APEX Conscrypt CA inject (Android 14 / Knox-safe, no reboot)")
    ap.add_argument("command", nargs="?", choices=["inject", "status", "cleanup"], default="inject")
    ap.add_argument("-s", "--serial", default="", help="Serial adb")
    ap.add_argument("--adb", default="", help="Path adb")
    ap.add_argument("--ca", default="", help="File <hash>.0 atau hash dari ca-short/ (default: auto)")
    ap.add_argument("--scope", choices=["core", "all"], default="core",
                    help="core = init + zygote/zygote64 (default); all = semua mount namespace")
    ap.add_argument("--force-stop", default="", help="Comma-separated package yang di-force-stop setelah inject")
    ap.add_argument("--remove-user-ca", default="", help="Saat cleanup: hapus juga <hash>.0 dari user CA store")
    args = ap.parse_args()

    adb_bin = find_adb(args.adb)
    serial = resolve_serial(adb_bin, args.serial)
    model = adb(adb_bin, serial, ["shell", "getprop", "ro.product.model"], True) or ""
    ver = adb(adb_bin, serial, ["shell", "getprop", "ro.build.version.release"], True) or ""
    info(f"Device: {serial} ({model}, Android {ver})")

    push_script(adb_bin, serial)

    if args.command == "status":
        out = adb(adb_bin, serial, ["shell", "su", "-c", f"sh {REMOTE_SCRIPT} status"])
        if out is not None:
            print(out)
        return

    if args.command == "cleanup":
        extra = ""
        if args.remove_user_ca:
            if not HASH_RE.match(args.remove_user_ca):
                err("--remove-user-ca harus <8hex>.0")
                sys.exit(1)
            extra = f" --remove-user-ca {args.remove_user_ca}"
        out = adb(adb_bin, serial, ["shell", "su", "-c", f"sh {REMOTE_SCRIPT} cleanup{extra}"])
        if out is not None:
            print(out)
        adb(adb_bin, serial, ["shell", "su", "-c", f"rm -f {REMOTE_SCRIPT} {REMOTE_CA}"], True)
        return

    # inject — nama remote file wajib <8hex>.0 (validasi di apex_ca_inject.sh)
    ca = pick_ca(args.ca)
    remote_ca = f"/data/local/tmp/{ca.name}"
    if adb(adb_bin, serial, ["push", str(ca), remote_ca]) is None:
        sys.exit(1)
    out = adb(adb_bin, serial, ["shell", "su", "-c",
               f"sh {REMOTE_SCRIPT} inject {remote_ca} {args.scope}"])
    adb(adb_bin, serial, ["shell", "su", "-c", f"rm -f {remote_ca}"], True)
    if out is None:
        sys.exit(1)
    print(out)

    for pkg in [x.strip() for x in args.force_stop.split(",") if x.strip()]:
        if not re.match(r"^[A-Za-z0-9_.:-]+$", pkg):
            warn(f"Package tidak valid, dilewati: {pkg}")
            continue
        adb(adb_bin, serial, ["shell", "am", "force-stop", pkg], True)
        info(f"am force-stop {pkg}")

    warn('TIDAK ada reboot & TIDAK ada boot script. Kalau nanti HP di-reboot penuh, jalankan ulang inject ini.')
    warn('Kalau masih -202: coba --scope all. Kalau berubah ke -213: itu leaf 365 hari -> ShortLeaf ([1] -> [2]).')


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
