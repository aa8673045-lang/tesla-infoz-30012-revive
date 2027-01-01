# 车机（tesla-car · 2026.26.300.12）恢复手册

> 适用：AMD 车机，固件 2026.26.300.12（CN）。目标：车机重启 / 失效后，从 Mac 通过 Tailscale SSH 快速恢复 EAP、otahide、AllPlay 无线 CarPlay。
> 一键脚本：`bash scripts/restore-car.sh`（只检查：`bash scripts/restore-car.sh --check`）

---

## 1. 连接方式

| 项 | 值 |
|---|---|
| Mac 的 Tailscale IP | `100.x.x.x`（在 Mac 上 `tailscale ip -4` 查看） |
| 车机 Tailscale 名称 / IP | `tesla-car` / `100.x.x.y`（示例，按你的 tailnet 实际为准） |
| SSH 登录 | 在 Mac 上 `ssh root@<车机IP>`（或 `ssh root@tesla-car`，需 MagicDNS），Tailscale SSH 直接给 root，无需密钥 |
| 车机 Tailscale 应用 | PlaidBox `tailscale.vpn` v1.0.1，配置在 `/opt/games/var/WebApp.tailscale.vpn/config.json`（hostname `tesla-car`、`enable_ssh: true`） |
| 当前链路 | 经 DERP 中继（lax），非直连，延迟约 0.5–1s，能用 |

> 注意：Mac 上 Tailscale 必须由系统登录项/用户手动启动，**不要让 agent 从后台 shell `open -a Tailscale`**（会继承 WorkBuddy 进程组导致扩展沙箱初始化崩溃，VPN 卡死需重启 Mac）。

车机 Tailscale 不在线时的办法：
1. 在车机上打开 **Tailscale** 应用，把开关打开（若显示“待手机扫码”，用手机相机扫车屏二维码 → 浏览器登录你的 Tailscale 账号即可，不用装 App）；或
2. 插一次 autoinstall U 盘：`run.sh` 的 `installed.done` 分支会执行 `ts_try`，用内置 AuthKey 自动接入（AuthKey 以 base64 写在 `tua/Tesla-USB-Maker-macOS/payload/tesla-autoinstall/run.sh` 的 `TS_UP_B64`，可复用、非临时、2027-03-30 到期）。首次装完时车机网络未就绪，`ts_try` 可能 32 秒内没连上而跳过，之后重插即可。

---

## 2. 车机重启后：哪些保留、哪些会丢

| 内容 | 位置 | 重启后 |
|---|---|---|
| Tailscale 状态/配置 | `/opt/games/var/WebApp.tailscale.vpn/` | **保留**（PlaidBox 自启后 tailscale.vpn 服务应自动起） |
| PlaidBox 商店 + 已装应用 | `/opt/games/usr/appstore/`（tailscale.vpn / tesla.toolbox / root.cockpit / zerotier.one） | **保留**，自启 |
| EAP 文件与 keepalive 脚本 | `/home/thirdparty/eap-patch/`、`/home/tesla/fixip.sh` 钩子 | **保留**，但 `libQtCarUtils` 的 bind-mount 失效 → VAPI 回 Basic，需重跑 `eap_mod.py --apply` |
| otahide 补丁副本 | `/home/tesla/car-menu/libGUI.patch` | **保留**，但 bind-mount 失效 → 需重跑 `car_patch.py --apply --id otahide` |
| AllPlay 部署包 | `/home/tesla/car-menu/allplay-tesla-deploy.tar.gz`（已从 core.tar.gz 预提取，含 300.12 构建 + 自备 MFi identity） | **保留**，但 `/tmp/allplay-tesla` 被清空 → 需解压 + `restart_media.sh` |
| 300.12 补丁副本 | `/home/tesla/car-menu/libGUI.patch`、`libVAPI.patch`、`libUtils.eap.patch`、`QtCarServer.patch` | **保留**（字节已写入），但 bind 挂载失效 → 重跑 `apply-30012-patches.py --apply` 即可（已是新字节会跳过写入只挂载） |
| AllPlay 配对状态 | `/tmp/allplay-tesla/phone-state/` | **丢失** → 需重新配对 |
| `/var/car-menu/*`、`/tmp/*` | tmpfs | 丢失（autorestore 每次插 U 盘会用 `/var/car-menu` 原厂副本重新挂载，**会覆盖 EAP/otahide**，所以重启后不要先插 U 盘） |

