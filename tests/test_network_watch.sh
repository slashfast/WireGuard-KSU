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

echo "network route watcher triggers refresh on route events"

boot_lib="$test_tmp/boot-functions.sh"
awk '$0 == "(" { exit } { print }' "$repo_dir/boot-completed.sh" > "$boot_lib"
watch_calls="$test_tmp/watch-calls.log"
ip_attempts="$test_tmp/ip-attempts"
fake_wgksu="$test_tmp/fake-wgksu"
cat > "$fake_wgksu" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$WGKSU_CALL_LOG"
[ -n "$WGKSU_TEST_STOP_PARENT" ] && kill -TERM "$PPID" 2>/dev/null
EOF
chmod 755 "$fake_wgksu"
cat > "$test_tmp/boot-test.sh" <<'EOF'
. "$1"
sleep() { :; }
WGKSU="$2"
ip() {
  [ -f "$IP_FAIL_MARKER" ] && return 1
  [ "$1" = "link" ] && [ "$2" = "show" ] || return 1
  count=0
  [ -f "$IP_ATTEMPTS" ] && count=$(cat "$IP_ATTEMPTS")
  count=$((count + 1))
  printf '%s\n' "$count" > "$IP_ATTEMPTS"
  [ "$count" -ge 2 ]
}
start_network_watcher wg0
wait
EOF
IP_ATTEMPTS="$ip_attempts" WGKSU_CALL_LOG="$watch_calls" WGKSU_TEST_STOP_PARENT=1
export IP_ATTEMPTS WGKSU_CALL_LOG WGKSU_TEST_STOP_PARENT
sh "$test_tmp/boot-test.sh" "$boot_lib" "$fake_wgksu"
grep -qx "watch-network wg0" "$watch_calls" ||
  fail "boot watcher did not start after wg0 appeared"
[ "$(cat "$ip_attempts")" = "2" ] ||
  fail "boot watcher did not wait for wg0"
echo "boot network watcher waits for tunnel interface"
