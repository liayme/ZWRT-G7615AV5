#!/bin/sh
# ============================================================================
# check-dns.sh —— DNS 链路自检脚本（在光猫上执行）
# ----------------------------------------------------------------------------
# 链路：客户端 -> dnsmasq:53 -> AdGuardHome:5353(过滤) -> SmartDNS:6053(测速/缓存) -> 国内DNS
#
# 用法：  /usr/bin/check-dns.sh
# 用途：  刷机/装机后一次性验证整条链路；排障时跑一遍定位断点。
# 修正：  你原方案用 `netstat` / `nslookup -querytype=ptr smartdns` 有误——
#         这里改用 ss 读监听、用 dig/nslookup 的正规 PTR 名查询。
# ============================================================================

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  [OK]   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  [FAIL] %s\n' "$1"; }
warn() { printf '  [WARN] %s\n' "$1"; }

echo "=============================================================="
echo " DNS 链路自检： dnsmasq:53 -> AGH:5353 -> SmartDNS:6053 -> 国内DNS"
echo "=============================================================="

# ---------- 0) 监听端口（用 ss，fallback netstat）----------
LISTEN_TCP=$(ss -ltn 2>/dev/null || netstat -ltn 2>/dev/null)
LISTEN_UDP=$(ss -lun 2>/dev/null || netstat -lun 2>/dev/null)

echo "---- [1] 端口监听 ----"
echo "$LISTEN_UDP" | grep -qE ':(53)\s' && ok "dnsmasq 监听 udp/53" || bad "dnsmasq 未监听 udp/53"
echo "$LISTEN_TCP" | grep -qE ':(53)\s' && ok "dnsmasq 监听 tcp/53" || warn "dnsmasq 未监听 tcp/53（TCP 可不开，仅提示）"
# 注意：udp/5353 也是 mDNS(avahi) 端口，不能只看端口就认定是 AGH，需核对进程名
if ss -lunp 2>/dev/null | grep ':5353 ' | grep -q 'AdGuardHome'; then
  ok "AdGuardHome 监听 udp/5353"
elif echo "$LISTEN_UDP" | grep -qE ':(5353)\s'; then
  warn "udp/5353 有监听但不属于 AdGuardHome（可能是 avahi mDNS，用 ss -lunp 核实）"
else
  bad "AdGuardHome 未监听 udp/5353"
fi
echo "$LISTEN_UDP" | grep -qE ':(6053)\s' && ok "SmartDNS 监听 udp/6053" || bad "SmartDNS 未监听 udp/6053"

# ---------- 1) 进程 ----------
echo "---- [2] 进程 ----"
for p in dnsmasq AdGuardHome smartdns; do
  # AGH 二进制进程名是 AdGuardHome（大写），pgrep -x 区分大小写，不能用小写 adguardhome 匹配
  pgrep -x "$p" >/dev/null 2>&1 && ok "进程 $p 运行中" || bad "进程 $p 未运行"
done

# ---------- 2) 配置一致性 ----------
echo "---- [3] 配置一致性 ----"
# dnsmasq 上游必须指向 AGH 5353
SRV=$(uci get dhcp.@dnsmasq[0].server 2>/dev/null)
case "$SRV" in
  *127.0.0.1#5353*) ok "dnsmasq server=127.0.0.1#5353" ;;
  *) bad "dnsmasq server='$SRV'（应为 127.0.0.1#5353）" ;;