---

## 3. 一键恢复

```bash
cd <本仓库目录>
bash artifacts/restore-car.sh --check   # 先看状态
bash artifacts/restore-car.sh           # 执行恢复
```

脚本做的事（按顺序，幂等）：
1. 检查 `ssh root@<车机IP>` 可达；不可达则提示先去车机打开 Tailscale。
2. 确保本机 `127.0.0.1:2200 → 车机:22` 的 python TCP 代理在跑，并在缺省时写 `~/.ssh/config`（Host 127.0.0.1 开 ControlMaster，路径 `/tmp/tsh_car_2200.sock`）。
3. `python3 eap_mod.py --apply`（在 `/Applications/RootSSH.app/Contents/Resources/scripts/` 下执行）。
4. otahide：若 `libQtCarGUI.so.1.0.0` 未挂载 → 备份旧副本、用原厂库重建 `/home/tesla/car-menu/libGUI.patch` → `python3 car_patch.py --apply --id otahide`。
5. **300.12 功能补丁 75 条**：`python3 scripts/apply-30012-patches.py --apply`（逐条校验/写入/回读/失败回滚 → 挂载 4 个文件 → 重启 3 个服务），随后设置数据值（`GUI_autoshiftDR=true`、`VAPI_smartShiftStatus=Enabled`、摄像头 5 个开关 true）并创建 `/tmp/dashcam/remote_dashcam_enabled`、`remote_photobooth_enabled`。
6. AllPlay：`/tmp/allplay-tesla` 不在则 `cd /tmp && tar xzf /home/tesla/car-menu/allplay-tesla-deploy.tar.gz`，然后 `sh /tmp/allplay-tesla/restart_media.sh`。
7. 回读 `VAPI_autopilot`、挂载数（应为 4）、进程数。

> 三个步骤都会重启 QtCar（屏幕会闪/黑几秒，属正常）。建议顺序就是 EAP → otahide → AllPlay。

---

## 3.5 300.12 功能补丁（75 条，cos003 移植表）

来源：`cos003/tesla-infoz-300.12-mod`（2026-12-30，未实车验证；按 300.12 `.dynsym` 重定位），补丁表存于 `scripts/patches_300_12.json`，写入工具 `scripts/apply-30012-patches.py`（`--check` 只读 / `--apply` 写入）。

| 组 | 条数 | 作用 | 落点副本 |
|---|---|---|---|
| `drive-modes-tlssc` | 24 | 加速档位、牵引力滑块、TLSSC、自动换挡、AP 限速、USS 十区 | GUI 13 + VAPI 11 |
| `webcam-unlock` | 34 | 摄像头、远程拍照、哨兵预览、记录仪 | GUI 12 + VAPI 11 + QtCarServer 11 |
| `theater-video` | 12 | 剧场全档视频、挡内全屏、Boombox 9 处 | GUI 12 |
| `smart-summon-utils` | 3 | 召唤 1000m + 配置变化不重启 | GUI 2 + Utils 1 |
| `vent-intro` | 2 | 副驾出风关闭、欢迎动画 | GUI 2 |

