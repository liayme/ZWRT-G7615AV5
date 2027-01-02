#!/bin/sh
# ============================================================================
# 90-zwrt-dns-chain.sh  ——  刷机首启执行一次，配置 DNS 链路与 Tailscale
# ----------------------------------------------------------------------------
# 链路：客户端 -> dnsmasq:53 -> AdGuardHome:5353(过滤) -> SmartDNS:6053(测速/缓存) -> 国内DNS
# Tailscale：用包自带 init（procd, START=80），只 enable + 一次性 up 参数。
#
# 放进 fork 的 files-full/etc/uci-defaults/ 下（仅 Full 版执行；不要放共享的 files/，
# 否则 Lite 从光猫也会带上 dnsmasq->5353 配置但没装 AGH，DNS 会全挂）。刷机后自动跑并自删。
# 注意：本脚本【只做增量】，不覆盖你 ZWRT 已有的 dhcp/tailscale 配置。
# ============================================================================

set -x

# ---------- 1) dnsmasq：守 53，只做本地名，上游指向 AGH(5353) ----------
# 前提：AGH 监听 5353（见 /etc/adguardhome/adguardhome.yaml + uci-defaults 的 adguardhome 段）
if uci get dhcp.@dnsmasq[0] >/dev/null 2>&1; then
  uci set dhcp.@dnsmasq[0].port='53'
  uci set dhcp.@dnsmasq[0].noresolv='1'        # 不读 resolv.conf 的上游
  uci set dhcp.@dnsmasq[0].cachesize='0'       # 缓存交给 SmartDNS，dnsmasq 不重复缓存
  # 清掉旧的 server 行，再统一指向 AGH（避免残留上游导致分流）
  while uci -q delete dhcp.@dnsmasq[0].server >/dev/null 2>&1; do :; done
  uci add_list dhcp.@dnsmasq[0].server='127.0.0.1#5353'
  uci commit dhcp
fi

# ---------- 2) Tailscale：统一走落地脚本（幂等，包已装才生效）----------
# 你的原方案以为要自写 rc.common 自启，核实后【不需要】：
#   tailscale 包自带 /etc/config/tailscale（settings 段）和 /etc/init.d/tailscale（procd, START=80）。
# 具体配置（port/state_file/fw_mode/转发/防火墙放行）全部放在 /usr/bin/zwrt-tailscale-setup.sh，
# 本处只负责在【内置 Tailscale】场景下自动调用它；iStore 场景装机后手动跑一次即可。
# 用 sh 显式调用：overlay 里 usr/bin 下的脚本会被 stage 成 0644（无 x 位），
# 所以不能用 [ -x ] 判断，也不能直接执行，必须用 sh 解释执行。
if [ -f /usr/bin/zwrt-tailscale-setup.sh ]; then
  sh /usr/bin/zwrt-tailscale-setup.sh
fi

# ---------- 3) 服务自启 ----------
# 释放 5353：avahi-daemon 默认监听 0.0.0.0:5353（mDNS），与 AGH 的 dns.port=5353 冲突，
# 会导致 AGH 绑定失败、procd 反复 respawn（status 显示 running 但无进程）。
# 光猫不需要 mDNS，直接停并禁用；若以后需要 mDNS，改 AGH 端口为 1053 并同步 dnsmasq server。
if [ -f /etc/init.d/avahi-daemon ]; then
  /etc/init.d/avahi-daemon stop >/dev/null 2>&1
  /etc/init.d/avahi-daemon disable >/dev/null 2>&1
