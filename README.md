# Tailscale Tiny — WiFi Pineapple Pager payload

One payload puts the Pager on your Tailscale tailnet and keeps it there. Run it
from the Pager UI (or over SSH) and it installs Tailscale — the small
feature-trimmed ("tiny") build when one is staged, otherwise the official
package — gets a Wi-Fi uplink, starts the daemon with boot persistence, opens
the firewall for `tailscale0`, logs the node in (stored key, pasted key, or a
QR code you scan), and prints the `100.x` address for SSH and the Virtual Pager UI.

Same idea as the `tailscale_*` payloads in the library, in a single script:
nothing to run second, and re-running is safe.

## What it does

1. **Binaries** — a staged tiny build (`/mmc/tailscale/tailscale-tiny*`, see
   `build-tiny.sh`) wins; else a staged `tailscale_<version>_mipsle.tgz`;
   else it downloads the latest `mipsle` build from `pkgs.tailscale.com`.
   Everything installs to `/mmc/tailscale/bin` and is symlinked into
   `/usr/sbin`.
2. **Uplink** — if the Pager has no internet: Wi-Fi credentials from
   `/mmc/tailscale/wifi` (line 1 SSID, line 2 password), else a saved client
   (`sta`) profile, else asks on screen. `WIFI_CONNECT` is tried as `psk2`,
   then retried as `sae` for WPA3 networks. 2.4 GHz only.
3. **Daemon** — writes `/etc/init.d/tailscaled` (procd respawn, `START=99`) if
   it is missing, enables it, starts it. State lives in `/root/.tailscale`.
4. **Firewall** — adds `tailscale0` to the LAN firewall zone with `uci` and
   reloads. Without this the tunnel is up but SSH and `:1471` are unreachable.
5. **Auth** — an existing login is detected and kept. Otherwise it uses a
   stored auth key, or asks for a hostname and whether to paste an auth key;
   if not, it runs `tailscale up`, shows the
   `https://login.tailscale.com/a/...` link as a QR code with `PROMPT_QR`
   (falls back to `ALERT` if the firmware lacks the command) and waits up to
   three minutes for the `100.x` address.
6. **Report** — prints `Tailscale IP`, `ssh root@<ip>` and
   `http://<ip>:1471/`.

## The tiny build

`build-tiny.sh` cross-compiles one binary from upstream Tailscale source
(linux/mipsle, softfloat): ~18.7 MB against 41.6 + 34.9 MB for the official
pair. The feature set is trimmed with upstream's `featuretags` to what a Pager
needs — no Serve, Funnel, Taildrop, netstack or Tailscale SSH. That matters on
the Pager's small CPU and flash: with the full build the box sat at load ~4.4
and SSH over the tunnel timed out in the banner exchange; with the tiny build
load was ~2.9 and SSH worked.

Stage the binary on the device and the payload installs it instead of the
official package:

```sh
scp out/tailscaled root@172.16.52.1:/mmc/tailscale/tailscale-tiny_1.106.7_linux_mipsle_softfloat
```

Any `/mmc/tailscale/tailscale-tiny*` file is picked up. Without one, the
payload falls back to a staged `tailscale_<ver>_mipsle.tgz` or downloads the
official build.

## Usage

Copy the payload to the Pager over its USB link (`ssh root@172.16.52.1`):

```sh
./deploy.sh            # payload + chmod +x
# or manually:
scp payload.sh root@172.16.52.1:/root/payloads/user/remote_access/tailscale_tiny/
ssh root@172.16.52.1 'chmod +x /root/payloads/user/remote_access/tailscale_tiny/payload.sh'
```

Then on the Pager: **Payloads → Remote Access → Tailscale Tiny**.

Over SSH, `payload.sh --check` prints the current state (`tailscale`,
`tailscaled`, `init`, `uplink`, `daemon`, `firewall`, `key`, `config`, `ip`)
and changes nothing.

## Staging files

Both optional, both on the device only (never in this repo), both mode 600.

**Auth key** — skips every prompt:

```sh
ssh root@172.16.52.1 'mkdir -p /mmc/tailscale && umask 077 && cat > /mmc/tailscale/authkey'
# paste the tskey-auth-... line, Ctrl-D
```

Without a file the key is read from `/etc/tailscale/config` (`AUTH_KEY=`) after
the first successful run, so the node reconnects at boot without input.

**Wi-Fi** — line 1 SSID, line 2 password:

```sh
ssh root@172.16.52.1 'umask 077 && printf "%s\n%s\n" "SSID" "PASSWORD" > /mmc/tailscale/wifi'
```

## Notes

- `--accept-dns=false`: the Pager's DNS is left alone (no MagicDNS).
- The firewall rule puts `tailscale0` in the LAN zone, so every device on
  your tailnet can reach root SSH and the Virtual Pager UI on this node —
  restrict with Tailscale ACLs if the tailnet is shared.
- Plain dropbear `ssh root@<ip>` over the tailnet is the SSH path. The
  payload does not enable Tailscale SSH (`--ssh`), so it also works with
  builds that have the SSH server feature compiled out.
- A stale `AUTH_KEY` (single-use key that was already consumed) falls back to
  the prompt path only if the file is removed — a re-run with an existing
  login does nothing.
- Tested on the Pager (OpenWrt 24.10.1, `mipsle`) with the official
  Tailscale 1.104.5 build and a 1.106.7 feature-trimmed build.

## Files

| Path | What |
|---|---|
| `payload.sh` | the payload |
| `build-tiny.sh` | cross-compile the tiny Tailscale binary (mipsle, softfloat) |
| `deploy.sh` | USB deploy + `chmod +x` |
| `tests/harness.sh` | off-device proof: fake device root, stub UI commands, fake package and stub `tailscale`; 45 assertions |
| `.github/workflows/ci.yml` | `bash -n` + harness on push/PR |

Test: `bash tests/harness.sh` → `ALL CHECKS PASSED` (no device needed).

## Legal

For authorized auditing and security testing only. You are responsible for
complying with the laws of your jurisdiction.