- 副本位置：`/home/tesla/car-menu/libGUI.patch`（otahide+上述）、`libVAPI.patch`、`libUtils.eap.patch`（EAP+summon 1 处）、`QtCarServer.patch`（755）。
- 跳过组：`ota-hide`（RootSSH otahide 已刷同一组函数）、`fsd-control`（曾致 AP 不可用）、`no-elon-odin`、`lane-smooth`（与车模/SR 冲突）。
- 写入机制（与 `mark-apps.sh` 一致）：逐条 `od` 校验 old/new → `printf|dd` 写 → 立刻回读 == new → 失败当场还原该条并按逆序回滚全部已写 → 全通过才挂载、重启 `qtcar`/`qtcar-vehicle`/`qtcar-carserver` → 全量回读。
- 配套数据值/标志（重启后需重设，脚本已包含）：`sdv GUI_autoshiftDR true`、`sdv VAPI_smartShiftStatus Enabled`、`FEATURE_CamViewerServiceEnabled`、`GUI_CamViewerServiceEnabled`、`GUI_mobileCameraAccessEnabled`、`GUI_mobileAccessEnabled`、`FEATURE_webcamEnabled` = true；`/tmp/dashcam/remote_dashcam_enabled`、`remote_photobooth_enabled`（tesla:tesla 770）。
- 写入前自动备份：`/home/tesla/car-menu/*.bak.<时间戳>`。
- 未包含：`horn`（行车喇叭，无 300.12 现成偏移）。

## 4. 手动分步（脚本失效时照做）

```bash
# 本机代理（RootSSH 脚本固定连 127.0.0.1:2200，不能 ssh -L 经车机自连，会落到原厂 sshd 被拒）
python3 - <<'PY' &
import asyncio
async def pipe(r,w):
    try:
        while True:
            d=await r.read(65536)
            if not d: break
            w.write(d); await w.drain()
    except Exception: pass
    finally:
        try: w.close()
        except Exception: pass
async def handle(cr,cw):
    sr,sw=await asyncio.open_connection('<车机IP>',22)
    await asyncio.gather(pipe(cr,sw),pipe(sr,cw))
async def main():
    s=await asyncio.start_server(handle,'127.0.0.1',2200)
    async with s: await s.serve_forever()
asyncio.run(main())
PY

cd "/Applications/RootSSH.app/Contents/Resources/scripts"

# 1) EAP 无模块
python3 eap_mod.py --apply
python3 eap_mod.py --status     # 期望 eap_enhanced=true, eap_running=true, vapi="Enhanced"

# 2) otahide（重启后先重建干净副本再 apply）
ssh root@<车机IP> 'cp -f /usr/tesla/UI/lib/libQtCarGUI.so.1.0.0 /home/tesla/car-menu/libGUI.patch && chmod 644 /home/tesla/car-menu/libGUI.patch'
python3 car_patch.py --apply --id otahide
python3 car_patch.py --status --id otahide   # 期望 state=on, mounted=true, relocated 4

# 3) AllPlay
ssh root@<车机IP> 'if [ ! -f /tmp/allplay-tesla/restart_media.sh ]; then cd /tmp && tar xzf /home/tesla/car-menu/allplay-tesla-deploy.tar.gz; fi; sh /tmp/allplay-tesla/restart_media.sh'
# 看到 "AllPlay service=allplay rootd=... usb=... source=... view=..." 即启动成功
```

验证：
```bash
ssh root@<车机IP> 'lv VAPI_autopilot; grep -c libQtCarGUI /proc/mounts; ps aux | grep -c "[a]llplay-rootd"'
```

---

## 4.6 AllPlay 休眠/重启自愈（revive.allplay-guard）

- 根因：休眠/唤醒时 Tesla `power-manager` 切 runit 运行级别，而 `/run/runit/runsvdir/*` 被 PlaidBox `setup_runit_persistence` 重链到 `/run/appstore/run-modes/<模式>`（只含 `plaidbox`，不含 `allplay`）→ `runsvdir` 停掉 `allplay` → rootd 退出 → QtCar 重启后无 launcher 注入。
- 修复：`/run/appstore/run-modes/*/` 补 `allplay` 链接；PlaidBox L4 服务 `revive.allplay-guard`（脚本 `/home/tesla/allplay-guard.sh`）每 2 秒补链、解包 `/home/tesla/car-menu/allplay-tesla-deploy.tar.gz`、bind 持久化 `/home/tesla/allplay-state/phone-state`、系统就绪后 `restart_media.sh`。
- 安装：`CAR_IP=tesla-car bash scripts/install-allplay-guard.sh`；日志 `/home/tesla/allplay-guard.log`。
- 验证（2027-01-01 实车）：真实休眠/唤醒（sentry→default）后 rootd 未退出，自动重注入 QtCar 并恢复蓝牙/热点、iPhone 自动回连；`restore-car.sh --check` 看 `allplay_sv=run guard=running phone_persist=1 modes_allplay=9/9`。

