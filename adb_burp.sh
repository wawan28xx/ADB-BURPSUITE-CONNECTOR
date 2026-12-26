#!/usr/bin/env bash
# adb_burp.sh — Interactive ADB <-> Burp connector for Linux / macOS / Git Bash
# Mirror of adb_burp.ps1 / adb_burp.py. Only needs adb + bash (python3 for -ShortLeaf).
# Usage:
#   ./adb_burp.sh
#   ./adb_burp.sh --short-leaf -a connect -s <SERIAL>
#   ./adb_burp.sh -a disconnect -s <SERIAL>
#   ./adb_burp.sh -a status -s <SERIAL>
#   ./adb_burp.sh -a diagnose -s <SERIAL>
#   ./adb_burp.sh -a apex-ca -s <SERIAL>
#   ./adb_burp.sh -a apex-ca --apex-action status -s <SERIAL>
#   ./adb_burp.sh -a apex-ca --apex-action cleanup -s <SERIAL>

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADB="${ADB_BURP_ADB:-$(command -v adb || echo '')}"
ACTION="connect"
SERIAL=""
PORT=8080
SHORT_LEAF=0
LAN=0
LAN_HOST=""
CERT_PATH=""
INTERACTIVE=0
APEX_ACTION="inject"
APEX_SCOPE="core"
APEX_CA=""
APEX_FORCE_STOP=""
APEX_REMOVE_USER_CA=""

C='\033[36m'; G='\033[32m'; Y='\033[33m'; R='\033[31m'; D='\033[90m'; N='\033[0m'
info() { printf "${C}[*]${N} %s\n" "$*"; }
ok()   { printf "${G}[+]${N} %s\n" "$*"; }
warn() { printf "${Y}[!]${N} %s\n" "$*"; }
err()  { printf "${R}[-]${N} %s\n" "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -a|--action)       ACTION="$2"; shift 2 ;;
    -s|--serial)       SERIAL="$2"; shift 2 ;;
    -p|--port)         PORT="$2"; shift 2 ;;
    --short-leaf)      SHORT_LEAF=1; shift ;;
    --lan)             LAN=1; shift ;;
    --lan-host)        LAN_HOST="$2"; shift 2 ;;
    --cert-path)       CERT_PATH="$2"; shift 2 ;;
    --adb)             ADB="$2"; shift 2 ;;
    --apex-action)     APEX_ACTION="$2"; shift 2 ;;
    --apex-scope)      APEX_SCOPE="$2"; shift 2 ;;
    --apex-ca)         APEX_CA="$2"; shift 2 ;;
    --apex-force-stop) APEX_FORCE_STOP="$2"; shift 2 ;;
    --apex-remove-user-ca) APEX_REMOVE_USER_CA="$2"; shift 2 ;;
    -i|--interactive)  INTERACTIVE=1; shift ;;
    -h|--help)         sed -n '2,15p' "$0"; exit 0 ;;
    *)                 err "Argumen tidak dikenal: $1"; exit 1 ;;
  esac
done

if [[ -z "$ADB" || ! -x "$ADB" ]]; then
  err "adb tidak ditemukan. Set ADB_BURP_ADB atau gunakan --adb <path>"
  exit 1
fi

adb_cmd() {
  local quiet="$1"; shift
  local out
  if [[ -n "$SERIAL" ]]; then
    out="$("$ADB" -s "$SERIAL" "$@" 2>/dev/null)"
  else
    out="$("$ADB" "$@" 2>/dev/null)"
  fi
  # Windows adb outputs CRLF -> buang CR supaya perbandingan string & awk aman
  printf '%s' "$out" | tr -d '\r'
}

get_devices() {
  "$ADB" devices 2>/dev/null | tr -d '\r' | awk 'NR>1 && $2=="device" {print $1}'
}

