#!/bin/sh

set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
test_tmp=$(mktemp -d)
test_data="$test_tmp/data"
test_module="$test_tmp/modules/WireGuard-KSU"
test_bin="$test_tmp/bin"
test_holder="$test_tmp/wgksu"
test_functions="$test_tmp/wgksu-functions.sh"
test_busybox="$test_tmp/busybox"
refresh_log="$test_tmp/refresh.log"

cleanup() {
  rm -rf "$test_tmp"
}
trap cleanup 0 1 2 15

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

mkdir -p "$test_data" "$test_module" "$test_bin"
cp -R "$repo_dir/translations" "$test_module/"
cp "$repo_dir/tests/helpers/busybox" "$test_busybox"
chmod 755 "$test_busybox"

cat > "$test_data/wg0.conf" <<'EOF'
[Interface]
PrivateKey = test-private-key
Address = 192.168.48.3/24

[Peer]
PublicKey = MP1bhs1quNKLAe4+afDsX09egT9zNvBDmvBGmnga934=
Endpoint = vpn.example.test:1180
AllowedIPs = 192.168.48.1/32
PersistentKeepalive = 25
EOF

cat > "$test_bin/ip" <<'EOF'
#!/bin/sh
case " $* " in
  *" link show "*) exit 0 ;;
  *" monitor route "*)
    echo "default via 10.0.0.1 dev wlan0"
    ;;
esac
exit 0
EOF
chmod 755 "$test_bin/ip"

wg_set_log="$test_tmp/wg-set.log"
cat > "$test_data/wg" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$WG_TEST_SET_LOG"
EOF
chmod 755 "$test_data/wg"

sed -e "s|^wg_data=.*|wg_data=\"$test_data\"|" \
    -e "s|^wg_module=.*|wg_module=\"$test_module\"|" \
    "$repo_dir/wgksu" > "$test_holder"
chmod 755 "$test_holder"
awk '$0 == "load_status_strings" { exit } { print }' "$test_holder" > "$test_functions"

PATH="$test_bin:$PATH"
busybox="$test_busybox"
WGKSU_SELF="$test_holder"
WG_TEST_SET_LOG="$wg_set_log"
export PATH busybox WGKSU_SELF WG_TEST_SET_LOG

REFRESH_LOG="$refresh_log"
export REFRESH_LOG

sh -c '
  . "$1"
  update_tunnel_keepalives wg0 2
  update_tunnel_keepalives wg0 restore
' sh "$test_functions"
grep -qF "set wg0 peer MP1bhs1quNKLAe4+afDsX09egT9zNvBDmvBGmnga934= persistent-keepalive 2" "$wg_set_log" ||
  fail "temporary keepalive boost was not applied"
grep -qF "set wg0 peer MP1bhs1quNKLAe4+afDsX09egT9zNvBDmvBGmnga934= persistent-keepalive 25" "$wg_set_log" ||
  fail "configured keepalive was not restored"

sh -c '
  . "$1"
  schedule_network_refresh() {
    printf "%s\n" "$1" >> "$REFRESH_LOG"
  }
  network_watch wg0
' sh "$test_functions"

grep -qx "wg0" "$refresh_log" ||
  fail "route monitor event did not trigger a network refresh"
[ ! -d "$test_data/.network-watch.wg0.lock" ] ||
  fail "network watcher lock was not released on exit"

echo "network route watcher triggers refresh on route events"

sh -c '
  . "$1"
  lock_dir="$wg_data/.network-watch.wg0.lock"
  boot_id=$(network_watch_boot_id)
  mkdir -p "$lock_dir"
  printf "%s %s\n" "$boot_id" "$$" > "$lock_dir/owner"
  if acquire_network_watch_lock wg0; then
    echo "FAIL: acquired lock owned by a live watcher" >&2
    exit 1
  fi
  rm -rf "$lock_dir"
  if ! acquire_network_watch_lock wg0; then
    echo "FAIL: could not acquire a free watcher lock" >&2
    exit 1
  fi
  release_network_watch_locks
  [ ! -d "$lock_dir" ] || {
    echo "FAIL: watcher lock was not released" >&2
    exit 1
  }
  mkdir -p "$lock_dir"
  printf "%s %s\n" "$boot_id" 999999 > "$lock_dir/owner"
  if ! acquire_network_watch_lock wg0; then
    echo "FAIL: stale dead-pid watcher lock was not reclaimed" >&2
    exit 1
  fi
  release_network_watch_locks
  if [ -n "$boot_id" ]; then
    mkdir -p "$lock_dir"
    printf "%s %s\n" "previous-boot-id" "$$" > "$lock_dir/owner"
    if ! acquire_network_watch_lock wg0; then
      echo "FAIL: previous-boot watcher lock was not reclaimed" >&2
      exit 1
    fi
    release_network_watch_locks
  fi
' sh "$test_functions"

echo "network watcher lock prevents duplicates and reclaims stale locks"

initrc="$repo_dir/initrc/wireguard-ksu.rc"
[ -f "$initrc" ] || fail "missing initrc service definition"
grep -q '^service wireguard_ksu_watch /data/adb/wireguard/wgksu watch-network$' "$initrc" ||
  fail "initrc watcher service is missing"
grep -q '^on property:sys.boot_completed=1$' "$initrc" ||
  fail "initrc watcher trigger is missing"
echo "initrc defines the supervised network watcher service"
