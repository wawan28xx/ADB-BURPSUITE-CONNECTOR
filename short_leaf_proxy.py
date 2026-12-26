#!/usr/bin/env python3
"""
Short-leaf TLS forwarder in front of Burp Suite.

Problem: Burp 2025 generates 365-day per-host leaf certificates. Chromium-based
clients on Android (WebView 159+, Play Services Cronet / Finsky Play Integrity)
reject certs whose leaf validity exceeds 200 days with net::ERR_CERT_VALIDITY_TOO_LONG
(-213), even when the root CA is trusted and short-lived.

This proxy terminates TLS with <=60-day leaves signed by our short-lived CA
(tools/mobile/ca-short/ca.der + server.key.pkcs8.der, installed on the device as
/system/etc/security/cacerts/d6344736.0), then forwards the decrypted HTTP/1.1
request in absolute-form to Burp (127.0.0.1:8080). Burp keeps full HTTP history,
intercept, Repeater, etc.

Flow:
  Android app (http_proxy=127.0.0.1:9090) --TLS(<=60d leaf)--> this proxy
      --plain HTTP absolute-form--> Burp 127.0.0.1:8080 --> origin

Usage:
  python tools/mobile/short_leaf_proxy.py --port 9090 --burp 127.0.0.1:8080
  adb -s <serial> reverse tcp:9090 tcp:9090
  adb -s <serial> shell settings put global http_proxy 127.0.0.1:9090
"""
import argparse
import datetime as dt
import socket
import socketserver
import ssl
import sys
import threading
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

CA_DIR = Path(__file__).parent / "ca-short"
CAPTURE = Path(r"C:\Users\Administrator_DEIT\AppData\Local\Temp\opencode\proxy_capture.log")
CACHE = {}
CACHE_LOCK = threading.Lock()
CAPTURE_LOCK = threading.Lock()


def capture_response(url, raw: bytes, resp: bytes):
    if not any(k in url for k in ("fdfe/integrity", "/1/attest", "oauth2/token")):
        return
    try:
        with CAPTURE_LOCK:
            with CAPTURE.open("ab") as f:
                f.write(f"\n===== {url} =====\n--- REQUEST ---\n".encode())
                f.write(raw[:20000])
                f.write(b"\n--- RESPONSE ---\n")
                f.write(resp[:20000])
                f.write(b"\n")
    except OSError as e:
        print(f"[!] capture: {e}", flush=True)


def load_ca():
    ca = x509.load_der_x509_certificate((CA_DIR / "ca.der").read_bytes())
    key = serialization.load_der_private_key(
        (CA_DIR / "server.key.pkcs8.der").read_bytes(), password=None
    )
    return ca, key


def make_leaf(host: str, ca: x509.Certificate, ca_key, days: int = 60):
    key = ec.generate_private_key(ec.SECP256R1())
    now = dt.datetime.now(dt.timezone.utc)
    subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, host)])
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(ca.subject)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - dt.timedelta(minutes=5))
        .not_valid_after(now + dt.timedelta(days=days))
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True, content_commitment=False, key_encipherment=False,
                data_encipherment=False, key_agreement=False, key_cert_sign=False,
                crl_sign=False, encipher_only=False, decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(
            x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False
        )
        .add_extension(x509.SubjectAlternativeName([x509.DNSName(host)]), critical=False)
        .sign(ca_key, hashes.SHA256())
    )
    cert_pem = cert.public_bytes(serialization.Encoding.PEM)
    ca_pem = ca.public_bytes(serialization.Encoding.PEM)
    key_pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.TraditionalOpenSSL,
        serialization.NoEncryption(),
    )
    certfile = CA_DIR / f"leaf-{host.replace('*', '_')}.pem"
    keyfile = CA_DIR / f"leaf-{host.replace('*', '_')}.key"
    certfile.write_bytes(cert_pem + ca_pem)
    keyfile.write_bytes(key_pem)
    return str(certfile), str(keyfile)


