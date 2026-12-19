#!/bin/bash
# Deploy tailscale_tiny to the Pager over its USB link (172.16.52.1).
# Usage: ./deploy.sh [staged-package.tgz]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
host=172.16.52.1
dst=/root/payloads/user/remote_access/tailscale_tiny
pkg=${1:-}

ssh -o ConnectTimeout=6 root@"$host" 'echo ok' >/dev/null 2>&1 \
    || { echo "No SSH to $host - plug the Pager in and confirm it is awake." >&2; exit 1; }

ssh root@"$host" "mkdir -p $dst /mmc/tailscale"
scp -q "$here/payload.sh" "$here/README.md" root@"$host":"$dst"/
ssh root@"$host" "chmod +x $dst/payload.sh"

if [ -n "$pkg" ] && [ -f "$pkg" ]; then
    scp -q "$pkg" root@"$host":/mmc/tailscale/
    ssh root@"$host" "ls -l /mmc/tailscale/$(basename "$pkg")"
else
    echo "No staged package given - the payload will download it over the uplink." >&2
fi

ssh root@"$host" "ls -l $dst && $dst/payload.sh --check"
