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
wg_set_log="$test_tmp/wg-set.log"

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

pubkey='MP1bhs1quNKLAe4+afDsX09egT9zNvBDmvBGmnga934='
cat > "$test_data/wg0.conf" <<EOF
[Interface]
PrivateKey = test-private-key
Address = 192.168.48.3/24

[Peer]
PublicKey = $pubkey
Endpoint = vpn.example.test:1180
AllowedIPs = 192.168.48.1/32
PersistentKeepalive = 25
EOF

cat > "$test_data/wg" <<'EOF'
#!/bin/sh
case "$1 $2 $3" in
  "show wg0 endpoints")
    printf '%s\t%s\n' "$WG_TEST_PUBKEY" '10.0.0.1:1180'
    ;;
  "set wg0 peer")
    printf '%s\n' "$*" >> "$WG_TEST_SET_LOG"
    ;;
esac
exit 0
EOF
chmod 755 "$test_data/wg"

cat > "$test_bin/ip" <<'EOF'
#!/bin/sh
case " $* " in
  *" link show "*) exit 0 ;;
  *" route show table all "*)
    echo "default via 10.0.0.1 dev wlan0 table wlan0 proto static"
    ;;
  *" route get "*)
    echo "203.0.113.10 via 10.0.0.1 dev wlan0"
    ;;
esac
exit 0
EOF
chmod 755 "$test_bin/ip"

cat > "$test_bin/ping" <<'EOF'
#!/bin/sh
echo 'PING vpn.example.test (203.0.113.10) 56(84) bytes of data.'
exit 0
EOF
chmod 755 "$test_bin/ping"

sed -e "s|^wg_data=.*|wg_data=\"$test_data\"|" \
    -e "s|^wg_module=.*|wg_module=\"$test_module\"|" \
    "$repo_dir/wgksu" > "$test_holder"
chmod 755 "$test_holder"
awk '$0 == "load_status_strings" { exit } { print }' "$test_holder" > "$test_functions"

PATH="$test_bin:$PATH"
busybox="$test_busybox"
WGKSU_SELF="$test_holder"
WG_TEST_PUBKEY="$pubkey"
WG_TEST_SET_LOG="$wg_set_log"
export PATH busybox WGKSU_SELF WG_TEST_PUBKEY WG_TEST_SET_LOG

sh -c '
  . "$1"
  reresolve_dns wg0
' sh "$test_functions"

grep -qF "set wg0 peer $pubkey endpoint 203.0.113.10:1180" "$wg_set_log" ||
  fail "endpoint was not updated for a peer with a padded public key"
grep -qF "vpn.example.test 10.0.0.1 -> 203.0.113.10" "$test_data/reresolve.log" ||
  fail "DNS endpoint change was not logged"

echo "reresolve-dns updates endpoints with base64-padded public keys"
