#!/bin/sh
# ============================================================================
# zwrt-bypass-router.sh —— 旁路由（mosdns+OpenClash）协同脚本【模板】
# ----------------------------------------------------------------------------
# 旁路由 IP：192.168.1.210（你实际使用值，已替换占位的 192.168.1.2）
#
# 两种模式（二选一，勿同时开）：
#   MODE=A  按 MAC 指定：只让列出的设备走旁路由网关+DNS（推荐，风险小）
#   MODE=B  全屋走旁路由：lan 默认网关+DNS 全部指到旁路由
#
# 用法：
#   1) 改下面 MODE 和 DEVICE_MAC（MODE=A 才需要）
#   2) SSH 到光猫执行：  sh /usr/bin/zwrt-bypass-router.sh
#   3) 想刷机后自动生效：把本文件放进 files/etc/uci-defaults/（此时 MODE 已填好）
#      —— 注意：默认【不】放 uci-defaults，避免 MAC 没填就误改全网。
#
# ============================================================================
# 【5 条防污染铁律 —— 旁路由协同最容易翻车的点】
#   1) 旁路由 IP 必须固定（.210 在旁路由 network 里静态，或主路由 DHCP 保留），
#      严禁落在主路由 DHCP 动态池里被分给别的设备。
#   2) 旁路由自身的 DNS（mosdns）上游【不要】指向 127.0.0.1:53（主路由 dnsmasq），
#      否则 旁路由DNS -> 主路由dnsmasq -> 主路由AGH -> 旁路由mosdns 会绕圈。
#      想让它也吃广告过滤：上游指 主路由IP#5353（AGH），否则直接指 国内DNS。
#   3) 按 MAC 下发用 dhcp host 段的 dhcp_option（本脚本如此），【不要】改
#      dhcp.@dnsmasq[0].dhcp_option 全局值——那会把全网 DNS 都改掉。
#   4) 模式 A / B 只能开一个。模式 B 会让主路由的 dnsmasq->AGH->SmartDNS 链路
#      对全网设备失效（它们不再问主路由 DNS），除非旁路由 mosdns 上游指 AGH:5353。
#   5) 旁路由同子网直连，主路由无需额外路由表；改完先 ping 192.168.1.210 确认通。
# ============================================================================

set -x

MODE="A"                       # A=按MAC指定  B=全屋走旁路由
DEVICE_MAC=""                  # MODE=A 用：如 "AA:BB:CC:DD:EE:FF" 多台用空格分隔
BYPASS_IP="192.168.1.210"      # 旁路由 IP
LAN_NET="192.168.1.0/24"       # 你的 lan 网段（子网通告/告警用）

[ -n "$MODE" ] || { echo "请先设置 MODE"; exit 1; }

# ============================================================================
# 模式 A：按 MAC 给指定设备下发 旁路由网关 + 旁路由 DNS
#   机制：config dhcp host 的 dhcp_option（list）下发 option 3(router)/6(dns)。
#   只影响列出的 MAC；其余设备不受影响，仍走主路由 dnsmasq->AGH->SmartDNS。
# ============================================================================
if [ "$MODE" = "A" ]; then
  [ -n "$DEVICE_MAC" ] || { echo "[MODE=A] 请先填 DEVICE_MAC"; exit 1; }
  for mac in $DEVICE_MAC; do
    mac=$(echo "$mac" | tr 'a-z' 'A-Z')
    # 找是否已有该 MAC 的 host 段；没有就新建
    sid=$(uci show dhcp | awk -v m="$mac" '$0 ~ /\.mac='"'"'"/ && $0 ~ m {split($1,a,"."); print a[2]}' | head -1)
    if [ -z "$sid" ]; then
      sid="bypass_$(echo "$mac" | tr -d ':')"
      uci -q delete dhcp.$sid || true
      uci set dhcp.$sid='host'
    fi
    uci set dhcp.$sid.mac="$mac"
    # 网关 + DNS 都指旁路由（用 list 形式，逐条下发，避免覆盖其它选项）
    uci -q delete dhcp.$sid.dhcp_option || true
    uci add_list dhcp.$sid.dhcp_option="3,$BYPASS_IP"
    uci add_list dhcp.$sid.dhcp_option="6,$BYPASS_IP"
    echo "[MODE=A] $mac -> 网关/DNS = $BYPASS_IP"
  done
  uci commit dhcp
  /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true

  # ---- IPv6 说明（按 MAC 无法逐台下发 IPv6 网关，RA 是广播的）----
  echo "--------------------------------------------------------------"
  echo " IPv6 提示：按 MAC 指定【只】作用于 IPv4。"
  echo "   * 若旁路由只做 IPv4 代理：设备 IPv6 仍直连主路由，可能泄漏流量，"
  echo "     建议在设备/旁路由上关闭 IPv6，或在 lan 关 RA 默认路由（ra_default '0'）。"
  echo "   * 若旁路由也做 IPv6 代理：需在 network.lan 设 ra_default '0'"
  echo "     （让全网 v6 默认路由也走旁路由），本模式不自动改，避免影响他人。"
  echo " 验证：ping -c3 $BYPASS_IP"
  exit 0
fi

# ============================================================================
# 模式 B：全屋走旁路由（lan 网关+DNS 全指旁路由）
#   注意：主路由的 dnsmasq->AGH->SmartDNS 对全网失效；要让全网仍吃广告过滤，
#         请把旁路由 mosdns 上游指到 主路由IP#5353（AGH）。
# ============================================================================
if [ "$MODE" = "B" ]; then
  uci set network.lan.gateway="$BYPASS_IP"
  uci set network.lan.dns="$BYPASS_IP"
  uci commit network
  /etc/init.d/network reload >/dev/null 2>&1 || true

  echo "--------------------------------------------------------------"
  echo "[MODE=B] lan 网关/DNS 已指向 $BYPASS_IP"
  echo " 警告：主路由 dnsmasq->AGH->SmartDNS 链路对全网设备已失效。"
  echo " 若仍要广告过滤：在旁路由 mosdns 上游填 主路由IP#5353（AGH）。"
  echo " 验证：ping -c3 $BYPASS_IP && nslookup www.baidu.com $BYPASS_IP"
  exit 0
fi

echo "未知 MODE：$MODE（只能是 A 或 B）"; exit 1