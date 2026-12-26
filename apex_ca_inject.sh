#!/system/bin/sh
# apex_ca_inject.sh — Inject Burp CA ke APEX Conscrypt + user CA store (Android 14+)
# WITHOUT reboot, WITHOUT Magisk boot scripts, WITHOUT touching /system or /apex images.
#
# Kenapa ini ada:
#   -202 ERR_CERT_AUTHORITY_INVALID pada Android 14 terjadi karena system CA pindah ke
#  /apex/com.android.conscrypt/cacerts (immutable). Modul Magisk /system/etc/security/cacerts
#  saja tidak cukup untuk app targetSdk 34+ (Conscrypt / Cronet / WebView).
#  Chrome 115+ juga HANYA baca user CA store (/data/misc/user/0/cacerts-added), bukan system store.
#
# Solusi: tmpfs terpisah berisi SALINAN 1:1 CA APEX asli + 1 CA Burp, lalu bind-mount
# ke /apex/com.android.conscrypt/cacerts di mount namespace init + zygote (tempat semua
# app Java fork). CA yang sama juga disalin ke user CA store agar Chrome percaya.
#
# KNOX / SAMSUNG SAFETY RAILS (wajib dipatuhi):
#   * TIDAK pernah reboot (mencegah bootloop Magisk Kitsune / trustusercerts)
#   * TIDAK menulis /data/adb/modules/*, post-fs-data.sh, service.sh, atau /data/adb/*.d/*
#   * TIDAK mount -o rw /system atau /apex, TIDAK resetprop, TIDAK mengubah ro.*
#   * TIDAK menyalakan modul trustusercerts (hanya memperingatkan kalau aktif)
#   * cleanup() hanya me-unmount bind-mount yang st_dev-nya sama dengan tmpfs kita
#
# Pemakaian (lewat adb shell su -c, atau lewat adb_apex_ca.py / menu [8] connector):
#   sh /data/local/tmp/apex_ca_inject.sh status
#   sh /data/local/tmp/apex_ca_inject.sh inject /data/local/tmp/burp-apex-ca.0 [core|all]
#   sh /data/local/tmp/apex_ca_inject.sh cleanup
#
# Hanya untuk perangkat & akun milik sendiri / dengan izin tertulis.

APEX='/apex/com.android.conscrypt/cacerts'
TMP='/data/local/tmp/apex-ca'
USER_STORE='/data/misc/user/0/cacerts-added'
STATE='/data/local/tmp/apex-ca.state'
TMP_SCRIPT='/data/local/tmp/apex_ca_inject.sh'
TMP_CA='/data/local/tmp/burp-apex-ca.0'
SELINUX_APEX='u:object_r:system_security_cacerts_file:s0'
SELINUX_USER='u:object_r:misc_user_data_file:s0'
HEX='^[0-9a-f]{8}\.0$'