resolve_serial() {
  local allow_prompt="${1:-0}"
  local list; list="$(get_devices)"
  if [[ -n "$SERIAL" ]]; then
    if echo "$list" | grep -qx "$SERIAL"; then return 0; fi
    err "Serial $SERIAL tidak ada di daftar device:"; echo "$list"; return 1
  fi
  local count; count="$(echo "$list" | grep -c . || true)"
  if [[ "$count" -eq 0 ]]; then err "Tidak ada device Android yang ready"; return 1; fi
  if [[ "$count" -eq 1 ]]; then SERIAL="$(echo "$list" | head -n1)"; info "Auto-pilih satu-satunya device: $SERIAL"; return 0; fi
  if [[ "$allow_prompt" -eq 0 ]]; then err "Ada $count device, tentukan -s <serial>:"; echo "$list"; return 1; fi
  echo -e "\n${C}Pilih device (ketik nomor, Enter = 1):${N}"
  local i=1
  while IFS= read -r d; do
    local model; model="$("$ADB" -s "$d" shell getprop ro.product.model 2>/dev/null | tr -d '\r')"
    [[ -n "$model" ]] && printf "  [%d] %s  (%s)\n" "$i" "$d" "$model" || printf "  [%d] %s\n" "$i" "$d"
    i=$((i+1))
  done <<< "$list"
  local n="1"; read -rp "Nomor [1]: " n || true
  [[ -z "$n" ]] && n=1
  if ! [[ "$n" =~ ^[0-9]+$ ]] || (( n < 1 || n > count )); then
    warn "Pilihan '$n' tidak valid, pakai device pertama"; n=1
  fi
  SERIAL="$(echo "$list" | sed -n "${n}p")"
}

show_device() {
  local model ver
  model="$(adb_cmd 1 shell getprop ro.product.model)"
  ver="$(adb_cmd 1 shell getprop ro.build.version.release)"
  info "Device: $SERIAL ($model, Android $ver)"
}

get_proxy() { adb_cmd 1 shell settings get global http_proxy; }
get_reverse() { adb_cmd 1 reverse --list; }
stop_stale_forwarder() {
  if command -v lsof >/dev/null 2>&1; then
    local pid cmd
    for pid in $(lsof -ti TCP:9090 2>/dev/null); do
      cmd="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)"
      [[ "$cmd" == *short_leaf_proxy.py* ]] && { warn "Restart forwarder lama (PID $pid)"; kill -9 "$pid" 2>/dev/null; }
    done
  fi
  sleep 0.5
}
get_short_ca_file() {
  find "$HERE/ca-short" -maxdepth 1 -name '*.0' -print 2>/dev/null |
    grep -E '/[0-9a-f]{8}\.0$' | head -n1 || true
}

get_short_ca_hash() {
  local f; f="$(get_short_ca_file)"
  [[ -n "$f" ]] && basename "$f" .0 || true
}
port_open() {
  if (echo > "/dev/tcp/127.0.0.1/$1") >/dev/null 2>&1; then return 0; fi
  # WSL / Git Bash: localhost-nya beda dengan Windows host -> tanya PowerShell
  if command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -Command "(Get-NetTCPConnection -LocalPort $1 -State Listen -ErrorAction SilentlyContinue) -ne \$null" 2>/dev/null | grep -qi 'true' && return 0
  fi
  return 1
}

get_lan_ip() {
  if [[ -n "$LAN_HOST" ]]; then echo "$LAN_HOST"; return; fi
  if command -v ip >/dev/null 2>&1; then
    ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n1
  elif command -v ipconfig >/dev/null 2>&1; then
    ipconfig | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | grep -v '^127\.' | head -n1
  fi
}

