# U 盘离线安装盘（tesla-usb-autoinstall）的 Tailscale 自动接入钩子

本项目的 `restore-car.sh` 需要车机已在 Tailscale 里。如果你的车机还没接入 tailnet，可以在
[`981773252/tesla-usb-autoinstall`](https://github.com/981773252/tesla-usb-autoinstall) 的
`payload/tesla-autoinstall/run.sh` 里加一段 `ts_try()`：装完 PlaidBox 应用（含 `tailscale.vpn`）后，
自动用 AuthKey 把车机接入 tailnet，之后 Mac 就能 `ssh root@tesla-car` 进来跑恢复脚本。

> 前提：车机装有 PlaidBox 的 `tailscale.vpn` 包（该 U 盘负载 `pkgs/` 里自带），且车机能联网
> （自带流量或 Wi-Fi 均可）。AuthKey 在 https://login.tailscale.com/admin/settings/keys 生成，
> 建议 **Reusable 开、Ephemeral 关**。

## 1. 在 `run.sh` 的 `grok_try()` 之后加入

```sh
# Tailscale 自动接入（内置 AuthKey；装完即自动上 tailnet，免扫码）
TS_HELPER=/opt/games/usr/appstore/webapps/tailscale.vpn/backend/helper.sh
# base64({"auth_key":"<你的 tskey-auth-...>","hostname":"tesla-car","enable_ssh":true,"accept_routes":true,"accept_dns":false})
TS_UP_B64='<把上面 JSON 做 base64 后的字符串>'
ts_try(){
  [ -f "$S/tailscale.done" ] && return 0
  [ -f "$TS_HELPER" ] || return 0
  log ">>> [TS] Tailscale 自动接入"
  bash "$TS_HELPER" up-b64 "$TS_UP_B64" 2>&1 | tail -2
  i=0
  while [ "$i" -lt 8 ]; do
    sleep 4
    bash "$TS_HELPER" status >/dev/null 2>&1 || true
    if grep -q '"online": *true' /run/appstore/statusbar/tailscale.vpn.json 2>/dev/null; then break; fi
    i=$((i+1))
  done
  if grep -q '"online": *true' /run/appstore/statusbar/tailscale.vpn.json 2>/dev/null; then
    touch "$S/tailscale.done"; add_feat tailscale; log "  TS 已上线"
  else
    log "  TS 暂未上线（下次插盘自动重试）"
  fi
}
```

生成 base64（在 Mac 上）：

```bash
printf '%s' '{"auth_key":"tskey-auth-xxxx","hostname":"tesla-car","enable_ssh":true,"accept_routes":true,"accept_dns":false}' | base64 | tr -d '\n'
```

## 2. 在 `run.sh` 两处调用

- “已全部装完 → 只恢复”分支里 `grok_try` 后面加一行 `ts_try`
- 末尾 `# ---------- 06 Grok ----------` 后面加 `ts_try`

## 3. 重新生成负载清单并制作 U 盘

```bash
python3 更新负载清单.py
python3 maker_app.py --no-browser --port 8788
# 浏览器/接口 POST /api/make {"device_id":"diskX","mode":"lvm","confirm":true,"phrase":"FORMAT-USB"}
```

首次装完如果车机网络还没就绪，`ts_try` 可能 32 秒内没连上并跳过；**重新插拔一次 U 盘**即会重试
（AuthKey 可复用）。若仍显示“待手机扫码”，用手机相机扫车屏二维码，在浏览器里登录同一个 Tailscale
账号即可（不用装 App）。

## 4. 车机上的配套（不属于本钩子）

- **AllPlay 无线 CarPlay**：把 `allplay-tesla` 的 300.12 构建部署包放到 U 盘负载的
  `core.tar.gz` 里 `var/car-menu/allplay-tesla-deploy.tar.gz`（含 `identity/` MFi 身份，自备），
  安装后解压到 `/tmp` 并运行 `/tmp/allplay-tesla/restart_media.sh`。
- **重启后恢复**：U 盘负载每次插入只会跑 `autorestore`；EAP/otahide/300.12 补丁的 bind 挂载需要
  在车机上线后用 `scripts/restore-car.sh` 重放。
