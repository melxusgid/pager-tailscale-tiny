#!/bin/bash
# Off-device proof for tailscale_tiny/payload.sh.
# Builds a fake device root with stub UI commands, a fake mipsle package and a
# stub tailscale binary, then runs the payload against it and asserts the result.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
payload="$here/payload.sh"
fails=0
ok()   { printf '  PASS  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails+1)); }
has()  { grep -q -- "$2" "$1" 2>/dev/null && ok "$3" || bad "$3"; }
hasnt(){ grep -q -- "$2" "$1" 2>/dev/null && bad "$3" || ok "$3"; }
mode() {
  m=$(stat -f %Lp "$1" 2>/dev/null)
  case "$m" in ''|*[!0-9]*) m=$(stat -c %a "$1" 2>/dev/null) ;; esac
  printf '%s' "$m"
}

FAKE=$(mktemp -d /tmp/ts_harness.XXXXXX)
trap 'rm -rf "$FAKE"' EXIT

mkdir -p "$FAKE/bin" "$FAKE/mmc/tailscale" "$FAKE/sbin" "$FAKE/etc/init.d" \
         "$FAKE/root/.tailscale" "$FAKE/uci_state"
export FAKE

# ---- stub device tools ------------------------------------------------------
w() { printf '%s\n' "$2" > "$FAKE/bin/$1"; chmod +x "$FAKE/bin/$1"; }

w LOG   '#!/bin/sh
echo "$*" >> "$FAKE/log.txt"'
w ALERT '#!/bin/sh
echo "$*" >> "$FAKE/alert.txt"'
w ERROR_DIALOG '#!/bin/sh
echo "$*" >> "$FAKE/err.txt"'
w PROMPT '#!/bin/sh
n=$(cat "$FAKE/prompt_n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$FAKE/prompt_n"
sed -n "${n}p" "$FAKE/prompts"'
w CONFIRMATION_DIALOG '#!/bin/sh
n=$(cat "$FAKE/confirm_n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$FAKE/confirm_n"
a=$(sed -n "${n}p" "$FAKE/confirms"); echo "$a"; exit 0'
w PROMPT_QR '#!/bin/sh
printf "%s | %s\n" "$1" "$2" >> "$FAKE/qr.txt"'
w WIFI_CONNECT '#!/bin/sh
echo "WIFI_CONNECT $*" >> "$FAKE/wifi.txt"
touch "$FAKE/online"'
w ping '#!/bin/sh
[ -f "$FAKE/online" ] && exit 0; exit 1'
w pgrep '#!/bin/sh
exit 0'
w uci '#!/bin/sh
S="$FAKE/uci_state"
[ "$1" = "-q" ] && shift
case "$1" in
  get)
    case "$2" in
      firewall.@zone\[0\].device) cat "$S/zone_device" 2>/dev/null || exit 1 ;;
      system.@system\[0\].hostname) echo pager ;;
      *) exit 1 ;;
    esac ;;
  add_list) echo "${2#*=}" >> "$S/zone_device" ;;
  set) echo "$2" >> "$S/sets" ;;
  commit) echo "$2" >> "$S/commits" ;;
  show) : ;;
esac
exit 0'
w wget '#!/bin/sh
exit 1'

# fake mipsle package whose "binaries" are shell stubs we can actually run
pkg="$FAKE/pkgbuild/tailscale_9.9.9_mipsle"
mkdir -p "$pkg"
cat > "$pkg/tailscale" <<'EOF'
#!/bin/sh
echo "TS $*" >> "$TSLOG"
case "$1" in
  ip) [ -f "$FAKE/logged_in" ] && echo 100.64.0.7 ;;
  up) case " $* " in *" --ssh "*)
        if [ -f "$FAKE/no_ssh" ]; then
          echo "tailscale up failed: SSH access not allowed by the tailnet ACL"; exit 1
        fi ;;
      esac
      touch "$FAKE/logged_in"; echo "https://login.tailscale.com/a/abc123def"; exit 0 ;;
esac
exit 0
EOF
printf '#!/bin/sh\nexit 0\n' > "$pkg/tailscaled"
chmod +x "$pkg/tailscale" "$pkg/tailscaled"
tar -czf "$FAKE/mmc/tailscale/tailscale_9.9.9_mipsle.tgz" -C "$FAKE/pkgbuild" tailscale_9.9.9_mipsle

