#!/usr/bin/env python3
"""
Generate a short-lived custom Root CA for Burp Suite so Android WebView / Cronet
does NOT reject intercepted TLS with net::ERR_CERT_VALIDITY_TOO_LONG (-213).

Chromium (Android System WebView 159, Chrome 149+) enforces max leaf validity:
  - 200 days for certs issued on/after 2026-03-15
  - 100 days for certs issued on/after 2027-03-15
  - 47 days  for certs issued on/after 2029-03-15
Burp 2025 generates 365-day leaf certs => WebView login pages fail while native
OkHttp telemetry (Sentry / Matomo) still succeeds through Burp.

Burp caps generated per-host leaf validity by the imported CA's expiry, so a
90-day CA keeps every leaf <= 90 days (safe under current AND 2027 limits).

Outputs (default: ADB BURP MOBILE/ca-short):
  ca.der                 X.509 DER root CA      -> import to Burp
  server.key.pkcs8.der   PKCS#8 DER private key -> import to Burp
  ca.pem                 PEM root CA            -> reference / manual install
  <subject_hash>.0       Android system CA file -> push to /system/etc/security/cacerts

Usage:
  python gen_burp_short_ca.py
  python gen_burp_short_ca.py --days 90 --out C:\\Burp\\short-ca
  python gen_burp_short_ca.py --install --serial <SERIAL>   # install on rooted Android
"""
import argparse
import datetime as dt
import hashlib
import subprocess
import sys
from pathlib import Path

try:
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import NameOID
except ImportError:
    sys.exit("Butuh: pip install cryptography")


def android_subject_hash(cert: x509.Certificate) -> str:
    """OpenSSL -subject_hash_old / Android cacerts filename (little-endian MD5)."""
    return hashlib.md5(cert.subject.public_bytes()).digest()[:4][::-1].hex()


def generate(cn: str, days: int, out: Path):
    out.mkdir(parents=True, exist_ok=True)
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    now = dt.datetime.now(dt.timezone.utc)
    subject = issuer = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, cn),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "Testing Only"),
    ])
    ski = x509.SubjectKeyIdentifier.from_public_key(key.public_key())
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - dt.timedelta(minutes=5))
        .not_valid_after(now + dt.timedelta(days=days))
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True, content_commitment=False, key_encipherment=False,
                data_encipherment=False, key_agreement=False, key_cert_sign=True,
                crl_sign=True, encipher_only=False, decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(ski, critical=False)
        .add_extension(x509.AuthorityKeyIdentifier.from_issuer_subject_key_identifier(ski), critical=False)
        .sign(key, hashes.SHA256())
    )

    ca_der = out / "ca.der"
    key_der = out / "server.key.pkcs8.der"
    ca_pem = out / "ca.pem"
    sha = android_subject_hash(cert)
    android_file = out / f"{sha}.0"

    ca_der.write_bytes(cert.public_bytes(serialization.Encoding.DER))
    key_der.write_bytes(key.private_bytes(
        serialization.Encoding.DER,
        serialization.PrivateFormat.PKCS8,
        serialization.NoEncryption(),
    ))
    ca_pem.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    android_file.write_bytes(cert.public_bytes(serialization.Encoding.PEM))

    print(f"[+] CA valid : {cert.not_valid_before_utc} -> {cert.not_valid_after_utc} ({days} days)")
    print(f"[+] Android  : {android_file}")
    print(f"[+] Burp cert: {ca_der}")
    print(f"[+] Burp key : {key_der}")
    print("[!] Burp: Proxy > Proxy settings > Import / export CA certificate")
    print("    > Import > 'Certificate and private key in DER format' > pilih ca.der + server.key.pkcs8.der")
    print("    > restart Burp, lalu install " + android_file.name + " ke device & hapus CA lama")
    return android_file, sha


def adb(serial: str, *args: str):
    cmd = ["adb"] + (["-s", serial] if serial else []) + list(args)
    print("[adb]", " ".join(cmd))
    return subprocess.run(cmd, capture_output=True, text=True)


def install(android_file: Path, sha: str, serial: str, remove_old: str):
    tmp = f"/sdcard/Download/{sha}.0"
    r = adb(serial, "push", str(android_file), tmp)
    if r.returncode:
        sys.exit(f"[-] push ke {tmp} gagal: {r.stderr.strip()}")
    # Magisk / root-only paths: push ke /sdcard dulu lalu salin pakai su
    dests = (
        f"/data/misc/user/0/cacerts-added/{sha}.0",
        f"/data/adb/modules/trustusercerts/system/etc/security/cacerts/{sha}.0",
        f"/system/etc/security/cacerts/{sha}.0",
    )
    for dst in dests:
        r = adb(serial, "shell", "su", "-c", f"mkdir -p $(dirname {dst}); cp {tmp} {dst}; chmod 644 {dst}")
        print(f"[+] {dst}: {'OK' if r.returncode == 0 else 'skill (normal kalau system read-only)'}")
    if remove_old:
        for p in (f"/data/misc/user/0/cacerts-added/{remove_old}.0",
                  f"/system/etc/security/cacerts/{remove_old}.0",
                  f"/data/adb/modules/trustusercerts/system/etc/security/cacerts/{remove_old}.0"):
            adb(serial, "shell", "su", "-c", f"rm -f {p}")
        print(f"[+] CA lama {remove_old}.0 dihapus")
    adb(serial, "shell", "su", "-c", f"rm -f {tmp}")
    print("[!] Reboot disarankan supaya Magisk trustusercerts me-mount ulang system CA")
    print("[!] Import ca.der + server.key.pkcs8.der ke Burp, restart Burp, lalu coba login")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=90, help="Masa berlaku CA (default 90 hari)")
    ap.add_argument("--cn", default="Burp Short CA", help="Common Name")
    ap.add_argument("--out", type=Path, default=Path(__file__).parent / "ca-short")
    ap.add_argument("--install", action="store_true", help="Push + pasang ke Android (butuh root)")
    ap.add_argument("--serial", default="", help="Serial adb")
    ap.add_argument("--remove-old", default="", help="Hash CA lama yang mau dihapus (cek: ls /system/etc/security/cacerts/)")
    args = ap.parse_args()

    android_file, sha = generate(args.cn, args.days, args.out)
    if args.install:
        install(android_file, sha, args.serial, args.remove_old)


if __name__ == "__main__":
    main()
