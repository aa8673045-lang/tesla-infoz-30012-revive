# tesla-infoz-30012-revive

Tesla **INFOZ 2026.26.300.12**（AMD Ryzen / x86_64 车机）root 后的**调试与一键恢复工具包**：
通过 Tailscale SSH，一条命令把车机重启后丢失的功能重新装回去——

- **EAP 无模块**（`VAPI_autopilot=Enhanced` + keepalive）
- **otahide**（关闭 OTA / 屏蔽更新弹窗与图标）
- **300.12 功能补丁 75 条**（cos003 的 300.12 移植表）：
  - `drive-modes-tlssc`：加速档位 / 牵引力滑块 / TLSSC / **自动换挡** / AP 限速 / USS 十区
  - `webcam-unlock`：摄像头 / 远程拍照 / 哨兵预览 / 记录仪
  - `theater-video`：剧场全档视频 / 挡内全屏 / Boombox 9 处
  - `smart-summon-utils`：**召唤 1000m** + 配置变化不重启
  - `vent-intro`：副驾出风关闭 / 欢迎动画
- **AllPlay 无线 CarPlay**（重新解压部署 + 启动）
- **AllPlay 休眠/重启自愈守护**（PlaidBox L4 服务 `revive.allplay-guard`：车机休眠/唤醒不再掉 CarPlay，整机重启自动解包+拉起，配对状态持久化）
- 可选：U 盘离线安装盘里自动接入 Tailscale 的钩子（见 `docs/udisk-autoinstall-hook.md`）

> ⚠️ 仅供自有车辆或已获授权的车辆做技术研究/调试。修改车机可能影响质保、违反服务条款或当地法规，
> 风险自负。**请勿在行驶中操作**，安装/挂载均依赖驻车（P 挡）状态。

---

## 为什么需要它

Tesla 车机 root（bind-mount 补丁）在**每次重启后都会失效**：`/tmp` 被清空、挂载层消失；
如果插过 autoinstall U 盘，`autorestore` 还会用 `/var/car-menu` 的原厂副本把已打补丁的挂载顶掉。
另外社区里 autoinstall 内置的补丁偏移是按 `2026.26.200.11` 写的，在 `300.12` 上字节校验不通过会被整组跳过。

本工具包把 300.12 上实测可行的恢复流程固化下来：
- 补丁来源：`cos003/tesla-infoz-300.12-mod`（按 300.12 `.dynsym` 重定位的 300.12 补丁表，**未由上游实车验证**，本项目已在一台 300.12 实车上写入并回读校验通过）
- 写入机制与车机端 `mark-apps.sh` 一致：**逐条 `od` 校验 → `dd` 写 → 立刻回读 → 失败当场还原并按逆序回滚 → 全通过才挂载/重启**

---

## 前置条件

