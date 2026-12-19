#!/bin/bash
# Title: Tailscale Tiny
# Author: melxusgid
# Description: One tap: installs a stripped-down Tailscale build (one ~18 MB binary, no Serve/Funnel/Taildrop/SSH) when one is staged, else the official mipsle package; joins Wi-Fi for an uplink, starts the daemon, opens tailscale0 in the firewall, authenticates (stored key, pasted key, or a QR code you scan), and prints the 100.x address so SSH and the Virtual Pager work from anywhere.
# Category: remote_access
# Version: 1.0
# Device: WiFi Pineapple Pager
# Usage: run it from the Pager UI, or over SSH: payload.sh --check
#
# Optional staging files (mode 600, on the device, never in this repo):
#   /mmc/tailscale/tailscale-tiny*  a combined tiny build (see build-tiny.sh)
#   /mmc/tailscale/authkey        first line: tskey-auth-... (skips all prompts)
#   /mmc/tailscale/wifi           line 1: SSID, line 2: password (2.4 GHz)

SBIN="${SBIN:-/usr/sbin}"
BIN_DIR="${BIN_DIR:-/mmc/tailscale/bin}"
STAGE="${STAGE:-/mmc/tailscale}"
INIT="${INIT:-/etc/init.d/tailscaled}"
FW_INIT="${FW_INIT:-/etc/init.d/firewall}"
CONF_DIR="${CONF_DIR:-/etc/tailscale}"
CONF="$CONF_DIR/config"
STATE="${STATE:-/root/.tailscale}"
TS="$SBIN/tailscale"
TSD="$SBIN/tailscaled"
KEYFILE="$STAGE/authkey"
WIFIFILE="$STAGE/wifi"
PKG_URL="https://pkgs.tailscale.com/stable"
ARCH=mipsle
FALLBACK_VER=1.104.5
TMP="/tmp/ts_up.$$"

say() {
    c=$(command -v LOG 2>/dev/null)
    case "$c" in
        ""|/usr/bin/log|/usr/bin/LOG) printf '%s\n' "$*" ;;
        *) LOG "$*" ;;
    esac
}
err() {
    c=$(command -v ERROR_DIALOG 2>/dev/null)
    case "$c" in
        "") printf 'ERROR: %s\n' "$*" >&2 ;;
        *) ERROR_DIALOG "$*" ;;
    esac
    say "ERROR: $*"
}
ask() {
    a=""
    if command -v PROMPT >/dev/null 2>&1; then
        a=$(PROMPT "$1")
    else
        printf '%s: ' "$1" >&2
        IFS= read -r a
    fi
    printf '%s' "$a" | tr -d '\r'
}
confirm() {
    if command -v CONFIRMATION_DIALOG >/dev/null 2>&1; then
        r=$(CONFIRMATION_DIALOG "$1"); rc=$?
        [ "$rc" -eq 0 ] || return 1
        case "$r" in
            No|no|NO|Cancel|cancel|Denied|denied|0|false|2|3|4) return 1 ;;
            *) return 0 ;;
        esac
    fi
    printf '%s [y/N]: ' "$1" >&2
    IFS= read -r a
    case "$a" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}
