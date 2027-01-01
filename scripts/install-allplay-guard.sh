#!/bin/bash
# 把 AllPlay 休眠守护装到车机（Mac 端执行，通过 Tailscale SSH）
# 用法：CAR_IP=tesla-car bash scripts/install-allplay-guard.sh
#   CAR_IP 默认 tesla-car（MagicDNS），也可填车机 100.x IP
set -euo pipefail
CAR_IP="${CAR_IP:-tesla-car}"
CAR="root@$CAR_IP"
HERE="$(cd "$(dirname "$0")" && pwd)"
SSH="ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
SCP="scp -O -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"

bash "$HERE/build-allplay-guard.sh" >/dev/null
TGZ="$(ls -t "$HERE/../dist"/revive.allplay-guard-*.tpkg.tar.gz | head -1)"
BASE="$(basename "$TGZ")"

$SCP "$HERE/allplay-guard.sh" "$CAR:/home/tesla/allplay-guard.sh"
$SCP "$TGZ" "$CAR:/tmp/$BASE"
$SSH "$CAR" "chmod 755 /home/tesla/allplay-guard.sh; bash /opt/games/usr/appstore/bin/appstore-ctl.sh install-archive /tmp/$BASE L4 true | tail -8; rm -f /tmp/$BASE"
echo "done. 用 CAR_IP=$CAR_IP bash scripts/restore-car.sh --check 验证 guard=running / modes_allplay=9/9"