## 5. AllPlay 无线 CarPlay 配对（重启后要重做）

前提：**车在 P 挡、车速 0**。AllPlay 必须在 P 挡才会从原车 `btd` 接管前部蓝牙控制器（BlueZ-QCA）；未接管时日志是 `no matching BlueZ BR/EDR adapter` / `handover deferred reason=park-not-confirmed`，车机设置页会显示蓝牙不可用、iPhone 也搜不到。

1. 车机打开 AllPlay → 齿轮 → 「AllPlay 设置」，打开「**CarPlay 蓝牙**」和「**Wi-Fi 热点**」，等两项就绪（无红字）。
2. iPhone 停在「设置 → 蓝牙」页面，**不要在手机上点车机**。
3. 车机点「**配对新手机**」，核对名称与地址尾号（车机上显示的车名/蓝牙 MAC），点配对。
4. iPhone 确认配对并允许 CarPlay。

确认就绪的日志（`tail /tmp/allplay-tesla/rootd.log`）：
```
allplay-rootd: selected hci0 (front, BR/EDR) stack=bluez-qca pairing=native
allplay-rootd: CarPlay Bluetooth advertising enabled on hci0
allplay-rootd: Wi-Fi hotspot enabled
```
一次搜索最长约 90 秒，超时再点「配对新手机」。配对后手机靠近自动重连（保持两个开关开着）。

---

## 6. 已知坑 / 历史记录

- **不要先插 U 盘再恢复**：插盘会触发 `autorestore`，把 `/var/car-menu/libGUI.patch`、`libUtils.patch`（原厂副本）重新 bind-mount 到 `/usr/tesla/UI/lib/`，把 EAP/otahide 顶掉；而且 `/var` 是临时的。恢复顺序：先 `restore-car.sh`，之后插 U 盘只做商店/图标恢复（可能再次顶掉补丁，需再跑一次脚本）。
- **otahide 旧副本冲突**：`car_patch.py --apply` 报 “副本已是目标/冲突补丁字节（可能被其它组打过）” 时，说明 `/home/tesla/car-menu/libGUI.patch` 是已打补丁的旧副本；备份它、用原厂 `libQtCarGUI.so.1.0.0` 覆盖后再 apply（脚本已自动处理）。
- **eap_mod.py --apply 首次回读是 Basic 是正常的**：它重启 QtCar 后数据值会重置，等 10–20 秒 keepalive 会重新写成 Enhanced（`eap_vapi_retry` 会归零）。
- **autoinstall 里未成功的项**（2026-12-31 实装结果）：
  - `kaiser.wifihotspot`、`sys.hud`：安装失败（`Killed`），未装。
  - features 仅 `sentry`、`highbeam` 成功；`autoshift`、`summon`、`theater`、`horn` 因补丁字节与 300.12 不匹配被跳过（`feat-*.fail`）。
- **PlaidBox `carplay.native` 已丢**：QtCar 重启时 PlaidBox 重新 boot 把它清掉了（`/opt/games/usr/appstore/webapps/` 和 `/opt/games/var/` 都没了）；现在 CarPlay 用 AllPlay。要恢复 carplay.native 需从 PlaidBox 商店重装并重新 `/api/mfi/upload` 上传 MFi（MFi 身份文件需自备）。
- **本机辅助**：`~/.ssh/config`（只对 127.0.0.1 开 ControlMaster）与 2200 代理是给 RootSSH 脚本用的，平时 `ssh root@<车机IP>` 不依赖它们。
- **PlaidBox 商店状态**：`bash /opt/games/usr/appstore/bin/appstore-ctl.sh status`（必须用 `bash`，`sh` 会语法报错）。