esac
# SmartDNS 关键字段
SDP=$(uci get smartdns.@smartdns[0].port 2>/dev/null)
[ "$SDP" = "6053" ] && ok "smartdns port=6053" || bad "smartdns port='$SDP'（应为 6053）"
SDA=$(uci get smartdns.@smartdns[0].auto_set_dnsmasq 2>/dev/null)
[ "$SDA" = "0" ] && ok "smartdns auto_set_dnsmasq=0" || warn "smartdns auto_set_dnsmasq='$SDA'（建议 0，否则它可能改 dnsmasq）"
# AGH 1.0.0-r1 的 init 脚本按具名段 adguardhome.config 校验 enabled
AGH_EN=$(uci -q get adguardhome.config.enabled)
[ "$AGH_EN" = "1" ] && ok "UCI 具名段 adguardhome.config.enabled=1" || bad "UCI 缺少 adguardhome.config.enabled=1（init 脚本将拒绝启动 AGH，需把段名改成 config）"
# AGH YAML 上游必须指向 SmartDNS 6053
AGH_CONF=$(uci get adguardhome.config.config_file 2>/dev/null)
[ -n "$AGH_CONF" ] || AGH_CONF=/etc/adguardhome/adguardhome.yaml
if [ -f "$AGH_CONF" ]; then
  grep -q '127.0.0.1:6053' "$AGH_CONF" && ok "AdGuardHome 上游=127.0.0.1:6053" || bad "AdGuardHome.yaml 上游未指向 127.0.0.1:6053"
  # 值敏感检测（不再“出现键名就 WARN”）：
  #   仅当 use_private_ptr_resolvers=true，或 local_ptr_upstreams 里写了 127.0.0.1/localhost
  #   才算有 PTR 回环风险；显式 false + [] 是正确配置，应判 OK。
  PTR_BAD=0
  grep -qiE '^[[:space:]]*use_private_ptr_resolvers:[[:space:]]*"?true"?([[:space:]]*(#.*)?)?$' "$AGH_CONF" && PTR_BAD=1
  LPTR_HIT=$(awk '
    /^[[:space:]]*local_ptr_upstreams:/ {
      rest = $0
      sub(/^[[:space:]]*local_ptr_upstreams:[[:space:]]*/, "", rest)
      if (rest ~ /127\.0\.0\.1|localhost/) { print rest; exit }
      if (rest ~ /^[[:space:]]*$/) { inblk = 1; next }
      inblk = 0; next
    }
    inblk {
      if ($0 ~ /^[[:space:]]*-[[:space:]]*/) {
        if ($0 ~ /127\.0\.0\.1|localhost/) { print $0; exit }
        next
      }
      inblk = 0
    }
  ' "$AGH_CONF" 2>/dev/null)
  if [ "$PTR_BAD" = "1" ] || [ -n "$LPTR_HIT" ]; then
    warn "AdGuardHome.yaml 启用了 private PTR（use_private_ptr_resolvers=true 或 local_ptr_upstreams 含 127.0.0.1/localhost），有 PTR 回环风险"
  else
    ok "AdGuardHome.yaml 未启用 private PTR 回环配置"
  fi
else
  bad "找不到 AdGuardHome.yaml（$AGH_CONF）"
fi

# ---------- 3) 端到端查询（走完整链路）----------
echo "---- [4] 端到端查询 ----"
if command -v nslookup >/dev/null 2>&1; then
  if nslookup www.baidu.com 127.0.0.1 >/dev/null 2>&1; then
    RES=$(nslookup www.baidu.com 127.0.0.1 2>/dev/null | awk '/^Address/{print $NF; exit}')
    ok "dnsmasq->AGH->SmartDNS 全链路解析 www.baidu.com (${RES:-有答案})"
  else
    bad "dnsmasq 解析 www.baidu.com 失败（检查链路断点）"
  fi
else
  warn "无 nslookup，跳过端到端查询（可装 bind-dig 用 dig）"
fi

# ---------- 4) PTR 反向解析 ----------
# 修正：不能用 `nslookup -querytype=ptr smartdns`（那是在查主机名 smartdns 的 PTR）。
# 正确姿势：把 IPv4 反转成 in-addr.arpa 名再查。
echo "---- [5] PTR 反向解析 ----"
PTR_NAME="8.8.8.8.in-addr.arpa"
if command -v dig >/dev/null 2>&1; then
  OUT=$(dig @127.0.0.1 PTR "$PTR_NAME" +short 2>/dev/null)
  [ -n "$OUT" ] && ok "PTR $PTR_NAME -> ${OUT%%$'\n'*}" || warn "PTR $PTR_NAME 无应答（可接受：上游不支持 PTR 或链路未通）"
else
  # 无 dig 时用 nslookup，但必须传反转名而非裸 IP
  if nslookup -type=ptr "$PTR_NAME" 127.0.0.1 >/dev/null 2>&1; then
    ok "PTR $PTR_NAME 有应答"
  else
    warn "PTR $PTR_NAME 无应答（可接受：上游不支持 PTR；要更准可装 bind-dig）"
  fi
fi

# ---------- 5) Tailscale 状态（若已装）----------
echo "---- [6] Tailscale ----"
if command -v tailscale >/dev/null 2>&1; then
  TS=$(tailscale status 2>/dev/null | head -1)
  [ -n "$TS" ] && ok "tailscaled 运行：$TS" || warn "tailscale 已装但未 up（首次需手动 tailscale up）"
else
  warn "tailscale 未安装（若从 iStore 装，装完跑 zwrt-tailscale-setup.sh）"
fi

echo "=============================================================="
echo " 结果：通过 $PASS 项，失败 $FAIL 项"
[ "$FAIL" -eq 0 ] && echo " 链路正常。" || echo " 有 $FAIL 项失败，按上面 [FAIL] 定位。"
exit $([ "$FAIL" -eq 0 ] && echo 0 || echo 1)