def get_leaf(host, ca, ca_key, days):
    with CACHE_LOCK:
        if host not in CACHE:
            CACHE[host] = make_leaf(host, ca, ca_key, days)
        return CACHE[host]


def recv_headers(sock: socket.socket):
    buf = b""
    while b"\r\n\r\n" not in buf:
        chunk = sock.recv(8192)
        if not chunk:
            return None, None
        buf += chunk
        if len(buf) > 2 * 1024 * 1024:
            return None, None
    head, rest = buf.split(b"\r\n\r\n", 1)
    return head, rest


def body_remaining(head: bytes, rest: bytes):
    headers = {}
    for line in head.split(b"\r\n")[1:]:
        if b":" in line:
            k, v = line.split(b":", 1)
            headers[k.strip().lower()] = v.strip()
    te = headers.get(b"transfer-encoding", b"").lower()
    if b"chunked" in te:
        return "chunked"
    cl = headers.get(b"content-length")
    if cl:
        try:
            return max(0, int(cl) - len(rest))
        except ValueError:
            return 0
    return 0


def read_body(sock: socket.socket, rest: bytes, remaining):
    body = rest
    if remaining == "chunked":
        while b"0\r\n\r\n" not in body:
            chunk = sock.recv(65536)
            if not chunk:
                break
            body += chunk
        return body
    while remaining and remaining > 0:
        chunk = sock.recv(min(65536, remaining))
        if not chunk:
            break
        body += chunk
        remaining -= len(chunk)
    return body


def strip_proxy_headers(head: bytes):
    lines = head.split(b"\r\n")
    out = []
    for line in lines:
        low = line.lower()
        if low.startswith((b"proxy-connection:", b"proxy-authorization:", b"connection:")):
            continue
        out.append(line)
    out.append(b"Connection: close")
    return b"\r\n".join(out)


def forward_to_burp(raw_req: bytes, burp_host: str, burp_port: int, target_host: str = None, target_port: int = 443):
    with socket.create_connection((burp_host, burp_port), timeout=60) as up:
        up.settimeout(60)
        if target_host:
            # Tunnel through Burp's CONNECT listener and present Burp's own MITM leaf
            # upstream. Burp's HTTP/2 upstream fails on plain-relayed requests.
            up.sendall(f"CONNECT {target_host}:{target_port} HTTP/1.1\r\nHost: {target_host}:{target_port}\r\n\r\n".encode())
            head = b""
            while b"\r\n\r\n" not in head:
                chunk = up.recv(4096)
                if not chunk:
                    return b""
                head += chunk
            if b"200" not in head.split(b"\r\n", 1)[0]:
                return b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n"
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            ctx.set_alpn_protocols(["http/1.1"])
            up = ctx.wrap_socket(up, server_hostname=target_host)
        up.sendall(raw_req)
        chunks = []
        while True:
            try:
                d = up.recv(65536)
            except (socket.timeout, ssl.SSLError):
                break
            if not d:
                break
            chunks.append(d)
        return b"".join(chunks)