cleanup() {
    rc=$?
    trap - EXIT INT TERM HUP
    [ -n "$TMP" ] && rm -rf "$TMP"
    [ "$rc" -ge 128 ] && say "Tailscale Tiny stopped (signal $rc)."
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

net_up() { ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 || ping -c1 -W2 9.9.9.9 >/dev/null 2>&1; }
ts_ip()  { [ -x "$TS" ] && "$TS" ip -4 2>/dev/null | head -n 1; }
fw_has_ts() {
    command -v uci >/dev/null 2>&1 || return 1
    uci -q get firewall.@zone[0].device 2>/dev/null | grep -qw tailscale0
}

# ---------------------------------------------------------------- --check
if [ "$1" = "--check" ]; then
    echo "tailscale:  $([ -x "$TS" ] && echo installed || echo MISSING)"
    echo "tailscaled: $([ -x "$TSD" ] && echo installed || echo MISSING)"
    echo "init:       $([ -x "$INIT" ] && echo present || echo missing)"
    echo "uplink:     $(net_up && echo yes || echo 'NO (client mode first)')"
    echo "daemon:     $(pgrep tailscaled >/dev/null 2>&1 && echo running || echo stopped)"
    echo "firewall:   $(fw_has_ts && echo 'tailscale0 in lan zone' || echo 'not yet added')"
    echo "key:        $([ -s "$KEYFILE" ] && echo "staged ($KEYFILE)" || echo none)"
    echo "config:     $([ -f "$CONF" ] && echo present || echo none)"
    echo "ip:         $(ts_ip || echo none)"
    exit 0
fi

# ---------------------------------------------------------------- 1. binaries
install_bins() {
    if [ -x "$TS" ] && [ -x "$TSD" ]; then
        say "Tailscale binaries present."
        return 0
    fi
    say "Installing Tailscale ($ARCH)..."
    mkdir -p "$TMP" || { err "No scratch space"; return 1; }

    # A staged tiny build is one combined CLI+daemon binary (see build-tiny.sh).
    tiny=$(ls "$STAGE"/tailscale-tiny* 2>/dev/null | head -n 1)
    if [ -n "$tiny" ]; then
        say "Using staged tiny build: $(basename "$tiny")"
        mkdir -p "$BIN_DIR" "$SBIN" || { err "Cannot create $BIN_DIR"; return 1; }
        cp -f "$tiny" "$BIN_DIR/tailscaled" || { err "Copy failed"; return 1; }
        chmod +x "$BIN_DIR/tailscaled"
        ln -sf "$BIN_DIR/tailscaled" "$BIN_DIR/tailscale"
        ln -sf "$BIN_DIR/tailscaled" "$TS"
        ln -sf "$BIN_DIR/tailscaled" "$TSD"
        say "Tiny Tailscale installed in $BIN_DIR."
        return 0
    fi

    tgz=$(ls "$STAGE"/tailscale_*_"$ARCH".tgz 2>/dev/null | sed -n '$p')
    if [ -n "$tgz" ]; then
        say "Using staged package: $(basename "$tgz")"
    else
        if ! net_up; then
            err "No uplink and no staged package in $STAGE"
            return 1
        fi
        ver=$(wget -qO- "$PKG_URL/" 2>/dev/null \
              | grep -o "tailscale_[0-9][0-9.]*_${ARCH}\.tgz" \
              | sed -e 's/^tailscale_//' -e "s/_${ARCH}\.tgz$//" \
              | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
        [ -n "$ver" ] || ver=$FALLBACK_VER
        tgz="$TMP/tailscale_${ver}_${ARCH}.tgz"
        say "Downloading $ver..."
        wget -q "$PKG_URL/tailscale_${ver}_${ARCH}.tgz" -O "$tgz" || { err "Download failed"; return 1; }
    fi

    sub=$(basename "$tgz" .tgz)
    tar -xzf "$tgz" -C "$TMP" "$sub/tailscale" "$sub/tailscaled" >"$TMP/tar.log" 2>&1 \
        || { err "Extraction failed"; say "$(cat "$TMP/tar.log")"; return 1; }
    mkdir -p "$BIN_DIR" "$SBIN" || { err "Cannot create $BIN_DIR"; return 1; }
    cp -f "$TMP/$sub/tailscale" "$BIN_DIR/tailscale" \
        && cp -f "$TMP/$sub/tailscaled" "$BIN_DIR/tailscaled" \
        || { err "Copy failed"; return 1; }
    chmod +x "$BIN_DIR/tailscale" "$BIN_DIR/tailscaled"
    ln -sf "$BIN_DIR/tailscale" "$TS"
    ln -sf "$BIN_DIR/tailscaled" "$TSD"
    say "Binaries installed in $BIN_DIR."
}

make_init() {
    [ -x "$INIT" ] && return 0
    mkdir -p "$(dirname "$INIT")" || return 1
    cat > "$INIT" <<'INITEOF'
#!/bin/sh /etc/rc.common
START=99
STOP=10
USE_PROCD=1
start_service() {
    procd_open_instance
    procd_set_param command /usr/sbin/tailscaled --state=/root/.tailscale/tailscaled.state --statedir=/root/.tailscale/ --socket=/var/run/tailscale/tailscaled.sock
    procd_set_param respawn
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}
stop_service() {
    /usr/sbin/tailscale down
}
INITEOF
    chmod +x "$INIT"
    say "Init script created."
}

# ---------------------------------------------------------------- 2. uplink
saved_sta() {
    command -v uci >/dev/null 2>&1 || return 1
    uci show wireless 2>/dev/null \
        | sed -n "s/^wireless\.\([^.=]*\)\.mode='sta'$/\1/p" | head -n 1
}

use_saved_sta() {
    s=$(saved_sta) || return 1
    [ -n "$s" ] || return 1
    say "Enabling the saved Wi-Fi client profile ($s)..."
    uci -q set "wireless.$s.disabled=0"
    uci -q commit wireless
    wifi reload >/dev/null 2>&1
    return 0
}

wifi_join() {
    ssid=""; pass=""
    if [ -s "$WIFIFILE" ]; then
        ssid=$(sed -n '1p' "$WIFIFILE" | tr -d '\r')
        pass=$(sed -n '2p' "$WIFIFILE" | tr -d '\r')
        say "Wi-Fi credentials from $WIFIFILE (SSID: $ssid)"
    elif ! use_saved_sta; then
        ssid=$(ask "Wi-Fi SSID (2.4 GHz)")
        [ -n "$ssid" ] || { err "No SSID given"; return 1; }
        pass=$(ask "Wi-Fi password (blank if open)")
    fi

    if [ -n "$ssid" ]; then
        if [ -z "$pass" ]; then
            WIFI_CONNECT wlan0cli "$ssid" open NONE ANY >/dev/null 2>&1
        else
            WIFI_CONNECT wlan0cli "$ssid" psk2 "$pass" ANY >/dev/null 2>&1
        fi
    fi

    say "Waiting for an uplink..."
    for i in $(seq 1 20); do
        net_up && return 0
        sleep 2
    done
    # WPA3 APs refuse psk2 and fail to associate silently
    if [ -n "$ssid" ] && [ -n "$pass" ]; then
        say "Retrying as WPA3 (SAE)..."
        WIFI_CONNECT wlan0cli "$ssid" sae "$pass" ANY >/dev/null 2>&1
        for i in $(seq 1 20); do
            net_up && return 0
            sleep 2
        done
    fi
    return 1
}

# ---------------------------------------------------------------- 3. daemon
start_daemon() {
    mkdir -p "$STATE" "$CONF_DIR" || return 1
    "$INIT" enable >/dev/null 2>&1
    if ! pgrep tailscaled >/dev/null 2>&1; then
        "$INIT" start >/dev/null 2>&1
        sleep 3
    fi
    pgrep tailscaled >/dev/null 2>&1 || { err "tailscaled did not start"; return 1; }
    say "tailscaled running."
}

# ---------------------------------------------------------------- 4. firewall
open_firewall() {
    if fw_has_ts; then
        say "Firewall already allows tailscale0."
        return 0
    fi
    command -v uci >/dev/null 2>&1 || { say "No uci - firewall untouched."; return 0; }
    uci add_list firewall.@zone[0].device='tailscale0' >/dev/null 2>&1
    uci commit firewall >/dev/null 2>&1
    "$FW_INIT" reload >/dev/null 2>&1
    say "Firewall: tailscale0 added to the LAN zone (SSH + :1471 reachable on the tailnet)."
}

# ---------------------------------------------------------------- 5. auth
stored_key() {
    if [ -s "$KEYFILE" ]; then
        head -n 1 "$KEYFILE" | tr -d ' \r\n'
    elif [ -f "$CONF" ]; then
        sed -n 's/^AUTH_KEY=//p' "$CONF" | head -n 1 | tr -d ' \r\n'
    fi
}

bring_up() {
    key=$1
    if [ -n "$key" ]; then
        out=$("$TS" up --authkey "$key" --hostname "$host" --accept-dns=false 2>&1); rc=$?
    else
        say "Starting login - a QR code will appear on the screen."
        "$TS" up --hostname "$host" --accept-dns=false >"$TMP/up.log" 2>&1 &
        url=""
        for i in $(seq 1 45); do
            url=$(grep -o 'https://login\.tailscale\.com/a/[A-Za-z0-9]*' "$TMP/up.log" 2>/dev/null | head -n 1)
            [ -n "$url" ] && break
            [ -n "$(ts_ip)" ] && break
            sleep 1
        done
        # re-read once: the daemon can hand out the address before the URL is flushed
        [ -n "$url" ] || url=$(grep -o 'https://login\.tailscale\.com/a/[A-Za-z0-9]*' "$TMP/up.log" 2>/dev/null | head -n 1)
        if [ -n "$url" ]; then
            say "AUTH URL: $url"
            if command -v PROMPT_QR >/dev/null 2>&1; then
                PROMPT_QR "$url" "Scan with your phone to sign in to Tailscale, then press a button"
            else
                ALERT "Open on your phone: $url" 2>/dev/null || true
            fi
        fi
        for i in $(seq 1 90); do
            [ -n "$(ts_ip)" ] && break
            sleep 2
        done
        out=$(cat "$TMP/up.log" 2>/dev/null)
        rc=0
    fi
    return "$rc"
}

say "=== Tailscale Tiny ==="

if ! net_up; then
    say "No uplink yet."
    wifi_join || { err "No internet after joining Wi-Fi"; exit 1; }
    say "Uplink is up."
else
    say "Uplink is already up."
fi

install_bins || exit 1
make_init || { err "Could not write $INIT"; exit 1; }

if [ ! -x "$TS" ] || [ ! -x "$TSD" ]; then
    err "Tailscale binaries are not in place."
    exit 1
fi

start_daemon || exit 1
open_firewall || true

ip=$(ts_ip)
if [ -n "$ip" ]; then
    say "Already authenticated as $ip - nothing to log in to."
else
    key=$(stored_key)
    if [ -n "$key" ]; then
        say "Using the stored auth key."
        host=pager
    else
        host=$(ask "Tailscale hostname [pager]")
        [ -n "$host" ] || host=pager
        if confirm "Paste a Tailscale auth key now? (No = QR login)"; then
            key=$(ask "Auth key (tskey-auth-...)")
            case "$key" in
                "") : ;;
                tskey-*) : ;;
                *) err "That is not a Tailscale auth key"; exit 1 ;;
            esac
        fi
    fi

    if [ -n "$key" ]; then
        say "Bringing Tailscale up with the auth key..."
    fi
    bring_up "$key"
    say "$out"
    [ "${rc:-0}" -eq 0 ] || { err "tailscale up failed"; exit 1; }

    for i in $(seq 1 30); do
        ip=$(ts_ip); [ -n "$ip" ] && break; sleep 2
    done
fi

mkdir -p "$CONF_DIR"
umask 077
cat > "$CONF" <<EOF
AUTO_START=yes
HOSTNAME=${host:-pager}
AUTH_KEY=${key:-}
CONFIGURED_DATE=$(date)
EOF
chmod 600 "$CONF" 2>/dev/null
"$INIT" enable >/dev/null 2>&1

if [ -z "$ip" ]; then
    err "Tailscale is running but has no 100.x address yet - run 'tailscale status'."
    exit 1
fi

say "Tailscale IP:  $ip"
say "SSH:           ssh root@$ip"
say "Virtual Pager: http://$ip:1471/"
ALERT "Tailscale up: $ip - ssh root@$ip" 2>/dev/null || true
printf 'Tailscale IP: %s\nSSH: ssh root@%s\nVirtual Pager: http://%s:1471/\n' "$ip" "$ip" "$ip"
