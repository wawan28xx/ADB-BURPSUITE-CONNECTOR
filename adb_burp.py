#!/usr/bin/env python3
"""
adb_burp.py — Cross-platform (Windows / Linux / macOS) interactive ADB <-> Burp connector.

Mirror of adb_burp.ps1 with the same workflow:
  connect (Normal [recommended] / ShortLeaf [fallback] / LAN), disconnect,
  status, diagnose, cert, short-CA, apex-ca.

Only Python stdlib is required for the connector itself. --short-leaf additionally
uses short_leaf_proxy.py (needs `cryptography`) to serve <=60-day leaf certs.
Action `apex-ca` injects the Burp CA into Android 14 APEX Conscrypt + user CA store
via apex_ca_inject.sh (no reboot, no Magisk boot scripts, Knox-safe) for -202.

Usage:
  python adb_burp.py                         # interactive menu
  python adb_burp.py --short-leaf --action connect --serial <SERIAL>
  python adb_burp.py --action apex-ca --serial <SERIAL>
  python adb_burp.py --action apex-ca --apex-action status --serial <SERIAL>
  python adb_burp.py --action apex-ca --apex-action cleanup --serial <SERIAL>
  python adb_burp.py --action disconnect --serial <SERIAL>
  python adb_burp.py --action status --serial <SERIAL>
  python adb_burp.py --action diagnose --serial <SERIAL>
"""
import argparse
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ISS = "\033[36m"
OK = "\033[32m"
WARN = "\033[33m"
ERR = "\033[31m"
DIM = "\033[90m"
END = "\033[0m"


def info(m): print(f"{ISS}[*]{END} {m}", flush=True)
def ok(m): print(f"{OK}[+]{END} {m}", flush=True)
def warn(m): print(f"{WARN}[!]{END} {m}", flush=True)
def err(m): print(f"{ERR}[-]{END} {m}", flush=True)


def find_adb(override: str = "") -> str:
    if override:
        return override
    found = shutil.which("adb")
    if found:
        return found
    for cand in (r"C:\platform-tools\adb.exe", str(HERE.parent.parent.parent / "platform-tools" / "adb.exe")):
        if Path(cand).is_file():
            return cand
    err("adb.exe tidak ditemukan. Pasang Android Platform Tools atau gunakan --adb <path>")
    sys.exit(1)


def run_adb(adb: str, args: list, serial: str = "", quiet: bool = False):
    cmd = [adb] + (["-s", serial] if serial else []) + list(args)
    try:
        p = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        if not quiet:
            err(f"adb gagal: {' '.join(cmd)} -> {e}")
        return None
    if p.returncode != 0:
        if not quiet:
            err(f"adb gagal: {' '.join(cmd)} -> {(p.stderr or p.stdout).strip()}")
        return None
    return p.stdout.strip()


def get_devices(adb: str):
    raw = run_adb(adb, ["devices"], quiet=True)
    if raw is None:
        return []
    out = []
    for line in raw.splitlines()[1:]:
        m = re.match(r"^(\S+)\s+(device|unauthorized|offline|recovery|sideload)\s*$", line.strip())
        if m and m.group(2) == "device":
            out.append(m.group(1))
    return out


def resolve_serial(adb: str, wanted: str = "", allow_prompt: bool = False):
    devices = get_devices(adb)
    if wanted:
        if wanted not in devices:
            err(f"Serial {wanted} tidak ada di daftar device: {devices}")
            return ""
        return wanted
    if not devices:
        err("Tidak ada device Android yang ready (cek USB debugging / authorize)")
        return ""
    if len(devices) == 1:
        info(f"Auto-pilih satu-satunya device: {devices[0]}")
        return devices[0]
    if not allow_prompt:
        err(f"Ada {len(devices)} device, tentukan --serial: {devices}")
        return ""
    print("\nPilih device (ketik nomor, Enter = 1):", flush=True)
    for i, s in enumerate(devices, 1):
        label = s
        try:
            r = subprocess.run([adb, "-s", s, "shell", "getprop", "ro.product.model"],
                               stdin=subprocess.DEVNULL, capture_output=True, text=True,
                               errors="replace", timeout=5)
            model = (r.stdout or "").strip()
            if model:
                label = f"{s}  ({model})"
        except Exception:
            pass
        print(f"  [{i}] {label}")
    raw = input("Nomor [1]: ").strip() or "1"
    try:
        idx = int(raw)
        if idx < 1 or idx > len(devices):
            raise ValueError
    except ValueError:
        warn(f"Pilihan '{raw}' nggak valid, pakai device pertama")
        idx = 1
    return devices[idx - 1]