info() { printf '[*] %s\n' "$*"; }
ok()   { printf '[+] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*"; }
err()  { printf '[-] %s\n' "$*"; }

require_root() {
  if [ "$(id -u)" != '0' ]; then
    err 'Butuh root: jalankan lewat su -c'
    exit 1
  fi
  if ! command -v nsenter >/dev/null 2>&1; then
    err 'nsenter tidak ada di device (butuh Magisk / root yang menyediakan nsenter)'
    exit 1
  fi
  if [ ! -d "$APEX" ]; then
    err "Direktori $APEX tidak ada (fitur ini untuk Android 14+ APEX Conscrypt)"
    exit 1
  fi
}

print_device_info() {
  local vendor model ver warranty knox
  vendor="$(getprop ro.product.manufacturer 2>/dev/null)"
  model="$(getprop ro.product.model 2>/dev/null)"
  ver="$(getprop ro.build.version.release 2>/dev/null)"
  warranty="$(getprop ro.boot.warranty_bit 2>/dev/null)"
  knox="$(getprop knox.kg.state 2>/dev/null)"
  info "Device: $vendor $model (Android $ver)"
  if [ "$vendor" = 'samsung' ]; then
    info "Knox: warranty_bit=${warranty:-unknown}, knox.kg.state=${knox:-unknown}"
  fi
}

warn_boot_scripts() {
  local found=0 f
  for f in /data/adb/post-fs-data.d/* /data/adb/service.d/* \
           /data/adb/modules/*/post-fs-data.sh /data/adb/modules/*/service.sh; do
    [ -f "$f" ] || continue
    found=1
    warn "Boot script aktif: $f"
  done
  if [ -f /data/adb/modules/trustusercerts/disable ]; then
    info 'Modul trustusercerts: DISABLED (aman, jangan diaktifkan sebelum reboot)'
  elif [ -d /data/adb/modules/trustusercerts ]; then
    warn 'Modul trustusercerts: AKTIF — JANGAN reboot tanpa menonaktifkannya dulu (risiko bootloop Kitsune)'
  fi
  if [ "$found" = '1' ]; then
    warn 'Ada boot script Magisk. Script ini TIDAK menyentuhnya dan TIDAK melakukan reboot.'
  fi
}

ca_count_in_ns() {
  # $1 = pid; cetak jumlah file CA berformat <8hex>.0 di APEX pada namespace itu
  nsenter --mount="/proc/$1/ns/mnt" -- ls -1 "$APEX" 2>/dev/null | grep -cxE "$HEX" || true
}

ca_present_in_ns() {
  # $1 = pid, $2 = nama file <hash>.0
  nsenter --mount="/proc/$1/ns/mnt" -- test -f "$APEX/$2" 2>/dev/null
}

unique_mount_ns_pids() {
  # Cetak satu PID perunci mount namespace yang punya direktori APEX cacerts.
  # Urutan: init (pid 1) dulu, lalu zygote/zygote64, lalu sisanya.
  local p ns seen=' '
  for p in 1 $(pidof zygote 2>/dev/null) $(pidof zygote64 2>/dev/null); do
    [ -d "/proc/$p" ] || continue
    ns="$(readlink "/proc/$p/ns/mnt" 2>/dev/null)" || continue
    case "$seen" in *" $ns "*) continue ;; esac
    seen="$seen$ns "
    printf '%s\n' "$p"
  done
  if [ "${1:-core}" = 'all' ]; then
    for d in /proc/[0-9]*; do
      p="${d#/proc/}"
      ns="$(readlink "$d/ns/mnt" 2>/dev/null)" || continue
      case "$seen" in *" $ns "*) continue ;; esac
      nsenter --mount="/proc/$p/ns/mnt" -- test -d "$APEX" 2>/dev/null || continue
      seen="$seen$ns "
      printf '%s\n' "$p"
    done
  fi
}

our_mount_dev() {
  # st_dev tmpfs kita; dipakai supaya cleanup HANYA me-unmount mount milik script ini.
  # WAJIB cek mountinfo dulu: setelah reboot file state bisa tertinggal walaupun
  # tmpfs /data/local/tmp/apex-ca sudah hilang (jangan sampai status bilang aktif).
  grep -F " $TMP " /proc/self/mountinfo 2>/dev/null | grep -q ' - tmpfs ' || return 1
  if [ -f "$STATE" ]; then
    cat "$STATE"
    return 0
  fi
  # Fallback: tmpfs injeksi versi lama tanpa file state
  stat -c %d "$TMP" 2>/dev/null
}

cleanup() {
  local dev p apex_dev
  if ! dev="$(our_mount_dev)"; then
    # Bersihkan sisa direktori/state kalau TMP memang tidak ter-mount apa pun
    if ! grep -F " $TMP " /proc/self/mountinfo 2>/dev/null | grep -q " $TMP "; then
      rm -rf "$TMP" "$STATE"
    fi
    info 'Tidak ada state APEX CA aktif; tidak ada yang di-unmount'
    return 0
  fi
  for p in $(unique_mount_ns_pids all); do
    apex_dev="$(nsenter --mount="/proc/$p/ns/mnt" -- stat -c %d "$APEX" 2>/dev/null)" || continue
    if [ "$apex_dev" = "$dev" ]; then
      if nsenter --mount="/proc/$p/ns/mnt" -- /system/bin/umount "$APEX" 2>/dev/null; then
        info "Unmount APEX di namespace pid $p"
      fi
    fi
  done
  while [ "$(stat -c %d "$APEX" 2>/dev/null)" = "$dev" ]; do
    /system/bin/umount "$APEX" 2>/dev/null || break
  done
  /system/bin/umount "$TMP" 2>/dev/null || true
  rm -rf "$TMP" "$STATE"
  ok 'Bind-mount APEX CA dibersihkan (user CA store dibiarkan; pakai --remove-user-ca untuk hapus)'
  if [ "${1:-}" = '--remove-user-ca' ] && [ -n "${2:-}" ]; then
    rm -f "$USER_STORE/$2"
    ok "User CA $2 dihapus"
  fi
}

do_status() {
  local p count sys_count user_count
  print_device_info
  warn_boot_scripts
  sys_count="$(ls -1 /system/etc/security/cacerts 2>/dev/null | grep -cxE "$HEX" || true)"
  user_count="$(ls -1 "$USER_STORE" 2>/dev/null | grep -cxE "$HEX" || true)"
  count="$(ls -1 "$APEX" 2>/dev/null | grep -cxE "$HEX" || true)"
  info "CA count: /system=$sys_count  user=$user_count  APEX(shell)=$count"
  for p in $(unique_mount_ns_pids core); do
    printf '  pid=%-6s APEX CA=%s\n' "$p" "$(ca_count_in_ns "$p")"
  done
  if dev="$(our_mount_dev)"; then
    apex_dev="$(stat -c %d "$APEX" 2>/dev/null)"
    if [ "$apex_dev" = "$dev" ]; then
      ok "Injeksi APEX aktif (tmpfs st_dev=$dev)"
    else
      warn "State tmpfs ada (st_dev=$dev) tapi APEX belum ter-bind (st_dev=${apex_dev:-?})"
    fi
  else
    info 'Injeksi APEX belum aktif / sudah dibersihkan'
  fi
  for p in $(pidof zygote64 2>/dev/null) $(pidof zygote 2>/dev/null) 1; do
    [ -d "/proc/$p" ] || continue
    printf '  zygote(pid=%s) APEX CA=%s\n' "$p" "$(ca_count_in_ns "$p")"
    break
  done
}

do_inject() {
  local ca_path="$1" scope="${2:-core}" hash base size p apex_dev dev zpid
  require_root
  print_device_info
  warn_boot_scripts

  if [ -z "$ca_path" ] || [ ! -f "$ca_path" ]; then
    err "File CA tidak ada: $ca_path"
    err "Contoh: sh $TMP_SCRIPT inject $TMP_CA core"
    exit 1
  fi
  base="$(basename "$ca_path")"
  if ! echo "$base" | grep -qxE "$HEX"; then
    err "Nama file CA harus <8hex>.0 (Android subject hash), dapat: $base"
    exit 1
  fi
  head -n 1 "$ca_path" | grep -q -- '-----BEGIN CERTIFICATE-----' || {
    err "Isi file bukan PEM certificate: $ca_path"
    exit 1
  }
  hash="$base"
  size="$(stat -c %s "$ca_path" 2>/dev/null || wc -c < "$ca_path")"
  info "CA Burp: $hash ($size bytes), scope=$scope"

  # Idempoten: bersihkan injeksi sebelumnya dulu
  cleanup >/dev/null 2>&1 || true

  # 1) User CA store — WAJIB buat Chrome 115+ (Chrome tidak baca system CA store)
  mkdir -p "$USER_STORE"
  cp -f "$ca_path" "$USER_STORE/$hash"
  chown system:system "$USER_STORE/$hash"
  chmod 644 "$USER_STORE/$hash"
  chcon "$SELINUX_USER" "$USER_STORE/$hash" 2>/dev/null || true
  ok "User CA store: $USER_STORE/$hash (Chrome 115+)"

  # 2) tmpfs terpisah = salinan persis APEX asli + CA Burp (tanpa menyentuh /system)
  mkdir -p "$TMP"
  /system/bin/mount -t tmpfs tmpfs "$TMP" || { err "Gagal mount tmpfs di $TMP"; exit 1; }
  cp -f "$APEX"/* "$TMP"/ 2>/dev/null || { err "Gagal salin CA APEX asli"; exit 1; }
  cp -f "$ca_path" "$TMP/$hash"
  chown system:system "$TMP"/*
  chmod 644 "$TMP"/*
  chcon "$SELINUX_APEX" "$TMP"/* 2>/dev/null || true
  dev="$(stat -c %d "$TMP")"
  echo "$dev" > "$STATE"
  info "tmpfs $TMP: $(ls -1 "$TMP" | wc -l) CA (APEX asli + $hash), st_dev=$dev"

  # 3) Bind-mount ke namespace init + zygote (default core) atau semua namespace (all)
  local mounted=0 skipped=0
  for p in $(unique_mount_ns_pids "$scope"); do
    apex_dev="$(nsenter --mount="/proc/$p/ns/mnt" -- stat -c %d "$APEX" 2>/dev/null)" || continue
    if [ "$apex_dev" = "$dev" ]; then
      skipped=$((skipped + 1))
      continue
    fi
    if nsenter --mount="/proc/$p/ns/mnt" -- /system/bin/mount --bind "$TMP" "$APEX" 2>/dev/null; then
      mounted=$((mounted + 1))
    else
      warn "nsenter mount gagal pada pid $p (dilewati)"
    fi
  done
  ok "Bind-mount berhasil di $mounted namespace (sudah terpasang: $skipped), scope=$scope"

  # 4) Verifikasi dari namespace zygote64 (tempat app Android fork)
  zpid="$(pidof zygote64 2>/dev/null | awk '{print $1}')"
  [ -n "$zpid" ] || zpid="$(pidof zygote 2>/dev/null | awk '{print $1}')"
  [ -n "$zpid" ] || zpid=1
  if nsenter --mount="/proc/$zpid/ns/mnt" -- test -f "$APEX/$hash"; then
    local got
    got="$(nsenter --mount="/proc/$zpid/ns/mnt" -- stat -c %s "$APEX/$hash")"
    ok "VERIFIKASI zygote(pid=$zpid): $APEX/$hash ada, size=$got (expected $size)"
  else
    err "VERIFIKASI GAGAL: $hash tidak terlihat dari namespace zygote(pid=$zpid)"
    exit 1
  fi
  info "APEX CA terlihat zygote: $(ca_count_in_ns "$zpid") file"
  echo ''
  ok 'SELESAI — tanpa reboot, tanpa boot script, tanpa ubah /system atau /apex.'
  info 'Kalau app masih error -202: force-stop app target (atau menu [8] --force-stop).'
  info 'Kalau muncul -213 ERR_CERT_VALIDITY_TOO_LONG: itu masalah leaf 365 hari -> pakai ShortLeaf ([1] -> [2]).'
}

case "${1:-status}" in
  status|check) do_status ;;
  inject)       shift; do_inject "${1:-}" "${2:-core}" ;;
  cleanup)      shift; cleanup "${1:-}" "${2:-}" ;;
  *)
    err "Perintah tidak dikenal: $1"
    echo "Usage: sh $TMP_SCRIPT {status|inject <hash.0> [core|all]|cleanup [--remove-user-ca <hash.0>]}"
    exit 1
    ;;
esac