class ProxyHandler(socketserver.BaseRequestHandler):
    ca = None
    ca_key = None
    days = 60
    burp_host = "127.0.0.1"
    burp_port = 8080

    def handle(self):
        try:
            self.request.settimeout(60)
            head, rest = recv_headers(self.request)
            if head is None:
                return
            first = head.split(b"\r\n", 1)[0]
            parts = first.split(b" ")
            if len(parts) < 3:
                return

            if parts[0] == b"CONNECT":
                target = parts[1].decode("ascii", "replace")
                if ":" in target:
                    host, port_s = target.rsplit(":", 1)
                else:
                    host, port_s = target, "443"
                self.request.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                certfile, keyfile = get_leaf(host, self.ca, self.ca_key, self.days)
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                ctx.load_cert_chain(certfile, keyfile)
                ctx.set_alpn_protocols(["http/1.1"])
                ctx.verify_mode = ssl.CERT_NONE
                with ctx.wrap_socket(self.request, server_side=True) as tls:
                    tls.settimeout(60)
                    h2, r2 = recv_headers(tls)
                    if h2 is None:
                        return
                    rem = body_remaining(h2, r2)
                    if rem:
                        r2 = read_body(tls, r2, rem)
                    lines = h2.split(b"\r\n")
                    p2 = lines[0].split(b" ")
                    if len(p2) < 3:
                        return
                    path = p2[1].decode("ascii", "replace")
                    if path.startswith("/"):
                        url = f"https://{host}:{port_s}{path}"
                        origin_path = path
                    else:
                        url = path
                        origin_path = path.split(host, 1)[-1] or "/"
                    lines[0] = p2[0] + b" " + origin_path.encode("ascii", "replace") + b" " + p2[2]
                    # Burp upstream (HTTP/2) fails on absolute-form ":443" URIs -> use origin-form + Host
                    lines = [l for l in lines if not l.lower().startswith(b"host:")]
                    host_hdr = host if port_s == "443" else f"{host}:{port_s}"
                    lines.append(f"Host: {host_hdr}".encode("ascii", "replace"))
                    raw = strip_proxy_headers(b"\r\n".join(lines)) + b"\r\n\r\n" + r2
                    resp = forward_to_burp(raw, self.burp_host, self.burp_port, host, int(port_s))
                    if resp:
                        tls.sendall(resp)
                    capture_response(url, raw, resp)
                    status = resp.split(b"\r\n", 1)[0].decode("ascii", "replace")[:40] if resp else "-"
                    print(f"[TLS] {p2[0].decode()} {url} -> {status}", flush=True)
            else:
                # plain HTTP proxy request
                rem = body_remaining(head, rest)
                if rem:
                    rest = read_body(self.request, rest, rem)
                url = parts[1].decode("ascii", "replace")
                if not url.startswith("http"):
                    host_h = next((l.split(b":", 1)[1].strip().decode() for l in head.split(b"\r\n")[1:]
                                   if l.lower().startswith(b"host:")), "")
                    url = f"http://{host_h}{url}"
                lines = head.split(b"\r\n")
                lines[0] = parts[0] + b" " + url.encode("ascii", "replace") + b" " + parts[2]
                raw = strip_proxy_headers(b"\r\n".join(lines)) + b"\r\n\r\n" + rest
                resp = forward_to_burp(raw, self.burp_host, self.burp_port)
                if resp:
                    self.request.sendall(resp)
                status = resp.split(b"\r\n", 1)[0].decode("ascii", "replace")[:40] if resp else "-"
                print(f"[HTTP] {parts[0].decode()} {url} -> {status}", flush=True)
        except (ssl.SSLError, ConnectionError, OSError, ValueError) as e:
            print(f"[!] {type(e).__name__}: {e}", flush=True)
        finally:
            try:
                self.request.close()
            except Exception:
                pass


class ThreadingProxy(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=9090)
    ap.add_argument("--burp", default="127.0.0.1:8080")
    ap.add_argument("--days", type=int, default=60, help="Leaf validity (<=90)")
    args = ap.parse_args()
    ca, ca_key = load_ca()
    burp_host, burp_port = args.burp.rsplit(":", 1)
    ProxyHandler.ca = ca
    ProxyHandler.ca_key = ca_key
    ProxyHandler.days = args.days
    ProxyHandler.burp_host = burp_host
    ProxyHandler.burp_port = int(burp_port)
    srv = ThreadingProxy(("127.0.0.1", args.port), ProxyHandler)
    print(f"[+] Short-leaf proxy on 127.0.0.1:{args.port} -> Burp {args.burp}", flush=True)
    print(f"[+] CA: {ca.subject.rfc4514_string()} (expires {ca.not_valid_after_utc.date()})", flush=True)
    print(f"[+] Leaf validity: {args.days} days", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