do_connect() {
  local sl="$1" lan="$2" p="$PORT"
  if [[ "$sl" -eq 1 ]]; then
    if [[ ! -f "$HERE/short_leaf_proxy.py" ]]; then err "Forwarder tidak ada: $HERE/short_leaf_proxy.py"; return; fi
    stop_stale_forwarder
    if ! port_open 9090; then
      info "Start short_leaf_proxy.py (127.0.0.1:9090 -> Burp 127.0.0.1:$p)"
      nohup python3 -u "$HERE/short_leaf_proxy.py" --port 9090 --burp "127.0.0.1:$p" --days 60 >/dev/null 2>&1 &
      sleep 2
    fi
    if ! port_open 9090; then err "Forwarder :9090 gagal jalan (cek: pip install cryptography)"; return; fi
    p=9090
    adb_cmd 1 shell settings put global captive_portal_mode 0
    adb_cmd 1 shell settings put global captive_portal_detection_enabled 0
    local ca_hash; ca_hash="$(get_short_ca_hash)"
    if [[ -n "$ca_hash" ]]; then
      warn "Pastikan CA $ca_hash.0 (Burp Short CA) terpasang di /system/etc/security/cacerts/"
    else
      warn "Pastikan CA Burp Short (menu [6]) terpasang di /system/etc/security/cacerts/"
    fi
  fi
  local target
  if [[ "$lan" -eq 1 ]]; then
    local ip; ip="$(get_lan_ip)"
    if [[ -z "$ip" ]]; then err "IP LAN tidak ketemu, gunakan --lan-host <ip>"; return; fi
    warn "Mode LAN: Burp wajib bind ke All interfaces (*:$PORT)"
    target="${ip}:$PORT"
  else
    info "adb reverse tcp:$p tcp:$p (device -> PC Burp 127.0.0.1:$PORT)"
    adb_cmd 0 reverse "tcp:$p" "tcp:$p"
    target="127.0.0.1:$p"
  fi
  adb_cmd 0 shell settings put global http_proxy "$target"
  local check; check="$(get_proxy)"
  if [[ "$check" == "$target" ]]; then ok "Proxy aktif: $check"; else err "Proxy tidak ke-set: $check"; return; fi
  warn "HTTPS butuh CA Burp terpasang (http://burp atau menu [5])"
  info "NEXT: buka Burp > Proxy > Intercept OFF, lalu Proxy > HTTP history untuk lihat request."
  info "      Buka aplikasi target di HP sekarang. Kalau request sudah muncul, lanjut uji di Repeater/Intruder sesuai scope."
  info "SELESAI? Matikan proxy supaya internet HP normal: pilih menu [2], atau ./adb_burp.sh -a disconnect -s $SERIAL"
}

