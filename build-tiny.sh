#!/bin/bash
# Build a feature-trimmed ("tiny") Tailscale for the WiFi Pineapple Pager.
# Target: linux/mipsle softfloat, one combined CLI+daemon binary.
# Output: $OUT/tailscaled  (~18.7 MB vs 41.6 + 34.9 MB for the official pair)
#
# Usage: ./build-tiny.sh [version-tag]     (default v1.106.7)
# Needs: git, a Go toolchain matching the tag's go.mod, internet.
set -euo pipefail

VERSION="${1:-v1.106.7}"
OUT="${OUT:-$PWD/out}"
SRC="${SRC:-$PWD/ts-src}"

# Same minimal feature profile the tiny builds use, minus self-update.
FEATURES="cli,osrouter,nattraversal,portmapper,dns,useroutes,useexitnode,advertiseroutes,advertiseexitnode,ipnbus,health,tailnetlock,bakedroots,unixsocketidentity,iptables,sdnotify,resolved"

if [ ! -d "$SRC" ]; then
    git clone --depth 1 --branch "$VERSION" https://github.com/tailscale/tailscale.git "$SRC"
fi
cd "$SRC"

# featuretags --min turns everything else into ts_omit_* tags; add the
# combined CLI+daemon build tag on top.
TAGS=$( (go run ./cmd/featuretags --min --add="$FEATURES" | tr ',' '\n' | grep -vx ts_include_cli | grep -v '^$'; echo ts_include_cli) | sort -u | paste -sd, -)

VER="${VERSION#v}"
SHA=$(git rev-parse --short=9 HEAD)
export TS_VERSION_LONG="${VER}-t${SHA}"
export TS_VERSION_GIT_HASH="$(git rev-parse HEAD)"
export TS_VERSION_GIT_DATE="$(git log -1 --format=%ct)"

mkdir -p "$OUT"
GOOS=linux GOARCH=mipsle GOMIPS=softfloat CGO_ENABLED=0 TAGS="$TAGS" \
    ./build_dist.sh --strip -o "$OUT/tailscaled" ./cmd/tailscaled

ls -l "$OUT/tailscaled"
file "$OUT/tailscaled" 2>/dev/null || true