fi
# 关键：AGH 的 init 脚本在 boot() 阶段【故意不启动】（ADGUARDHOME_BOOT=1 时 start_service 直接 return），
# 靠 interface.*.up 的 raw trigger 延迟 5s 再 restart。刷机首启时 uci-defaults 与该事件常错开，
# trigger 等不到 up 事件 -> 出现 "UCI enabled=1、界面 Not running" 的状态。
# 所以这里必须【显式 restart 一次】把它拉起来；smartdns 同理一并 restart，确保 6053 就绪。
# 另外 AGH 1.0.0-r1 的 init 用 uci_validate_section 'adguardhome' 'adguardhome' 'config' 校验，
# 段名必须是 'config'（匿名段会导致 enabled 取默认 0 而拒绝启动），这里做一次兜底迁移。
if [ -f /etc/init.d/adguardhome ]; then
  [ "$(uci -q get adguardhome.config.enabled)" = "1" ] || {
    uci -q delete adguardhome.@adguardhome[0]
    uci set adguardhome.config='adguardhome'
    uci set adguardhome.config.enabled='1'
    uci set adguardhome.config.config_file='/etc/adguardhome/adguardhome.yaml'
    uci set adguardhome.config.work_dir='/var/lib/adguardhome'
    uci set adguardhome.config.user='adguardhome'
    uci set adguardhome.config.group='adguardhome'
    uci commit adguardhome
  }
  # ---- 阻断 AGH 1.0.3 的 private PTR 回环 ----
  # AGH 启动时若 YAML 缺 use_private_ptr_resolvers 键（或值为 true），会回写/保留 true，
  # 并自动从 /etc/resolv.conf（127.0.0.1=dnsmasq）取本地 PTR 解析器，形成
  # AGH -> dnsmasq -> AGH 的 PTR 回环（PTR 查询打满，严重时 SSH 断连）。
  # 固件 overlay 里已显式写 false；这里再做幂等兜底（返回 0 = 本次做了修改）。
  AGH_YAML=$(uci -q get adguardhome.config.config_file 2>/dev/null)
  [ -n "$AGH_YAML" ] || AGH_YAML=/etc/adguardhome/adguardhome.yaml
  agh_force_ptr_off() {
    [ -f "$AGH_YAML" ] || return 1
    grep -qiE '^[[:space:]]*use_private_ptr_resolvers:[[:space:]]*"?false"?([[:space:]]*(#.*)?)?$' "$AGH_YAML" && return 1
    if grep -qE '^[[:space:]]*use_private_ptr_resolvers:' "$AGH_YAML"; then
      sed -i 's/^[[:space:]]*use_private_ptr_resolvers:.*/  use_private_ptr_resolvers: false/' "$AGH_YAML"
    else
      # 键缺失：在顶层 dns: 行后补一行（awk 避免不同 sed 对 a\ 语法差异）
      awk '{ print } /^dns:[[:space:]]*$/ { print "  use_private_ptr_resolvers: false" }' "$AGH_YAML" > "$AGH_YAML.tmp" \
        && mv "$AGH_YAML.tmp" "$AGH_YAML"
    fi
    return 0
  }
  agh_force_ptr_off || true
  # 不吞掉错误输出，便于 logread 定位启动失败原因
  /etc/init.d/adguardhome enable
  /etc/init.d/adguardhome restart
  # 启动后 AGH 会尽快回写一次 YAML；稍等复核，若它又把键写成 true/删掉，再修正并重启
  sleep 2
  if agh_force_ptr_off; then
    /etc/init.d/adguardhome restart
  fi
  /etc/init.d/adguardhome running || echo "90-zwrt-dns-chain: adguardhome failed to start" >&2
fi
[ -f /etc/init.d/smartdns ] && {
  /etc/init.d/smartdns enable
  /etc/init.d/smartdns restart
}

# ---------- 4) 旁路由协同：按需启用 ----------
# 旁路由（mosdns+OpenClash，192.168.1.210）的按 MAC 下发网关/DNS，见
# /usr/bin/zwrt-bypass-router.sh（模板，需填 MAC）。默认不强制启用，
# 避免你在没填 MAC 的情况下把全网 DNS 改坏。需要时手动执行：
#   sh /usr/bin/zwrt-bypass-router.sh

exit 0
