#!/bin/sh
# ============================================================================
# zwrt-tailscale-setup.sh —— Tailscale 一次性落地脚本（幂等，可重复执行）
# ----------------------------------------------------------------------------
# 你原方案写的是"OpenWrt 没有 Tailscale 的 UCI schema，须自写 rc.common 自启"。
# 核实 fxfall/luci 的 tailscale 包后这个前提不成立：
#   tailscale 包自带 /etc/config/tailscale（settings 段）和
#   /etc/init.d/tailscale（procd, START=80，state_file 持久于 overlay）。
# 所以【不需要】自写 rc.common / rcS。本脚本只做三件事：
#   1) 写 settings 段的 port / state_file / fw_mode
#   2) enable 包自带的 procd init（重启后自动起 tailscaled）
#   3) 放行 UDP 41641 + 打开 IPv4/IPv6 转发（子网通告 advertise-routes 必需）
#
# 两种安装方式都覆盖：
#   A) Tailscale 内置进固件 -> 刷机首启由 90-zwrt-dns-chain.sh 自动调用本脚本
#   B) Tailscale 从 iStore 安装 -> 装完后手动执行一次：
#        /usr/bin/zwrt-tailscale-setup.sh
#
# 本脚本【不执行】 tailscale up —— 首次登录要 QR 码/节点 key，必须你人工做。
# ============================================================================

set -x

# ---------- 0) 前置检查：包没装就跳过（避免刷机首启 tailscale 还没装上时空跑）----------
command -v tailscale >/dev/null 2>&1 || {
  echo "[skip] tailscale 包尚未安装；iStore 装完后请再跑一次本脚本"
  exit 0
}
[ -f /etc/config/tailscale ] || { echo "[skip] 找不到 /etc/config/tailscale"; exit 0; }

# ---------- 1) settings 段：端口 / 状态文件 / 防火墙模式 ----------
uci set tailscale.settings.port='41641'
uci set tailscale.settings.state_file='/etc/tailscale/tailscaled.state'
uci set tailscale.settings.fw_mode='nftables'   # 与 ImmortalWrt 25.12 的 fw4/nftables 一致
uci set tailscale.settings.log_size='32000'      # 日志留大一点，排障用
uci commit tailscale

# ---------- 2) 开机自启：用包自带 procd init，不另写自启脚本 ----------
# state_file 在 overlay 上持久化，重启后 tailscaled 自动恢复之前的 up 参数，
# 因此不需要 rc.common/rcS 兜底。
/etc/init.d/tailscale enable
/etc/init.d/tailscale restart >/dev/null 2>&1

# ---------- 3) 防火墙放行 UDP 41641（wan 入站）----------
# 说明：fw_mode=nftables 时 tailscaled 自己也会管理 41641；这条 uci rule 是兜底，
#       万一你以后把 fw_mode 改成 iptables，或 fw4 规则没生效，也不会连不上。
#       重复添加无害（同名 rule 先删后加，幂等）。
uci -q delete firewall.ts_udp_41641 || true
uci set firewall.ts_udp_41641='rule'
uci set firewall.ts_udp_41641.name='Allow Tailscale UDP 41641'
uci set firewall.ts_udp_41641.src='wan'
uci set firewall.ts_udp_41641.dest_port='41641'
uci set firewall.ts_udp_41641.proto='udp'
uci set firewall.ts_udp_41641.target='ACCEPT'
uci commit firewall

# ---------- 4) IPv4 / IPv6 转发 ----------
# 子网通告（--advertise-routes）要把 lan 网段转发出去，转发开关必须打开。
# IPv4 转发 OpenWrt 默认已开；IPv6 转发默认关闭，这里一并打开并持久化。
CONF=/etc/sysctl.conf
touch "$CONF"
grep -q '^net.ipv4.ip_forward=' "$CONF" || echo 'net.ipv4.ip_forward=1' >> "$CONF"
grep -q '^net.ipv6.conf.all.forwarding=' "$CONF" || echo 'net.ipv6.conf.all.forwarding=1' >> "$CONF"
grep -q '^net.ipv6.conf.default.forwarding=' "$CONF" || echo 'net.ipv6.conf.default.forwarding=1' >> "$CONF"
sysctl -p "$CONF" >/dev/null 2>&1 || true

set +x
echo "=============================================================="
echo " Tailscale 环境已就绪。下一步（需人工）："
echo "=============================================================="
echo " 1) 首次登录（拿到 node ID / QR 码）："
echo "      tailscale up --accept-dns=false --accept-routes=true"
echo "    --accept-dns=false : 不让 Tailscale 接管系统 DNS，保住"
echo "                         dnsmasq:53 -> AGH:5353 -> SmartDNS:6053 链路"
echo "    --accept-routes=true: 接受其他节点通告的网段路由"
echo " 2) 后台批准子网路由后，再补一次广告："
echo "      tailscale up --advertise-routes=192.168.1.0/24"
echo "    （按你实际 lan 网段改；批准后才能从 Tailscale 内网访问本机网段）"
echo " 3) 验证："
echo "      tailscale status / tailscale ip / /usr/bin/check-dns.sh"
exit 0