export PATH="$FAKE/bin:$PATH"
export TSLOG="$FAKE/ts.txt"
export SBIN="$FAKE/sbin"
export BIN_DIR="$FAKE/mmc/tailscale/bin"
export STAGE="$FAKE/mmc/tailscale"
export INIT="$FAKE/fresh/init.d/tailscaled"
export FW_INIT="$FAKE/etc/init.d/firewall"
export CONF_DIR="$FAKE/etc/tailscale"
export STATE="$FAKE/root/.tailscale"

printf '#!/bin/sh\necho "FW reload" >> "$FAKE/fw.txt"\n' > "$FW_INIT"; chmod +x "$FW_INIT"

echo "== 1. syntax =="
bash -n "$payload" && ok "bash -n" || bad "bash -n"

echo "== 2. --check before anything is installed =="
out=$("$payload" --check 2>&1)
printf '%s\n' "$out" | grep -q 'tailscale:  MISSING' && ok "reports MISSING" || bad "reports MISSING"
printf '%s\n' "$out" | grep -q 'uplink:     NO' && ok "reports no uplink" || bad "reports no uplink"

echo "== 3. full run: staged package, wifi file, login-URL auth =="
printf 'TestNet\nsecret123\n' > "$STAGE/wifi"
printf 'pager\n' > "$FAKE/prompts"      # hostname; then no auth key -> QR login
printf 'No\n' > "$FAKE/confirms"          # no pasted auth key -> QR login flow
run=$("$payload" 2>&1); rc=$?
printf '%s\n' "$run" | tail -20
[ $rc -eq 0 ] && ok "exit 0" || bad "exit 0 (got $rc)"

echo "  -- assertions --"
[ -x "$FAKE/mmc/tailscale/bin/tailscale" ] && ok "tailscale binary installed" || bad "tailscale binary installed"
[ -x "$FAKE/mmc/tailscale/bin/tailscaled" ] && ok "tailscaled binary installed" || bad "tailscaled binary installed"
[ -L "$FAKE/sbin/tailscale" ] && ok "symlink in /usr/sbin" || bad "symlink in /usr/sbin"
has "$FAKE/wifi.txt" 'WIFI_CONNECT wlan0cli TestNet psk2 secret123 ANY' "wifi joined from staged file"
has "$FAKE/uci_state/zone_device" 'tailscale0' "firewall opened for tailscale0"
has "$FAKE/fw.txt" 'FW reload' "firewall reloaded"
[ -f "$FAKE/fresh/init.d/tailscaled" ] && ok "init script written" || bad "init script written"
has "$FAKE/fresh/init.d/tailscaled" 'START=99' "init script has START=99"
has "$FAKE/fresh/init.d/tailscaled" 'statedir=/root/.tailscale' "init script points at /root/.tailscale"
has "$FAKE/ts.txt" 'up --hostname pager --accept-dns=false' "tailscale up with hostname + no DNS takeover"
has "$FAKE/log.txt" 'AUTH URL: https://login.tailscale.com/a/abc123def' "printed the login URL"
has "$FAKE/qr.txt" 'https://login.tailscale.com/a/abc123def' "PROMPT_QR received the login URL"
has "$FAKE/log.txt" 'Tailscale IP:  100.64.0.7' "logged the 100.x address"
printf '%s\n' "$run" | grep -q 'Tailscale IP: 100.64.0.7' && ok "printed the 100.x address" || bad "printed the 100.x address"
printf '%s\n' "$run" | grep -q 'Virtual Pager: http://100.64.0.7:1471/' && ok "printed the Virtual Pager URL" || bad "printed the Virtual Pager URL"
[ "$(mode "$CONF_DIR/config")" = 600 ] && ok "config is mode 600" || bad "config is mode 600"
has "$CONF_DIR/config" 'AUTO_START=yes' "config records AUTO_START"
[ ! -d "/tmp/ts_up.$$" ] && ok "no leftover scratch dir" || bad "no leftover scratch dir"