1. 车机已 root（如用 [tesla-rootssh](https://github.com/SZK01010101010101/tesla-rootssh) 的 RootSSH.app），
   并已接入 Tailscale（PlaidBox 的 `tailscale.vpn` 应用，`enable_ssh: true`，车机名如 `tesla-car`），
   Mac 上 `ssh root@tesla-car`（或 `ssh root@<车机100.x IP>`）可直接进 root。
2. Mac 上装有 **RootSSH.app**（提供 `eap_mod.py` / `car_patch.py`，本仓库不复制其代码）；
   默认路径 `/Applications/RootSSH.app/Contents/Resources/scripts`，可用环境变量 `ROOTSSH_SCRIPTS` 覆盖。
3. 车机上：
   - EAP 文件在 `/home/thirdparty/eap-patch/`（由 `eap_mod.py --apply` 生成）
   - AllPlay 部署包在 `/home/tesla/car-menu/allplay-tesla-deploy.tar.gz`（300.12 构建 + 自备 MFi identity）
   - 已装 PlaidBox 商店（`tesla.toolbox` 等）
4. Mac 有 `python3`、`ssh`、`nc`。

---

## 快速开始

```bash
git clone https://github.com/<you>/tesla-infoz-30012-revive.git
cd tesla-infoz-30012-revive

# 1) 获取 300.12 补丁表（不随仓库分发，从上游下载并校验 sha256）
bash scripts/fetch-patches.sh

# 2) 按需设置车机地址（默认 root@tesla-car，MagicDNS 可用时不用改）
export CAR_IP=100.x.x.y          # 或直接用 MagicDNS 名 tesla-car

# 3) 只读检查当前状态
bash scripts/restore-car.sh --check

# 4) 一键恢复：EAP → otahide → 300.12 补丁 75 条 → 数据值/标志 → AllPlay
bash scripts/restore-car.sh
```

也可以单独刷 300.12 补丁：

```bash
python3 scripts/apply-30012-patches.py --check   # 只读逐条校验 old/new 字节
python3 scripts/apply-30012-patches.py --apply   # 校验通过后写入 + 挂载 + 重启 + 回读
```

---

## 文件说明

| 路径 | 说明 |
|---|---|
| `scripts/restore-car.sh` | 车机重启后一键恢复（`--check` 只读）。依次：2200 代理 → EAP → otahide → 75 条 300.12 补丁 → 数据值/标志 → AllPlay → 核对 |
| `scripts/apply-30012-patches.py` | 300.12 补丁校验/写入工具。`--check` 只读；`--apply` 先全量校验，任一不符整批取消；逐条写入并回读，失败逆序回滚；全通过才 bind 挂载 4 个文件并重启 `qtcar`/`qtcar-vehicle`/`qtcar-carserver` |
| `scripts/fetch-patches.sh` | 从 `cos003/tesla-infoz-300.12-mod` 下载 `patches_300_12.json` 到 `scripts/`，带 sha256 校验 |
| `scripts/allplay-guard.sh` | AllPlay 守护脚本（部署到车机 `/home/tesla/allplay-guard.sh`）：补 runit 模式链接、解包部署、持久化配对状态、就绪后拉起 |
| `scripts/build-allplay-guard.sh` | 构建 PlaidBox L4 服务包 `dist/revive.allplay-guard-<ver>.tpkg.tar.gz`（`type: service`） |
| `scripts/install-allplay-guard.sh` | Mac 端一键安装守护到车机（Tailscale SSH） |
| `docs/RESTORE.md` | 详细恢复手册：连接方式、重启后保留/丢失项、手动分步、AllPlay 配对、已知坑 |
| `docs/udisk-autoinstall-hook.md` | 在 `tesla-usb-autoinstall` 的 `run.sh` 里加 Tailscale AuthKey 自动接入钩子（含 AllPlay 部署说明） |

---

## 300.12 补丁落点与跳过项

| 逻辑库 | 车机副本 | 目标 | 服务 |
|---|---|---|---|
| `libQtCarGUI.so.1.0.0` | `/home/tesla/car-menu/libGUI.patch` | `/usr/tesla/UI/lib/libQtCarGUI.so.1.0.0` | `qtcar` |
| `libQtCarVAPI.so.1.0.0` | `/home/tesla/car-menu/libVAPI.patch` | `/usr/tesla/UI/lib/libQtCarVAPI.so.1.0.0` | `qtcar-vehicle` |
| `libQtCarUtils.so.1.0.0` | `/home/tesla/car-menu/libUtils.eap.patch`（EAP 副本，叠加 summon 1 处） | `/usr/tesla/UI/lib/libQtCarUtils.so.1.0.0` | `qtcar-vehicle` |
| `QtCarServer` | `/home/tesla/car-menu/QtCarServer.patch`（755） | `/usr/tesla/UI/bin/QtCarServer` | `qtcar-carserver` |

- **跳过**：`ota-hide`（已由 RootSSH otahide 刷同一组 4 个函数）、`fsd-control`（有实测致 AP 不可用风险）、
  `no-elon-odin`、`lane-smooth`（与车模/SR 资源冲突）。
- **不含**：`horn` 行车喇叭（目前没有 300.12 现成偏移）。
- 写入前自动备份：`/home/tesla/car-menu/*.bak.<时间戳>`。
- 写入前会关闭 `xpin`（`/sys/kernel/security/xpin/enforce`）并先停 `qtcar-carserver`（避免 ETXTBSY）。

## 配套数据值 / 标志（`restore-car.sh` 会自动执行）

```sh
sdv GUI_autoshiftDR true
sdv VAPI_smartShiftStatus Enabled
for k in FEATURE_CamViewerServiceEnabled GUI_CamViewerServiceEnabled GUI_mobileCameraAccessEnabled GUI_mobileAccessEnabled FEATURE_webcamEnabled; do sdv "$k" true; done
mkdir -p /tmp/dashcam
: > /tmp/dashcam/remote_dashcam_enabled; : > /tmp/dashcam/remote_photobooth_enabled
chmod 770 /tmp/dashcam/remote_dashcam_enabled /tmp/dashcam/remote_photobooth_enabled
chown tesla:tesla /tmp/dashcam/remote_dashcam_enabled /tmp/dashcam/remote_photobooth_enabled
```

## AllPlay 休眠/重启自愈（`revive.allplay-guard`）

**现象**：车机休眠/唤醒后 AllPlay 图标消失，需重新部署。**根因**：Tesla `power-manager` 在休眠/唤醒时切 runit 运行级别（`infotainment → sentry → default`），
`/run/runit/runsvdir/*` 被 PlaidBox 的 `setup_runit_persistence`（每次唤醒由 `appstore-daemon` 调 boot-hook 触发）重链到 `/run/appstore/run-modes/<模式>`；
该影子目录只含 `plaidbox` 不含 `allplay`，于是 `runsvdir` 切级别时停掉 `allplay`，rootd 收 SIGTERM 退出，QtCar 重启后无人注入 launcher。
（AllPlay 自己的影子 `/run/allplay-tesla/run-modes/*` 同时含 `allplay` + `plaidbox`，但会被 PlaidBox 重链覆盖。）

**修复**：
1. **补链**：给 `/run/appstore/run-modes/*/`（9 个模式，含 `sentry`/`lowpower`/`loadshed`）补 `allplay -> /run/allplay-tesla/sv/allplay`；
   `/run/allplay-tesla/run-modes/*/` 保留 `plaidbox`。PlaidBox 的 `cp -af` 不会删除目录里的额外条目，重链后链接仍在。
2. **守护**：PlaidBox L4 后台服务 `revive.allplay-guard`（`tpkg type: service`），PlaidBox 开机 / S3 唤醒 / `ensure_services_fast` 自动拉起。每 2 秒循环：
   - `/tmp/allplay-tesla` 不在 → 从 `/home/tesla/car-menu/allplay-tesla-deploy.tar.gz` 解包；
   - 把 `/home/tesla/allplay-state/phone-state` bind 挂到 `/tmp/allplay-tesla/phone-state`（**重启后配对不丢**）；
   - 给两套 run-modes 影子补 `allplay` / `plaidbox` 链接；
   - `sv status` 显示 `allplay` 不在运行、且系统就绪（`hci0` + D-Bus `org.bluez` + `fi.w1.wpa_supplicant1`）→ 调 `restart_media.sh`（10 秒节流）。

**安装**（Mac 端，车机已通过 Tailscale SSH 可达）：

```bash
CAR_IP=tesla-car bash scripts/install-allplay-guard.sh
CAR_IP=tesla-car bash scripts/restore-car.sh --check   # 应看到 allplay_sv=run guard=running phone_persist=1 modes_allplay=9/9
```

日志：车机 `/home/tesla/allplay-guard.log`；服务状态：`/run/appstore/services/revive.allplay-guard/service.pid`。
验证过（2027-01-01 实车）：`sv stop` 后约 12 秒守护自动拉起；`appstore-ctl.sh adopt-runtime` 模拟唤醒重链后 AllPlay pid 不变；**真实休眠/唤醒**（`runsvchdir sentry` → `runsvchdir default`）期间 rootd 存活，唤醒后自动重注入 QtCar、恢复蓝牙广播与热点、iAP2 自动回连 CarPlay 正常。

## 已知坑

- **重启后先跑恢复脚本，别先插 U 盘**：插盘触发 `autorestore` 会用 `/var/car-menu` 的原厂副本顶掉 EAP/otahide 挂载。
- **AllPlay 休眠消失**：由 `revive.allplay-guard` 守护解决（见上一节）；若守护被停用，休眠后 AllPlay 会再次消失。
- **AllPlay 与 `kaiser.wifihotspot` 二选一**：两者都要占用 Wi-Fi AP（`allplayap0` vs `ve-cp0`）；
  `kaiser.wifihotspot` 默认 SSID 恰为 `Tesla-CarPlay-2BDE`，它开着时 AllPlay 会报
  `onboard AP: failed stage=radio-plan`，把 kaiser 禁用即可。
- **AllPlay 蓝牙交接要 P 挡**：`no matching BlueZ BR/EDR adapter` / `handover deferred reason=park-not-confirmed`
  说明还没在 P 挡接管前部蓝牙控制器；接管成功日志是 `selected hci0 (front, BR/EDR) stack=bluez-qca pairing=native`。
- **AllPlay 配对状态在 `/tmp`**，重启后需重新配对（P 挡 → 打开 CarPlay 蓝牙 + Wi-Fi 热点 → 配对新手机）。
- 每次 `qtcar` 重启后 AllPlay 进程可能退出，重新 `sh /tmp/allplay-tesla/restart_media.sh` 即可。

---

## 致谢与来源

- 300.12 补丁表与移植：[`cos003/tesla-infoz-300.12-mod`](https://github.com/cos003/tesla-infoz-300.12-mod)
  （上游 200.11 来源：`ZZctines` 的 `tesla-infoz-drive-modes-tlssc`、`tesla-infoz-webcam-unlock`、
  `tesla-infoz-theater-video`、`tesla-infoz-smart-summon-utils`、`tesla-infoz-vent-intro` 等）
- RootSSH / EAP / otahide 工具：[`SZK01010101010101/tesla-rootssh`](https://github.com/SZK01010101010101/tesla-rootssh)
- 离线安装盘与 PlaidBox 生态：[`981773252/tesla-usb-autoinstall`](https://github.com/981773252/tesla-usb-autoinstall)、
  [`jiahao2333/PlaidBox`](https://github.com/jiahao2333/PlaidBox)
- AllPlay 无线 CarPlay：[`XiaoMiku01/allplay-tesla`](https://github.com/XiaoMiku01/allplay-tesla)

## 许可证

本仓库原创脚本与文档采用 [MIT](LICENSE)。第三方补丁数据（`patches_300_12.json`）不随仓库分发，
由 `scripts/fetch-patches.sh` 运行时从上游获取，版权归上游作者所有；`RootSSH.app`、`allplay-tesla`、
`PlaidBox` 等同样不包含在本仓库内。
