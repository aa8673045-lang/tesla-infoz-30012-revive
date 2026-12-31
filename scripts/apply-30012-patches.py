#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 cos003/tesla-infoz-300.12-mod 的 300.12 补丁（5 组 75 条）校验并打到车机现有副本上。

机制与车机端 mark-apps.sh 一致：
  1) 写入前：逐条读原字节（od），前缀必须等于 old 或已是 new；任一不符 → 整组取消、不动任何文件
  2) 写入：逐条 printf|dd，每写一条立刻回读校验 == new；不符 → 立刻把已写的按逆序还原（rollback）并退出
  3) 全部写完后：bind 挂载 4 个库/程序 → 重启 qtcar / qtcar-vehicle / qtcar-carserver → 全量回读

用法：
  python3 scripts/apply-30012-patches.py --check    # 只读校验
  python3 scripts/apply-30012-patches.py --apply    # 校验 → 逐条写 → 回读 → 挂载 → 重启

补丁表 patches_300_12.json 不随仓库分发，先运行 scripts/fetch-patches.sh 从上游获取。
车机：Tailscale SSH root@tesla-car（环境变量 CAR 可覆盖，如 CAR=root@100.x.x.x）
"""
import argparse, json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
PATCH_JSON = os.path.join(HERE, "patches_300_12.json")
CAR = os.environ.get("CAR", "root@tesla-car")
GROUPS = ["drive-modes-tlssc", "webcam-unlock", "theater-video", "smart-summon-utils", "vent-intro"]

# 逻辑库 -> (副本, 目标, 服务, 权限, 备用副本)
FILES = {
    "libQtCarGUI.so.1.0.0": ("/home/tesla/car-menu/libGUI.patch", "/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0", "qtcar", "644", []),
    "libQtCarVAPI.so.1.0.0": ("/home/tesla/car-menu/libVAPI.patch", "/usr/tesla/UI/lib/libQtCarVAPI.so.1.0.0", "qtcar-vehicle", "644", []),
    "libQtCarUtils.so.1.0.0": ("/home/tesla/car-menu/libUtils.eap.patch", "/usr/tesla/UI/lib/libQtCarUtils.so.1.0.0", "qtcar-vehicle", "644",
                               ["/home/tesla/car-menu/libUtils.patch"]),
    "QtCarServer": ("/home/tesla/car-menu/QtCarServer.patch", "/usr/tesla/UI/bin/QtCarServer", "qtcar-carserver", "755", []),
}
ORIG_PATH = {k: v[1] for k, v in FILES.items()}

PRELUDE = r'''
getb(){ od -An -tx1 -j "$2" -N "$3" "$1" 2>/dev/null | tr -d ' \n'; echo; }
hex2esc(){ echo "$1" | sed 's/../\\x&/g'; }
putb(){ printf '%b' "$(hex2esc "$4")" | dd of="$1" bs=1 seek="$2" conv=notrunc status=none 2>/dev/null; }
'''

def ssh(script, timeout=240):
    cmd = ["ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no", "-o", "ConnectTimeout=12",
           "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", CAR, "sh -s"]
    try:
        p = subprocess.run(cmd, input=script, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"

def load_patches():
    if not os.path.isfile(PATCH_JSON):
        print("!! 缺少补丁表 %s\n   请先运行: bash scripts/fetch-patches.sh（从上游 cos003/tesla-infoz-300.12-mod 获取）" % PATCH_JSON)
        sys.exit(2)
    d = json.load(open(PATCH_JSON, encoding="utf-8"))
    return [p for p in d["patches"] if p["group"] in GROUPS]

def sh_quote(s):
    return "'" + s.replace("'", "'\\''") + "'"

def classify(p, g):
    """g = 读到的 span 字节 hex（小写）。返回 old / already-new / MISMATCH。"""
    old, new = p["old"].lower(), p["new"].lower()
    if not g:
        return "MISMATCH"
    if g[:len(old)] == old:
        return "old"
    if g[:len(new)] == new:
        return "already-new"
    return "MISMATCH"

def build_check(ps):
    lines = ["echo __BEGIN__", PRELUDE]
    for i, p in enumerate(ps):
        copy = FILES[p["file"]][0]
        lo = len(bytes.fromhex(p["old"])); ln = len(bytes.fromhex(p["new"]))
        span = max(lo, ln)
        orig = ORIG_PATH[p["file"]]
        lines.append("c=%s; [ -f \"$c\" ] || c=%s; printf '%%s|%%s|%%s|%%s|%%s|' %d %s %s %s %d; getb \"$c\" %d %d" % (
            copy, orig, i, p["group"], p["file"], hex(p["off"]), span, p["off"], span))
    lines.append("echo __END__")
    return "\n".join(lines)

def do_check(ps):
    rc, out, err = ssh(build_check(ps))
    if rc != 0 or "__BEGIN__" not in out:
        print("!! 车机不可达或读取失败：", (err or out)[-300:])
        return None, None
    body = out.split("__BEGIN__", 1)[-1].split("__END__", 1)[0]
    got = {}
    for line in body.strip().splitlines():
        parts = [x.strip() for x in line.split("|")]
        if len(parts) >= 6 and parts[0].isdigit():
            got[int(parts[0])] = parts[5].lower()
    summary, problems = {}, []
    for i, p in enumerate(ps):
        g = got.get(i, "")
        st = classify(p, g)
        if st == "MISMATCH":
            problems.append((i, p, g))
        summary.setdefault(p["group"], {"old": 0, "already-new": 0, "MISMATCH": 0})[st] += 1
    for g, s in summary.items():
        print("  %-20s old=%-3d already-new=%-3d MISMATCH=%-3d" % (g, s["old"], s["already-new"], s["MISMATCH"]))
    if problems:
        print("!! 有 %d 条字节与预期不符（不会写入任何字节）：" % len(problems))
        for i, p, g in problems[:10]:
            print("   #%d %s %s @%s 期望 old=%s / new=%s，实得 %s | %s" % (
                i, p["group"], p["file"], hex(p["off"]), p["old"][:16], p["new"][:16], g[:16] or "(空)", p.get("label", "")[:44]))
    return got, problems

def build_apply(ps, got, stamp):
    """车机端脚本：逐条 od 校验 → dd 写 → 回读 → 失败逆序回滚 → 挂载 → 重启。"""
    L = []
    L.append("export PATH=/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin:$PATH")
    L.append("STAMP=%s" % stamp)
    L.append("RB=/tmp/.p300_rollback.$$")
    L.append(": > $RB")
    L.append(PRELUDE)
    L.append("mkdir -p /home/tesla/car-menu")
    for f, (copy, target, svc, mode, alts) in FILES.items():
        L.append("[ -f %s ] && cp -f %s %s.bak.$STAMP 2>/dev/null || true" % (copy, copy, copy))
    L.append("[ -e /sys/kernel/security/xpin/enforce ] && echo 0 > /sys/kernel/security/xpin/enforce || true")
    for f, (copy, target, svc, mode, alts) in FILES.items():
        if alts:
            L.append("if [ ! -f %s ]; then for a in %s; do [ -f \"$a\" ] && cp -f \"$a\" %s && chmod %s %s && break; done; fi" % (
                copy, " ".join(alts), copy, mode, copy))
        else:
            L.append("if [ ! -f %s ]; then cp -f %s %s && chmod %s %s; fi" % (copy, ORIG_PATH[f], copy, mode, copy))
    # 逐条写入函数：先看是否已是 new；否则前缀必须等于 old；写后立即回读 == new；失败当场还原该条
    L.append("write_one(){")
    L.append("  id=$1; c=$2; o=$3; old=$4; new=$5")
    L.append("  lo=${#old}; ln=${#new}; lob=$((lo/2)); lnb=$((ln/2)); if [ $lnb -gt $lob ]; then spanb=$lnb; else spanb=$lob; fi")
    L.append("  g=$(getb \"$c\" \"$o\" \"$spanb\")")
    L.append("  newp=$(printf '%s' \"$g\" | cut -c1-$ln)")
    L.append("  if [ \"$newp\" = \"$new\" ]; then echo \"SKIP $id already-new\"; return 0; fi")
    L.append("  oldp=$(printf '%s' \"$g\" | cut -c1-$lo)")
    L.append("  if [ \"$oldp\" != \"$old\" ]; then echo \"FAIL $id old-mismatch got=$g\"; return 1; fi")
    L.append("  putb \"$c\" \"$o\" \"$lnb\" \"$new\"")
    L.append("  g2=$(getb \"$c\" \"$o\" \"$lnb\")")
    L.append("  if [ \"$g2\" != \"$new\" ]; then echo \"FAIL $id verify got=$g2\"; putb \"$c\" \"$o\" \"$spanb\" \"$g\"; return 1; fi")
    L.append("  echo \"$c|$o|$spanb|$g\" >> $RB")
    L.append("  echo \"OK $id\"; return 0")
    L.append("}")
    L.append("rollback(){")
    L.append("  echo \"ROLLBACK begin ($(wc -l < $RB) sites)\"")
    L.append("  awk '{l[NR]=$0} END{for(i=NR;i>0;i--) print l[i]}' $RB | while IFS='|' read -r c o l old; do putb \"$c\" \"$o\" \"$l\" \"$old\"; echo \"  restored $c@$o\"; done")
    L.append("  echo \"ROLLBACK done\"")
    L.append("}")
    L.append("sv stop qtcar-carserver 2>/dev/null || true")
    L.append("FAILED=0")
    for i, p in enumerate(ps):
        if classify(p, got.get(i, "")) == "already-new":
            continue
        copy = FILES[p["file"]][0]
        L.append("write_one %s %s %d %s %s || FAILED=1" % (
            sh_quote("%s#%d" % (p["group"], i)), copy, p["off"], p["old"].lower(), p["new"].lower()))
        L.append("[ $FAILED = 0 ] || break")
    L.append("if [ $FAILED != 0 ]; then rollback; echo APPLY_ABORTED; rm -f $RB; exit 9; fi")
    L.append("echo WRITE_OK")
    for f, (copy, target, svc, mode, alts) in FILES.items():
        L.append(
            "I=$(stat -c '%%d:%%i' %(t)s 2>/dev/null); J=$(stat -c '%%d:%%i' %(c)s 2>/dev/null); "
            "if awk -v t=%(t)s '$2==t' /proc/mounts 2>/dev/null | grep -q . && [ -n \"$I\" ] && [ \"$I\" = \"$J\" ]; then echo \"mount-skip %(f)s\"; else "
            "if awk -v t=%(t)s '$2==t' /proc/mounts 2>/dev/null | grep -q .; then i=0; while [ $i -lt 8 ] && [ \"$(awk -v t=%(t)s '$2==t' /proc/mounts 2>/dev/null | wc -l | tr -d ' ')\" != 0 ]; do umount %(t)s 2>/dev/null || umount -l %(t)s 2>/dev/null; sleep 1; i=$((i+1)); done; fi; "
            "if mount --bind %(c)s %(t)s && mount -o remount,bind,exec,nosuid,nodev %(t)s; then echo \"mount-ok %(f)s\"; else umount %(t)s 2>/dev/null; echo \"mount-FAIL %(f)s\"; fi; fi"
            % {"t": target, "c": copy, "f": f})
    L.append("sv restart qtcar 2>/dev/null || sv start qtcar 2>/dev/null || true")
    L.append("sv restart qtcar-vehicle 2>/dev/null || sv start qtcar-vehicle 2>/dev/null || true")
    L.append("sv restart qtcar-carserver 2>/dev/null || sv start qtcar-carserver 2>/dev/null || true")
    L.append("sleep 3")
    L.append("rm -f $RB")
    L.append("echo APPLY_DONE")
    return "\n".join(L)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--apply", action="store_true")
    a = ap.parse_args()
    ps = load_patches()
    print("目标补丁：%d 条（%s）" % (len(ps), ", ".join(GROUPS)))
    got, problems = do_check(ps)
    if got is None:
        return 2
    if not a.apply:
        return 1 if problems else 0
    if problems:
        print("!! 校验不通过，已中止，未写入任何字节")
        return 1
    stamp = time.strftime("%Y%m%d%H%M%S")
    rc, out, err = ssh(build_apply(ps, got, stamp), timeout=300)
    for line in out.splitlines():
        if line.startswith(("OK ", "SKIP ", "FAIL ", "ROLLBACK", "  restored", "WRITE_OK", "mount-", "APPLY_")):
            print(line)
    if err.strip():
        print("stderr:", err.strip()[-300:])
    if "APPLY_ABORTED" in out:
        print("!! 写入失败，已回滚（见上方 ROLLBACK），未挂载、未重启")
        return 4
    if rc != 0 or "APPLY_DONE" not in out:
        print("!! apply 异常：", (err or out)[-400:])
        return 3
    time.sleep(4)
    print("== 写入后全量回读 ==")
    got2, prob2 = do_check(ps)
    if prob2:
        print("!! 回读发现不一致：", len(prob2))
        return 5
    print("全部 75 条回读一致 ✔")
    return 0

if __name__ == "__main__":
    sys.exit(main())