echo "== 4. --check after the run =="
out=$("$payload" --check 2>&1)
printf '%s\n' "$out"
printf '%s\n' "$out" | grep -q 'tailscale:  installed' && ok "installed" || bad "installed"
printf '%s\n' "$out" | grep -q 'firewall:   tailscale0 in lan zone' && ok "firewall recorded" || bad "firewall recorded"
printf '%s\n' "$out" | grep -q 'ip:         100.64.0.7' && ok "ip reported" || bad "ip reported"

echo "== 5. second run is idempotent =="
rm -f "$FAKE/online"
printf 'pager\n\n' > "$FAKE/prompts"; echo 0 > "$FAKE/prompt_n"
run2=$("$payload" 2>&1); rc=$?
[ $rc -eq 0 ] && ok "exit 0" || { bad "exit 0 (got $rc)"; printf '%s\n' "$run2" | tail -5; }
has "$FAKE/log.txt" 'Already authenticated as 100.64.0.7' "skips login when already up"
[ "$(grep -c tailscale0 "$FAKE/uci_state/zone_device")" = 1 ] && ok "firewall entry added once" || bad "firewall entry added once"
printf '%s\n' "$run2" > "$FAKE/run2.txt"
hasnt "$FAKE/run2.txt" 'Downloading' "did not re-download"
hasnt "$FAKE/run2.txt" 'Binaries installed in' "did not reinstall"
[ -f "$FAKE/mmc/tailscale/bin/tailscale" ] && ok "binaries still present" || bad "binaries still present"

echo "== 6. staged auth key is used instead of a prompt =="
rm -f "$FAKE/online" "$CONF_DIR/config" "$FAKE/ts.txt" "$FAKE/logged_in" "$FAKE/qr.txt"
echo 0 > "$FAKE/prompt_n"; echo 0 > "$FAKE/confirm_n"
printf 'tskey-auth-kTESTKEY123\n' > "$STAGE/authkey"
run3=$("$payload" 2>&1); rc=$?
[ $rc -eq 0 ] && ok "exit 0" || bad "exit 0 (got $rc)"
has "$FAKE/ts.txt" 'up --authkey tskey-auth-kTESTKEY123' "auth key passed to tailscale up"
[ "$(cat "$FAKE/prompt_n" 2>/dev/null || echo 0)" = "0" ] && ok "no prompt at all when a key is staged" || bad "no prompt at all when a key is staged"
hasnt "$FAKE/qr.txt" 'abc123def' "no QR flow when a key is staged"
has "$CONF_DIR/config" 'AUTH_KEY=tskey-auth-kTESTKEY123' "auth key stored in the 0600 config"
hasnt "$CONF_DIR/config" 'AUTH_KEY=$' "config does not keep an empty key"
[ "$(mode "$CONF_DIR/config")" = 600 ] && ok "config still mode 600" || bad "config still mode 600"

echo "== 7. no --ssh flag (the minimal build has no Tailscale SSH) =="
hasnt "$FAKE/ts.txt" '--ssh' "tailscale up never passes --ssh"

echo "== 8. staged tiny build is installed when the official binaries are gone =="
rm -f "$BIN_DIR/tailscale" "$BIN_DIR/tailscaled" "$SBIN/tailscale" "$SBIN/tailscaled"
rm -f "$STAGE"/tailscale_*_mipsle.tgz
cp "$FAKE/pkgbuild/tailscale_9.9.9_mipsle/tailscale" "$STAGE/tailscale-tiny_9.9.9_linux_mipsle_softfloat"
chmod +x "$STAGE/tailscale-tiny_9.9.9_linux_mipsle_softfloat"
run5=$("$payload" 2>&1); rc=$?
[ $rc -eq 0 ] && ok "exit 0" || { bad "exit 0 (got $rc)"; printf '%s\n' "$run5" | tail -5; }
has "$FAKE/log.txt" 'Using staged tiny build: tailscale-tiny_9.9.9_linux_mipsle_softfloat' "tiny build picked up"
[ -x "$BIN_DIR/tailscaled" ] && ok "tiny binary installed as tailscaled" || bad "tiny binary installed as tailscaled"
[ -L "$BIN_DIR/tailscale" ] && ok "tailscale symlink points at it" || bad "tailscale symlink points at it"
has "$FAKE/log.txt" 'Tiny Tailscale installed in' "logged the tiny install"

echo
if [ $fails -eq 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; fi
exit $fails