do_disconnect() {
  local p="${1:-8080}" rev removed=()
  adb_cmd 1 shell settings put global http_proxy :0
  rev="$(get_reverse)"
  for rp in "$p" 8080 9090; do
    [[ " ${removed[*]} " == *" $rp "* ]] && continue
    if [[ "$rev" == *"tcp:$rp"* ]]; then
      adb_cmd 1 reverse --remove "tcp:$rp"
      removed+=("$rp")
    fi
  done
  local info="reverse sudah bersih"
  [[ ${#removed[@]} -gt 0 ]] && info="$(printf 'tcp:%s ' "${removed[@]}")dihapus"
  ok "Proxy dimatikan (http_proxy='$(get_proxy)'), $info"
}

do_status() {
  printf "  ${D}http_proxy${N}  : %s\n" "$(get_proxy)"
  printf "  ${D}adb reverse${N} : %s\n" "$(get_reverse | tr '\n' ';')"
  printf "  ${D}device${N}      : %s\n" "$SERIAL"
}

do_diagnose() {
  local proxy rev cas apex_cas user_cas
  proxy="$(get_proxy)"; rev="$(get_reverse | tr '\n' ';')"
  echo -e "\n=== DIAGNOSA ==="
  printf "  ${D}http_proxy${N}  : %s\n" "$proxy"
  printf "  ${D}adb reverse${N} : %s\n" "$rev"
  printf "  ${D}PC :9090${N}    : %s\n" "$(port_open 9090 && echo LISTEN || echo MATI)"
  printf "  ${D}PC :8080${N}    : %s\n" "$(port_open 8080 && echo LISTEN || echo MATI)"
  cas="$(adb_cmd 1 shell su -c 'ls /system/etc/security/cacerts/' || true)"
  apex_cas="$(adb_cmd 1 shell su -c 'ls /apex/com.android.conscrypt/cacerts/' || true)"
  user_cas="$(adb_cmd 1 shell su -c 'ls /data/misc/user/0/cacerts-added/' || true)"
  local ca_hash total
  ca_hash="$(get_short_ca_hash)"
  total="$(echo "$cas" | grep -cxE '[0-9a-f]{8}\.0' || true)"
  if [[ -n "$ca_hash" ]]; then
    local shortca=0
    echo "$cas" | grep -qx "${ca_hash}.0" && shortca=1
    printf "  ${D}system CA${N}   : total=%s  ShortCA=%s (%s.0)\n" "$total" "$shortca" "$ca_hash"
  else
    printf "  ${D}system CA${N}   : total=%s  ShortCA=(generate CA dulu)\n" "$total"
  fi
  if [[ -n "$apex_cas" ]]; then
    local apex_total apex_short user_short=0
    apex_total="$(echo "$apex_cas" | grep -cxE '[0-9a-f]{8}\.0' || true)"
    apex_short=0
    [[ -n "$ca_hash" ]] && echo "$apex_cas" | grep -qx "${ca_hash}.0" && apex_short=1
    [[ -n "$ca_hash" ]] && echo "$user_cas" | grep -qx "${ca_hash}.0" && user_short=1
    printf "  ${D}APEX CA${N}     : total=%s  ShortCA=%s  userCA=%s  (Android 14 / -202)\n" "$apex_total" "$apex_short" "$user_short"
  fi
  printf "  ${D}IP wlan0${N}    : %s\n" "$(adb_cmd 1 shell ip addr show wlan0 | grep -m1 'inet ' | xargs)"

  echo -e "\nKesimpulan cepat:"
  if [[ "$proxy" == ":0" || -z "$proxy" ]]; then
    ok "Proxy device MATI -> internet app seharusnya normal."
  elif [[ "$proxy" == *"127.0.0.1:9090"* && "$rev" != *"tcp:9090"* ]]; then
    err "PENYEBAB: http_proxy aktif tapi adb reverse tcp:9090 HILANG -> app 'no internet'."
    info "Fix: ./adb_burp.sh -a connect -s $SERIAL (Normal), atau --short-leaf kalau butuh -213"
  elif [[ "$proxy" == *"127.0.0.1:9090"* ]] && ! port_open 9090; then
    err "PENYEBAB: forwarder short_leaf_proxy.py (:9090) di PC MATI."
    info "Fix: ./adb_burp.sh -a connect -s $SERIAL (Normal), atau --short-leaf kalau butuh -213"
  elif [[ "$proxy" == *"127.0.0.1:8080"* && "$rev" != *"tcp:8080"* ]]; then
    err "PENYEBAB: http_proxy aktif tapi adb reverse tcp:8080 HILANG -> app 'no internet'."
    info "Fix: ./adb_burp.sh -a connect -s $SERIAL"
  elif [[ "$proxy" == *"127.0.0.1:8080"* ]] && ! port_open 8080; then
    err "PENYEBAB: Burp (:8080) di PC MATI."
    info "Fix: nyalakan Burp, atau ./adb_burp.sh -a disconnect -s $SERIAL"
  elif [[ -n "$ca_hash" && -n "$apex_cas" ]] && (! echo "$apex_cas" | grep -qx "${ca_hash}.0" || ! echo "$user_cas" | grep -qx "${ca_hash}.0"); then
    err "PENYEBAB: CA Burp belum ada di APEX Conscrypt / user CA store -> -202 ERR_CERT_AUTHORITY_INVALID"
    info "Fix: ./adb_burp.sh -a apex-ca -s $SERIAL  (tanpa reboot, Knox-safe)"
  else
    info "Proxy, reverse, dan listener PC kelihatan konsisten."
  fi
  echo
}

do_cert() {
  if [[ -z "$CERT_PATH" ]]; then
    info "Download cert lewat browser device: http://burp (rename .der -> .crt, install CA certificate)"
    return
  fi
  [[ -f "$CERT_PATH" ]] || { err "File cert tidak ada: $CERT_PATH"; return; }
  info "Push cert -> /sdcard/burp-cert.crt"
  adb_cmd 0 push "$CERT_PATH" /sdcard/burp-cert.crt
  adb_cmd 0 shell am start -a android.intent.action.VIEW -t application/x-x509-ca-cert -d file:///sdcard/burp-cert.crt
  ok "Dialog install CA cert dibuka di device"
}

do_short_ca() {
  [[ -f "$HERE/gen_burp_short_ca.py" ]] || { err "Script tidak ada"; return; }
  local days remove
  read -rp "Masa berlaku CA (hari) [90]: " days || true
  days="${days:-90}"
  read -rp "Hapus hash CA lama? (cek: ls /system/etc/security/cacerts/; Enter = tidak): " remove || true
  local cmd=(python3 "$HERE/gen_burp_short_ca.py" --days "$days" --install --serial "$SERIAL")
  [[ -n "$remove" ]] && cmd+=(--remove-old "$remove")
  info "Jalankan: ${cmd[*]}"
  "${cmd[@]}"
  warn "Import ca.der + server.key.pkcs8.der ke Burp, restart Burp, reboot device, lalu connect ulang."
}

do_apex_ca() {
  local op="${1:-$APEX_ACTION}" scope="${2:-$APEX_SCOPE}" ca_arg="${3:-$APEX_CA}" fs="${4:-$APEX_FORCE_STOP}" rm_uc="${5:-$APEX_REMOVE_USER_CA}"
  local script="$HERE/apex_ca_inject.sh" remote='/data/local/tmp/apex_ca_inject.sh'
  [[ -f "$script" ]] || { err "Script tidak ada: $script"; return; }
  adb_cmd 0 push "$script" "$remote" >/dev/null || { err "Gagal push script"; return; }
  adb_cmd 1 shell su -c "chmod 700 $remote" >/dev/null || { err "su -c gagal (butuh root / Magisk)"; return; }

  if [[ "$op" == "status" ]]; then
    adb_cmd 1 shell su -c "sh $remote status"
    return
  fi
  if [[ "$op" == "cleanup" ]]; then
    local extra=""
    if [[ -n "$rm_uc" ]]; then
      [[ "$rm_uc" =~ ^[0-9a-f]{8}\.0$ ]] || { err "Hash user CA harus <8hex>.0"; return; }
      extra=" --remove-user-ca $rm_uc"
    fi
    adb_cmd 1 shell su -c "sh $remote cleanup$extra"
    adb_cmd 1 shell su -c "rm -f $remote" >/dev/null
    return
  fi

  local ca_file="$ca_arg"
  [[ -z "$ca_file" ]] && ca_file="$(get_short_ca_file)"
  [[ -f "$ca_file" ]] || { err "CA <hash>.0 tidak ada. Generate dulu: python3 gen_burp_short_ca.py --days 90"; return; }
  local ca_name; ca_name="$(basename "$ca_file")"
  [[ "$ca_name" =~ ^[0-9a-f]{8}\.0$ ]] || { err "Nama file CA harus <8hex>.0: $ca_name"; return; }
  local remote_ca="/data/local/tmp/$ca_name"
  adb_cmd 0 push "$ca_file" "$remote_ca" >/dev/null || return
  adb_cmd 1 shell su -c "sh $remote inject $remote_ca $scope"
  adb_cmd 1 shell su -c "rm -f $remote_ca" >/dev/null
  local pkg
  for pkg in ${fs//,/ }; do
    [[ "$pkg" =~ ^[A-Za-z0-9_.:-]+$ ]] || continue
    adb_cmd 1 shell am force-stop "$pkg" >/dev/null
    info "am force-stop $pkg"
  done
  warn "TANPA reboot & TANPA boot script. Kalau HP di-reboot penuh, jalankan inject ulang."
  warn "Masih -202? coba --apex-scope all. Berubah ke -213? itu leaf 365 hari -> ShortLeaf."
}

menu() {
  while true; do
    echo -e "\n========================================"
    echo -e "   ${C}ADB <-> BURP  (INTERACTIVE / SH)${N}"
    echo -e "========================================"
    [[ -n "$SERIAL" ]] && printf "  ${D}Device aktif: %s${N}\n" "$SERIAL"
    echo "  [1] Connect   (Normal / ShortLeaf / LAN)"
    echo "  [2] Disconnect"
    echo "  [3] Status"
    echo "  [4] Diagnosa cepat"
    echo "  [5] Install CA cert"
    echo "  [6] Generate / install Burp Short CA (root)"
    echo "  [7] Ganti / pilih device"
    echo "  [8] APEX CA inject (Android 14 / -202 / Knox-safe, tanpa reboot)"
    echo "  [0] Keluar"
    local c="1"; read -rp $'\nPilih menu [1]: ' c || true; c="${c:-1}"
    case "$c" in
      0|q|exit) break ;;
      7)
        local old="$SERIAL"; SERIAL=""; resolve_serial 1 && show_device || SERIAL="$old"
        ;;
      *)
        if [[ -z "$SERIAL" ]]; then resolve_serial 1 || continue; show_device; fi
        case "$c" in
          1)
            echo -e "\n${C}-- Mode connect --${N}"
            echo "  [1] Normal     (recommended: adb reverse -> Burp 127.0.0.1:8080 langsung)"
            echo "  [2] ShortLeaf  (fallback: WebView 159+ / Cronet / -213; lewat forwarder :9090)"
            echo "  [3] LAN        (proxy ke IP PC, Burp bind All interfaces)"
            local m="1"; read -rp "Pilih mode [1=Normal / 2=ShortLeaf / 3=LAN, Enter=1]: " m || true; m="${m:-1}"
            local sl=0 lan=0; [[ "$m" == "2" ]] && sl=1; [[ "$m" == "3" ]] && lan=1
            local p_raw="" p=8080
            read -rp "Port listener Burp di PC (biasanya 8080; Enter=8080): " p_raw || true
            [[ "$p_raw" =~ ^[0-9]+$ ]] && p="$p_raw"
            local old_lan_host="$LAN_HOST"; LAN_HOST=""
            if [[ "$lan" -eq 1 ]]; then read -rp "IP LAN PC (kosongkan = auto-detect): " LAN_HOST || true; fi
            if [[ "$sl" -eq 1 ]]; then
              info "Akan: start forwarder 127.0.0.1:9090 -> Burp 127.0.0.1:$p, lalu adb reverse tcp:9090 tcp:9090, lalu set http_proxy=127.0.0.1:9090"
            elif [[ "$lan" -eq 1 ]]; then
              info "Akan: set http_proxy ke IP LAN PC:$p (Burp wajib bind All interfaces)"
            else
              info "Akan: adb reverse tcp:$p tcp:$p, lalu set http_proxy=127.0.0.1:$p"
            fi
            do_connect "$sl" "$lan"
            LAN_HOST="$old_lan_host"
            ;;
          2)
            info "Mematikan proxy device + menghapus adb reverse (8080 & 9090 kalau ada)..."
            do_disconnect 8080
            ;;
          3) do_status ;;
          4) do_diagnose ;;
          5)
            local cp=""; read -rp "Path .crt/.cer (kosongkan = instruksi): " cp || true
            local old_cp="$CERT_PATH"; CERT_PATH="$cp"; do_cert; CERT_PATH="$old_cp"
            ;;
          6) do_short_ca ;;
          8)
            echo -e "\n${C}-- APEX CA (Android 14 / -202 / Knox-safe, tanpa reboot) --${N}"
            echo "  [1] Inject (core: init + zygote, recommended)"
            echo "  [2] Inject ALL (semua mount namespace)"
            echo "  [3] Status"
            echo "  [4] Cleanup (lepas bind-mount APEX)"
            echo "  [5] Cleanup + hapus user CA"
            local op="1"; read -rp "Pilih [1-5, Enter=1]: " op || true; op="${op:-1}"
            case "$op" in
              1|2)
                local sc="core"; [[ "$op" == "2" ]] && sc="all"
                local fsp=""; read -rp "Force-stop package setelah inject, pisah koma (Enter = tidak): " fsp || true
                do_apex_ca inject "$sc" "" "$fsp" ""
                ;;
              3) do_apex_ca status "" "" "" "" ;;
              4) do_apex_ca cleanup "" "" "" "" ;;
              5)
                local uc=""; read -rp "Hash user CA <8hex>.0 yang mau dihapus (Enter = tidak hapus): " uc || true
                do_apex_ca cleanup "" "" "" "$uc"
                ;;
              *) warn "Pilihan '$op' tidak dikenal" ;;
            esac
            ;;
          *) warn "Menu '$c' tidak dikenal" ;;
        esac
        ;;
    esac
  done
}

if [[ "$INTERACTIVE" -eq 1 || ( $# -eq 0 && -t 0 ) ]]; then
  resolve_serial 1 && show_device && menu
  exit 0
fi

resolve_serial 0 || exit 1
show_device
case "$ACTION" in
  connect)    do_connect "$SHORT_LEAF" "$LAN" ;;
  disconnect) do_disconnect "$PORT" ;;
  status)     do_status ;;
  diagnose)   do_diagnose ;;
  cert)       do_cert ;;
  apex-ca)    do_apex_ca "$APEX_ACTION" "$APEX_SCOPE" "$APEX_CA" "$APEX_FORCE_STOP" "$APEX_REMOVE_USER_CA" ;;
esac
