#!/bin/bash
# 从上游 cos003/tesla-infoz-300.12-mod 获取 300.12 补丁表到 scripts/patches_300_12.json
# 补丁表版权归上游作者所有，本仓库不直接分发，只提供下载脚本。
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
URL="https://raw.githubusercontent.com/cos003/tesla-infoz-300.12-mod/main/patched_300_12/patches_300_12.json"
OUT="$HERE/patches_300_12.json"
EXPECT="32563a32d52401362f75cb6a74ef048ee75621b46ae264408eedff14c7ceedc9"

echo "下载 $URL"
curl -fsSL --retry 3 -m 60 "$URL" -o "$OUT.tmp"
GOT="$(shasum -a 256 "$OUT.tmp" | awk '{print $1}')"
if [ "$GOT" != "$EXPECT" ]; then
  echo "!! sha256 不一致：$GOT（期望 $EXPECT）"
  echo "   上游可能已更新，确认后手动重命名：mv $OUT.tmp $OUT"
  exit 1
fi
mv -f "$OUT.tmp" "$OUT"
echo "OK: $OUT ($(wc -c < "$OUT") 字节, sha256 校验通过)"
