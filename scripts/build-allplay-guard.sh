#!/bin/bash
# 构建 PlaidBox L4 后台服务包 revive.allplay-guard（tpkg type: service）
# 产物：dist/revive.allplay-guard-<ver>.tpkg.tar.gz
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
VER="${1:-1.0.0}"
OUT="$(cd "$HERE/.." && pwd)/dist"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PKG="$TMP/revive.allplay-guard"
mkdir -p "$PKG/service" "$OUT"

cat > "$PKG/tpkg.json" <<EOF
{
  "schema": "tesla-tpkg/v2",
  "app_id": "revive.allplay-guard",
  "name": "AllPlay 休眠守护",
  "summary": "让 AllPlay 无线 CarPlay 在车机休眠/唤醒/重启后自动恢复",
  "category": "tools",
  "type": "service",
  "version": "${VER}",
  "permission_level": "L4",
  "permissions": [
    "host.root_exec",
    "host.companion_service",
    "fs.persistent_rw"
  ],
  "surfaces": [],
  "switch_meta": {
    "title": "AllPlay 休眠守护",
    "subtitle_on": "守护运行中",
    "subtitle_off": "守护已暂停",
    "default_enabled": true
  },
  "runtime": {
    "allow_in_drive": true,
    "network_mode": "none",
    "allowed_domains": [],
    "cgroup_memory_mb": 128
  },
  "compatibility": {
    "platforms": ["infoz", "ice"],
    "fw_min": "2024.14",
    "fw_max": "",
    "min_chromium": 110,
    "vehicles": ["3", "y", "s", "x", "ct"],
    "orientations": ["landscape", "portrait"]
  },
  "changelog": "v${VER}: 守护 AllPlay runit 链接（含休眠 sentry 等模式）、重启后自动解包、配对状态持久化、系统就绪后自动拉起"
}
EOF

cat > "$PKG/service/run" <<'EOF'
#!/bin/bash
# PlaidBox companion service entry for revive.allplay-guard.
exec 6>&- 7>&- 8>&- 9>&- 2>/dev/null || true
APP_ID="revive.allplay-guard"
SVC_DIR="/run/appstore/services/${APP_ID}"
mkdir -p "$SVC_DIR"
echo $$ > "$SVC_DIR/service.pid"
exec /bin/bash /home/tesla/allplay-guard.sh
EOF
chmod 755 "$PKG/service/run"

COPYFILE_DISABLE=1 tar -C "$TMP" -czf "$OUT/revive.allplay-guard-${VER}.tpkg.tar.gz" revive.allplay-guard
echo "built: $OUT/revive.allplay-guard-${VER}.tpkg.tar.gz"
