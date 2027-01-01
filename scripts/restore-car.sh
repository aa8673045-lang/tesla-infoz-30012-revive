#!/bin/bash
# 车机重启后一键恢复：Tailscale SSH → EAP / otahide / AllPlay
# 用法：
#   bash scripts/restore-car.sh          # 执行恢复
#   bash scripts/restore-car.sh --check  # 只检查状态，不改动
# 前提：车机已联网并已连上 Tailscale（ssh root@<车机Tailscale IP或MagicDNS名> 可直接进）
# 用法前请按需设置环境变量：CAR_IP（默认 tesla-car）、ROOTSSH_SCRIPTS（RootSSH.app 脚本目录）
set -u

CAR_IP="${CAR_IP:-tesla-car}"
CAR="root@$CAR_IP"
SCRIPTS="${ROOTSSH_SCRIPTS:-/Applications/RootSSH.app/Contents/Resources/scripts}"
PROXY_PORT=2200
CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

say() { echo "[$(date +%H:%M:%S)] $*"; }
carcmd() { ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=10 -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$CAR" "$@"; }

# ---------- 0. 连通性 ----------
if ! carcmd 'echo ok' >/dev/null 2>&1; then
  echo "!! 车机不可达：确认车机已联网且在 Tailscale 里 online。"
  echo "   若不在线：到车机上打开 Tailscale 应用把开关打开，或插一次 U 盘（run.sh 的 ts_try 会自动接入）。"
  exit 1
fi
say "车机可达：$CAR"

# ---------- 1. 本机 2200 代理（RootSSH 的 eap_mod / car_patch 固定连 127.0.0.1:2200）----------
ensure_proxy() {
  nc -z 127.0.0.1 "$PROXY_PORT" 2>/dev/null && return 0
  python3 - "$CAR_IP" "$PROXY_PORT" >/dev/null 2>&1 <<'PY' &
import asyncio, sys
host, port = sys.argv[1], int(sys.argv[2])
async def pipe(r, w):
    try:
        while True:
            d = await r.read(65536)
            if not d: break
            w.write(d); await w.drain()
    except Exception: pass
    finally:
        try: w.close()
        except Exception: pass
async def handle(cr, cw):
    try:
        sr, sw = await asyncio.open_connection(host, 22)
    except Exception:
        cw.close(); return
    await asyncio.gather(pipe(cr, sw), pipe(sr, cw))
async def main():
    s = await asyncio.start_server(handle, '127.0.0.1', port)
    async with s: await s.serve_forever()
asyncio.run(main())
PY
  disown 2>/dev/null || true
  sleep 1
  nc -z 127.0.0.1 "$PROXY_PORT" 2>/dev/null
}
# 没有 ~/.ssh/config 时补一个（只对 127.0.0.1 开连接复用，加速 car_patch 的多轮 ssh）
if [ ! -f "$HOME/.ssh/config" ] && [ -d "$HOME/.ssh" ]; then
  cat > "$HOME/.ssh/config" <<'EOF'
Host 127.0.0.1
  ControlMaster auto
  ControlPath /tmp/tsh_car_2200.sock
  ControlPersist 10m
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
EOF
  chmod 600 "$HOME/.ssh/config"
fi

# ---------- 检查模式 ----------
if [ "$CHECK" = 1 ]; then
  say "== 状态检查 =="
  carcmd 'echo "VAPI_autopilot=$(/usr/local/bin/lv VAPI_autopilot 2>/dev/null)"'
  carcmd 'echo "keepalive=$(ps aux 2>/dev/null | grep -c "[e]ap-keepalive")  gui_mounts=$(grep -c libQtCarGUI /proc/mounts)  utils_mounts=$(grep -c libQtCarUtils /proc/mounts)"'
  carcmd 'echo "allplay=$(ps aux 2>/dev/null | grep -c "[a]llplay-rootd")  tailscaled=$(ps aux 2>/dev/null | grep -c "[t]ailscaled")  appstore=$(ps aux 2>/dev/null | grep -c "[a]ppstore-daemon")"'
  carcmd 'echo "patched_mounts=$(grep -cE "libQtCarGUI|libQtCarVAPI|libQtCarUtils|QtCarServer" /proc/self/mountinfo)  autoshift=$(/usr/local/bin/lv GUI_autoshiftDR 2>/dev/null)  cam=$(/usr/local/bin/lv GUI_mobileCameraAccessEnabled 2>/dev/null)"'
  carcmd 'echo "allplay_tmp=$(ls -d /tmp/allplay-tesla 2>/dev/null || echo missing)  deploy_tar=$(ls /home/tesla/car-menu/allplay-tesla-deploy.tar.gz 2>/dev/null || echo missing)"'
  carcmd 'echo "allplay_sv=$(sv status /run/allplay-tesla/sv/allplay 2>&1 | head -1 | cut -d: -f1)  guard=$(p=$(cat /run/appstore/services/revive.allplay-guard/service.pid 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null && echo running || echo down)  phone_persist=$(grep -c " /tmp/allplay-tesla/phone-state " /proc/self/mountinfo)  modes_allplay=$(for d in /run/appstore/run-modes/*/; do [ -L "$d/allplay" ] && echo -n Y; done | wc -c | tr -d " ")/9"'
  /Applications/Tailscale.app/Contents/MacOS/tailscale status 2>/dev/null | grep -i tesla-car || true
  exit 0
fi

# ---------- 2. EAP 无模块 ----------
say "== [1/4] EAP 无模块 =="
ensure_proxy || { echo "!! 2200 代理启动失败"; exit 1; }
( cd "$SCRIPTS" && python3 eap_mod.py --apply 2>&1 | tail -1 )
sleep 12
( cd "$SCRIPTS" && python3 eap_mod.py --status 2>&1 | tail -1 | cut -c1-260 )

# ---------- 3. otahide（屏蔽 OTA / 更新弹窗）----------
say "== [2/4] otahide =="
if carcmd 'grep -q " /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0 " /proc/mounts' 2>/dev/null; then
  say "libQtCarGUI 已挂载补丁副本，跳过"
else
  # 重启后 /usr 下是原厂库：先备份旧副本，再用原厂库重建干净副本（避免旧副本已是补丁字节导致 apply 中止）
  carcmd 'cp -f /home/tesla/car-menu/libGUI.patch /home/tesla/car-menu/libGUI.patch.bak 2>/dev/null; cp -f /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0 /home/tesla/car-menu/libGUI.patch && chmod 644 /home/tesla/car-menu/libGUI.patch'
  ( cd "$SCRIPTS" && python3 car_patch.py --apply --id otahide 2>&1 | tail -1 | cut -c1-400 )
fi
( cd "$SCRIPTS" && python3 car_patch.py --status --id otahide 2>&1 | tail -1 | cut -c1-240 )

# ---------- 4. 300.12 功能补丁 75 条（cos003 移植：drive-modes/webcam/theater/summon/vent）----------
say "== [3/4] 300.12 补丁 75 条（需先 bash scripts/fetch-patches.sh 获取补丁表）=="
HERE="$(cd "$(dirname "$0")" && pwd)"
( python3 "$HERE/apply-30012-patches.py" --apply 2>&1 | tail -8 )
# 配套数据值 / 远程录像标志文件（同 mark-apps.sh 的 autoshift / livecam-car）
carcmd 'export PATH=/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin:$PATH; sdv GUI_autoshiftDR true; sdv VAPI_smartShiftStatus Enabled; mkdir -p /tmp/dashcam; printf "\n" > /tmp/dashcam/remote_dashcam_enabled; printf "\n" > /tmp/dashcam/remote_photobooth_enabled; chmod 770 /tmp/dashcam/remote_dashcam_enabled /tmp/dashcam/remote_photobooth_enabled; chown tesla:tesla /tmp/dashcam/remote_dashcam_enabled /tmp/dashcam/remote_photobooth_enabled 2>/dev/null; for k in FEATURE_CamViewerServiceEnabled GUI_CamViewerServiceEnabled GUI_mobileCameraAccessEnabled GUI_mobileAccessEnabled FEATURE_webcamEnabled; do sdv "$k" true; done'

# ---------- 5. AllPlay 无线 CarPlay（守护 revive.allplay-guard 会自动补链/解包/拉起）----------
say "== [4/4] AllPlay =="
# 先确保 PlaidBox 的 L4 守护服务在跑（它会自动：解包 → 补 allplay 链接 → 就绪后 restart_media.sh）
carcmd 'p=$(cat /run/appstore/services/revive.allplay-guard/service.pid 2>/dev/null); if [ -z "$p" ] || ! kill -0 "$p" 2>/dev/null; then bash /opt/games/usr/appstore/bin/appstore-ctl.sh sync 2>&1 | tail -2; sleep 3; fi'
# 守护 10s 内会拉起；若还没起（如守护未装），退回手动 restart_media.sh
carcmd 'sleep 12; if ! sv status /run/allplay-tesla/sv/allplay 2>/dev/null | grep -q "^run:"; then if [ ! -f /tmp/allplay-tesla/restart_media.sh ]; then cd /tmp && tar xzf /home/tesla/car-menu/allplay-tesla-deploy.tar.gz; fi; sh /tmp/allplay-tesla/restart_media.sh 2>&1 | tail -3; fi'

# ---------- 6. 收尾核对 ----------
sleep 6
say "== 恢复后核对 =="
carcmd 'echo "VAPI_autopilot=$(/usr/local/bin/lv VAPI_autopilot 2>/dev/null)"'
carcmd 'echo "patched_mounts=$(grep -cE "libQtCarGUI|libQtCarVAPI|libQtCarUtils|QtCarServer" /proc/self/mountinfo)  allplay=$(ps aux 2>/dev/null | grep -c "[a]llplay-rootd")  tailscaled=$(ps aux 2>/dev/null | grep -c "[t]ailscaled")"'
carcmd 'echo "allplay_sv=$(sv status /run/allplay-tesla/sv/allplay 2>&1 | head -1)  guard=$(p=$(cat /run/appstore/services/revive.allplay-guard/service.pid 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null && echo running || echo down)"'
say "完成。AllPlay 配对状态已由守护持久化到 /home/tesla/allplay-state/phone-state，重启后无需重新配对（若状态异常再到车机 AllPlay 设置里重新配对）。"