def show_device(adb: str, serial: str):
    model = run_adb(adb, ["shell", "getprop", "ro.product.model"], serial, True)
    ver = run_adb(adb, ["shell", "getprop", "ro.build.version.release"], serial, True)
    info(f"Device: {serial} ({model}, Android {ver})")


def port_open(port: int, host: str = "127.0.0.1") -> bool:
    try:
        with socket.create_connection((host, port), timeout=0.3):
            return True
    except OSError:
        return False


def lan_ips():
    ips = []
    try:
        out = subprocess.run(
            ["powershell", "-NoProfile", "-Command",
             "(Get-NetIPAddress -AddressFamily IPv4 | Where-Object {$_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*'}).IPAddress"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10,
        )
        ips = [x.strip() for x in out.stdout.splitlines() if x.strip()]
    except Exception:
        pass
    if not ips and sys.platform != "win32":
        try:
            out = subprocess.run(["hostname", "-I"], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=5)
            ips = [x for x in out.stdout.split() if not x.startswith("127.")]
        except Exception:
            pass
    return ips


def short_ca_file() -> Path:
    """Return the Android CA file generated by gen_burp_short_ca.py (<hash>.0)."""
    files = sorted(f for f in (HERE / "ca-short").glob("*.0") if re.fullmatch(r"[0-9a-f]{8}", f.stem))
    return files[0] if files else None


def short_ca_hash() -> str:
    """Read the Android CA hash generated by gen_burp_short_ca.py (<8hex>.0)."""
    f = short_ca_file()
    return f.stem if f else ""


def get_proxy(adb: str, serial: str) -> str:
    return run_adb(adb, ["shell", "settings", "get", "global", "http_proxy"], serial, True) or ""


def get_reverse(adb: str, serial: str) -> str:
    return run_adb(adb, ["reverse", "--list"], serial, True) or ""


def stop_stale_forwarder():
    """Kill any old short_leaf_proxy.py listening on :9090 so fresh code is used."""
    if sys.platform == "win32":
        ps = (
            "$c=Get-NetTCPConnection -LocalPort 9090 -State Listen -ErrorAction SilentlyContinue; "
            "foreach($x in $c){$p=Get-CimInstance Win32_Process -Filter \"ProcessId=$($x.OwningProcess)\" "
            "-ErrorAction SilentlyContinue; if($p -and $p.CommandLine -like '*short_leaf_proxy.py*')"
            "{Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue; Write-Output $p.ProcessId}}"
        )
        try:
            r = subprocess.run(["powershell", "-NoProfile", "-Command", ps],
                               stdin=subprocess.DEVNULL, capture_output=True, text=True,
                               errors="replace", timeout=10)
            if (r.stdout or "").strip():
                warn(f"Restart forwarder lama (PID {(r.stdout or '').strip().splitlines()[0]})")
        except (OSError, subprocess.SubprocessError):
            pass
    elif shutil.which("lsof"):
        try:
            r = subprocess.run(["lsof", "-ti", "TCP:9090"], stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, errors="replace", timeout=5)
            for pid in (r.stdout or "").strip().splitlines():
                try:
                    cmdline = Path(f"/proc/{pid}/cmdline").read_bytes().decode("utf-8", "replace")
                    if "short_leaf_proxy.py" in cmdline:
                        subprocess.run(["kill", "-9", pid], stdin=subprocess.DEVNULL,
                                       capture_output=True, timeout=5)
                        warn(f"Restart forwarder lama (PID {pid})")
                except (OSError, subprocess.SubprocessError):
                    pass
        except (OSError, subprocess.SubprocessError):
            pass
    time.sleep(0.5)


def connect(adb: str, serial: str, port: int, short_leaf: bool, lan: bool, lan_host: str = ""):
    burp_port = port
    if short_leaf:
        proxy_script = HERE / "short_leaf_proxy.py"
        if not proxy_script.is_file():
            err(f"Forwarder tidak ada: {proxy_script}")
            return
        stop_stale_forwarder()
        if not port_open(9090):
            info("Start short_leaf_proxy.py (127.0.0.1:9090 -> Burp)")
            cmd = [sys.executable, "-u", str(proxy_script), "--port", "9090",
                   "--burp", f"127.0.0.1:{port}", "--days", "60"]
            kw = {}
            if sys.platform == "win32":
                kw["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kw)
            time.sleep(2)
        if not port_open(9090):
            err("Forwarder :9090 gagal jalan (cek: pip install cryptography)")
            return
        port = 9090
        run_adb(adb, ["shell", "settings", "put", "global", "captive_portal_mode", "0"], serial, True)
        run_adb(adb, ["shell", "settings", "put", "global", "captive_portal_detection_enabled", "0"], serial, True)
        ca_hash = short_ca_hash()
        if ca_hash:
            warn(f"Pastikan CA {ca_hash}.0 (Burp Short CA) terpasang di /system/etc/security/cacerts/")
        else:
            warn("Pastikan CA Burp Short (menu [6]) terpasang di /system/etc/security/cacerts/")

    if lan:
        host_ip = lan_host or next(iter(lan_ips()), "")
        if not host_ip:
            err("IP LAN tidak ketemu, gunakan --lan-host <ip>")
            return
        warn(f"Mode LAN: Burp wajib bind ke All interfaces (*:{burp_port})")
        target = f"{host_ip}:{burp_port}"
    else:
        info(f"adb reverse tcp:{port} tcp:{port} (device -> PC Burp 127.0.0.1:{burp_port})")
        run_adb(adb, ["reverse", f"tcp:{port}", f"tcp:{port}"], serial)
        target = f"127.0.0.1:{port}"

    run_adb(adb, ["shell", "settings", "put", "global", "http_proxy", target], serial)
    check = get_proxy(adb, serial)
    if check == target:
        ok(f"Proxy aktif: {check}")
    else:
        err(f"Proxy tidak ke-set. Hasil: {check}")
        return
    warn("HTTPS butuh CA Burp terpasang (http://burp atau menu [5])")
    info("NEXT: buka Burp > Proxy > Intercept OFF, lalu Proxy > HTTP history untuk lihat request.")
    info("      Buka aplikasi target di HP sekarang. Kalau request sudah muncul, lanjut uji di Repeater/Intruder sesuai scope.")
    info(f"SELESAI? Matikan proxy supaya internet HP normal: pilih menu [2], atau python adb_burp.py -a disconnect -s {serial}")


def disconnect(adb: str, serial: str, port: int = 8080):
    run_adb(adb, ["shell", "settings", "put", "global", "http_proxy", ":0"], serial, True)
    rev = get_reverse(adb, serial)
    removed = []
    for rp in (port, 8080, 9090):
        if rp in removed:
            continue
        if rev and f"tcp:{rp}" in rev:
            run_adb(adb, ["reverse", "--remove", f"tcp:{rp}"], serial, True)
            removed.append(rp)
    rev_info = ", ".join(f"tcp:{rp}" for rp in removed) + " dihapus" if removed else "reverse sudah bersih"
    ok(f"Proxy dimatikan (http_proxy='{get_proxy(adb, serial)}'), {rev_info}")


def status(adb: str, serial: str):
    print(f"  http_proxy  : {get_proxy(adb, serial)}")
    rev = get_reverse(adb, serial) or "-"
    print(f"  adb reverse : {rev.replace(chr(10), '; ')}")
    print(f"  device      : {serial}")


def diagnose(adb: str, serial: str):
    print("\n=== DIAGNOSA ===")
    proxy = get_proxy(adb, serial)
    rev = get_reverse(adb, serial) or "-"
    print(f"  http_proxy  : {proxy}")
    print(f"  adb reverse : {rev.replace(chr(10), '; ')}")
    print(f"  PC :9090    : {'LISTEN' if port_open(9090) else 'MATI'}")
    print(f"  PC :8080    : {'LISTEN' if port_open(8080) else 'MATI'}")
    cas = run_adb(adb, ["shell", "su", "-c", "ls /system/etc/security/cacerts/"], serial, True) or ""
    apex_cas = run_adb(adb, ["shell", "su", "-c", "ls /apex/com.android.conscrypt/cacerts/"], serial, True) or ""
    user_cas = run_adb(adb, ["shell", "su", "-c", "ls /data/misc/user/0/cacerts-added/"], serial, True) or ""
    ca_hash = short_ca_hash()
    hashes = [l.strip() for l in cas.splitlines() if re.fullmatch(r"[0-9a-f]{8}\.0", l.strip())]
    has_short = bool(ca_hash) and f"{ca_hash}.0" in hashes
    label = f"ShortCA={has_short} ({ca_hash}.0)" if ca_hash else "ShortCA=(generate CA dulu)"
    print(f"  system CA   : total={len(hashes)}  {label}")
    if apex_cas:
        apex_hashes = [l.strip() for l in apex_cas.splitlines() if re.fullmatch(r"[0-9a-f]{8}\.0", l.strip())]
        apex_short = bool(ca_hash) and f"{ca_hash}.0" in apex_hashes
        user_short = bool(ca_hash) and f"{ca_hash}.0" in user_cas.splitlines()
        print(f"  APEX CA     : total={len(apex_hashes)}  ShortCA={apex_short}  userCA={user_short}  (Android 14 / -202)")
    ip = run_adb(adb, ["shell", "ip", "addr", "show", "wlan0"], serial, True) or ""
    ip_line = next((l.strip() for l in ip.splitlines() if "inet " in l), "-")
    print(f"  IP wlan0    : {ip_line}")

    print("\nKesimpulan cepat:")
    if proxy in (":0", ""):
        ok("Proxy device MATI -> internet app seharusnya normal (tanpa Burp).")
    elif "127.0.0.1:9090" in proxy and "tcp:9090" not in rev:
        err("PENYEBAB: http_proxy aktif tapi adb reverse tcp:9090 HILANG -> app 'no internet'.")
        info(f"Fix: python adb_burp.py -a connect -s {serial} (Normal), atau --short-leaf kalau butuh -213")
    elif "127.0.0.1:9090" in proxy and not port_open(9090):
        err("PENYEBAB: forwarder short_leaf_proxy.py (:9090) di PC MATI.")
        info(f"Fix: python adb_burp.py -a connect -s {serial} (Normal), atau --short-leaf kalau butuh -213")
    elif "127.0.0.1:8080" in proxy and "tcp:8080" not in rev:
        err("PENYEBAB: http_proxy aktif tapi adb reverse tcp:8080 HILANG -> app 'no internet'.")
        info(f"Fix: python adb_burp.py -a connect -s {serial}")
    elif "127.0.0.1:8080" in proxy and not port_open(8080):
        err("PENYEBAB: Burp (:8080) di PC MATI.")
        info(f"Fix: nyalakan Burp, atau python adb_burp.py -a disconnect -s {serial}")
    elif ca_hash and apex_cas and (f"{ca_hash}.0" not in apex_cas.splitlines() or f"{ca_hash}.0" not in user_cas.splitlines()):
        err("PENYEBAB: CA Burp belum ada di APEX Conscrypt / user CA store -> -202 ERR_CERT_AUTHORITY_INVALID")
        info(f"Fix: python adb_burp.py -a apex-ca -s {serial}  (tanpa reboot, Knox-safe)")
    else:
        info("Proxy, reverse, dan listener PC kelihatan konsisten.")
    print()


def install_cert(adb: str, serial: str, cert_path: str):
    if not cert_path:
        info("Download cert lewat browser device: http://burp (rename .der -> .crt, install sebagai CA certificate)")
        return
    if not Path(cert_path).is_file():
        err(f"File cert tidak ada: {cert_path}")
        return
    info("Push cert -> /sdcard/burp-cert.crt")
    run_adb(adb, ["push", cert_path, "/sdcard/burp-cert.crt"], serial)
    run_adb(adb, ["shell", "am", "start", "-a", "android.intent.action.VIEW",
                  "-t", "application/x-x509-ca-cert", "-d", "file:///sdcard/burp-cert.crt"], serial)
    ok("Dialog install CA cert dibuka di device (pilih CA certificate, butuh PIN)")


def short_ca(serial: str, adb: str):
    script = HERE / "gen_burp_short_ca.py"
    if not script.is_file():
        err(f"Script tidak ada: {script}")
        return
    days = input("Masa berlaku CA (hari) [90]: ").strip() or "90"
    remove = input("Hapus hash CA lama? (cek: ls /system/etc/security/cacerts/; Enter = tidak): ").strip()
    cmd = [sys.executable, str(script), "--days", days, "--install", "--serial", serial]
    if remove:
        cmd += ["--remove-old", remove]
    info("Jalankan: " + " ".join(cmd))
    subprocess.run(cmd, stdin=subprocess.DEVNULL)
    warn("Import ca.der + server.key.pkcs8.der ke Burp, restart Burp, reboot device, lalu connect ulang.")


def apex_ca(adb: str, serial: str, op: str = "inject", scope: str = "core",
            ca_path: str = "", force_stop: str = "", remove_user_ca: str = ""):
    script = HERE / "apex_ca_inject.sh"
    if not script.is_file():
        err(f"Script tidak ada: {script}")
        return
    remote = "/data/local/tmp/apex_ca_inject.sh"
    if run_adb(adb, ["push", str(script), remote], serial) is None:
        return
    if run_adb(adb, ["shell", "su", "-c", f"chmod 700 {remote}"], serial) is None:
        err("su -c gagal (butuh root / Magisk)")
        return

    if op == "status":
        out = run_adb(adb, ["shell", "su", "-c", f"sh {remote} status"], serial)
        if out:
            print(out)
        return
    if op == "cleanup":
        extra = ""
        if remove_user_ca:
            if not re.fullmatch(r"[0-9a-f]{8}\.0", remove_user_ca):
                err("Hash user CA harus <8hex>.0")
                return
            extra = f" --remove-user-ca {remove_user_ca}"
        out = run_adb(adb, ["shell", "su", "-c", f"sh {remote} cleanup{extra}"], serial)
        if out:
            print(out)
        run_adb(adb, ["shell", "su", "-c", f"rm -f {remote}"], serial, True)
        return

    # inject
    ca = Path(ca_path) if ca_path else short_ca_file()
    if not ca or not ca.is_file():
        err("CA <hash>.0 tidak ada. Generate dulu: python gen_burp_short_ca.py --days 90")
        return
    if not re.fullmatch(r"[0-9a-f]{8}\.0", ca.name):
        err(f"Nama file CA harus <8hex>.0: {ca.name}")
        return
    remote_ca = f"/data/local/tmp/{ca.name}"
    if run_adb(adb, ["push", str(ca), remote_ca], serial) is None:
        return
    out = run_adb(adb, ["shell", "su", "-c", f"sh {remote} inject {remote_ca} {scope}"], serial)
    run_adb(adb, ["shell", "su", "-c", f"rm -f {remote_ca}"], serial, True)
    if out:
        print(out)
    for pkg in [x.strip() for x in force_stop.split(",") if x.strip()]:
        if re.fullmatch(r"[A-Za-z0-9_.:-]+", pkg):
            run_adb(adb, ["shell", "am", "force-stop", pkg], serial, True)
            info(f"am force-stop {pkg}")
    warn("TANPA reboot & TANPA boot script. Kalau HP di-reboot penuh, jalankan inject ulang.")
    warn("Masih -202? coba --apex-scope all. Berubah ke -213? itu leaf 365 hari -> ShortLeaf.")


def interactive(adb: str, serial: str):
    while True:
        print("\n" + "=" * 40)
        print("   ADB <-> BURP  (INTERACTIVE / PYTHON)")
        print("=" * 40)
        if serial:
            print(f"{DIM}  Device aktif: {serial}{END}")
        print("  [1] Connect   (Normal / ShortLeaf / LAN)")
        print("  [2] Disconnect")
        print("  [3] Status")
        print("  [4] Diagnosa cepat")
        print("  [5] Install CA cert")
        print("  [6] Generate / install Burp Short CA (root)")
        print("  [7] Ganti / pilih device")
        print("  [8] APEX CA inject (Android 14 / -202 / Knox-safe, tanpa reboot)")
        print("  [0] Keluar")
        c = input("\nPilih menu [1]: ").strip() or "1"
        if c in ("0", "q", "exit"):
            break
        if c != "7" and not serial:
            serial = resolve_serial(adb, allow_prompt=True)
            if not serial:
                continue
            show_device(adb, serial)

        if c == "1":
            print(f"\n{ISS}-- Mode connect --{END}")
            print("  [1] Normal     (recommended: adb reverse -> Burp 127.0.0.1:8080 langsung)")
            print("  [2] ShortLeaf  (fallback: WebView 159+ / Cronet / -213; lewat forwarder :9090)")
            print("  [3] LAN        (proxy ke IP PC, Burp bind All interfaces)")
            m = input("Pilih mode [1=Normal / 2=ShortLeaf / 3=LAN, Enter=1]: ").strip() or "1"
            sl = m == "2"
            lan = m == "3"
            p_raw = input("Port listener Burp di PC (biasanya 8080; Enter=8080): ").strip()
            try:
                p = int(p_raw) if p_raw else 8080
            except ValueError:
                warn("Port tidak valid, pakai 8080")
                p = 8080
            host_override = input("IP LAN PC (kosongkan = auto-detect): ").strip() if lan else ""
            if sl:
                info(f"Akan: start forwarder 127.0.0.1:9090 -> Burp 127.0.0.1:{p}, lalu adb reverse tcp:9090 tcp:9090, lalu set http_proxy=127.0.0.1:9090")
            elif lan:
                info(f"Akan: set http_proxy ke IP LAN PC:{p} (Burp wajib bind All interfaces)")
            else:
                info(f"Akan: adb reverse tcp:{p} tcp:{p}, lalu set http_proxy=127.0.0.1:{p}")
            connect(adb, serial, p, sl, lan, host_override)
        elif c == "2":
            info("Mematikan proxy device + menghapus adb reverse (8080 & 9090 kalau ada)...")
            disconnect(adb, serial)
        elif c == "3":
            status(adb, serial)
        elif c == "4":
            diagnose(adb, serial)
        elif c == "5":
            install_cert(adb, serial, input("Path .crt/.cer (kosongkan = instruksi): ").strip())
        elif c == "6":
            short_ca(serial, adb)
        elif c == "7":
            new = resolve_serial(adb, allow_prompt=True)
            if new:
                serial = new
                show_device(adb, serial)
        elif c == "8":
            print(f"\n{ISS}-- APEX CA (Android 14 / -202 / Knox-safe, tanpa reboot) --{END}")
            print("  [1] Inject (core: init + zygote, recommended)")
            print("  [2] Inject ALL (semua mount namespace)")
            print("  [3] Status")
            print("  [4] Cleanup (lepas bind-mount APEX)")
            print("  [5] Cleanup + hapus user CA")
            op = input("Pilih [1-5, Enter=1]: ").strip() or "1"
            if op == "1":
                fs = input("Force-stop package setelah inject, pisah koma (Enter = tidak): ").strip()
                apex_ca(adb, serial, "inject", "core", force_stop=fs)
            elif op == "2":
                fs = input("Force-stop package setelah inject, pisah koma (Enter = tidak): ").strip()
                apex_ca(adb, serial, "inject", "all", force_stop=fs)
            elif op == "3":
                apex_ca(adb, serial, "status")
            elif op == "4":
                apex_ca(adb, serial, "cleanup")
            elif op == "5":
                h = input("Hash user CA <8hex>.0 yang mau dihapus (Enter = tidak hapus): ").strip()
                apex_ca(adb, serial, "cleanup", remove_user_ca=h)
            else:
                warn(f"Pilihan '{op}' tidak dikenal")
        else:
            warn(f"Menu '{c}' tidak dikenal")


def main():
    ap = argparse.ArgumentParser(description="Interactive ADB <-> Burp connector (cross-platform)")
    ap.add_argument("-a", "--action", choices=["connect", "disconnect", "status", "diagnose", "cert", "apex-ca"], default="connect")
    ap.add_argument("-i", "--interactive", action="store_true", help="Paksa menu interaktif")
    ap.add_argument("-s", "--serial", default="", help="Serial adb")
    ap.add_argument("-p", "--port", type=int, default=8080, help="Port Burp listener")
    ap.add_argument("--short-leaf", action="store_true", help="Aktifkan short-leaf TLS forwarder")
    ap.add_argument("--lan", action="store_true", help="Proxy ke IP LAN PC")
    ap.add_argument("--lan-host", default="", help="Override IP LAN")
    ap.add_argument("--cert-path", default="", help="File .crt/.cer untuk -a cert")
    ap.add_argument("--adb", default="", help="Path adb.exe")
    ap.add_argument("--apex-action", choices=["inject", "status", "cleanup"], default="inject", help="Aksi -a apex-ca")
    ap.add_argument("--apex-scope", choices=["core", "all"], default="core", help="core = init+zygote, all = semua namespace")
    ap.add_argument("--apex-ca", default="", help="File <8hex>.0 untuk -a apex-ca (default: ca-short/<hash>.0)")
    ap.add_argument("--apex-force-stop", default="", help="Package di-force-stop setelah inject, pisah koma")
    ap.add_argument("--apex-remove-user-ca", default="", help="Hash <8hex>.0 yang dihapus saat cleanup")
    args = ap.parse_args()

    adb = find_adb(args.adb)
    auto_interactive = len(sys.argv) == 1 and sys.stdin.isatty()
    if args.interactive or auto_interactive:
        serial = resolve_serial(adb, args.serial, allow_prompt=True)
        if serial:
            show_device(adb, serial)
            try:
                interactive(adb, serial)
            except EOFError:
                print()
        return

    serial = resolve_serial(adb, args.serial)
    if not serial:
        sys.exit(1)
    show_device(adb, serial)
    if args.action == "connect":
        connect(adb, serial, args.port, args.short_leaf, args.lan, args.lan_host)
    elif args.action == "disconnect":
        disconnect(adb, serial, args.port)
    elif args.action == "status":
        status(adb, serial)
    elif args.action == "diagnose":
        diagnose(adb, serial)
    elif args.action == "cert":
        install_cert(adb, serial, args.cert_path)
    elif args.action == "apex-ca":
        apex_ca(adb, serial, args.apex_action, args.apex_scope,
                args.apex_ca, args.apex_force_stop, args.apex_remove_user_ca)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
