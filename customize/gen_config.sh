#!/usr/bin/env bash
# ============================================================================
# G7615AV5 云端定制：应用勾选 -> OpenWrt .config 生成器
# ----------------------------------------------------------------------------
# 纯生成脚本，不做任何编译、不联网、不需要 WSL。
# 同时适用于：
#   - GitHub Actions（云端）：workflow 里 bash customize/gen_config.sh > zwrt/.config
#   - 本机 Git Bash（仅预览）：bash gen_config.sh --dry-run
#
# 上游链路：vhu231/ZWRT-G7615AV5 -> vhu231/ZWRT-Mod@master（NNP 架构，ImmortalWrt 25.12 / Linux 7.3.11）
# 说明：本文件用于 liayme/ZWRT-G7615AV5 的 nnp 分支；main 分支仍为 ZFP（next @ 5adc4086df）。
# 勾选清单：apps.conf（本目录）
# ============================================================================
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPS_CONF="${APPS_CONF:-$SCRIPT_DIR/apps.conf}"
GEN_CONFIG="${GEN_CONFIG:-$SCRIPT_DIR/generated.config}"

die() { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

[ -f "$APPS_CONF" ] || die "找不到应用清单：$APPS_CONF"
# shellcheck source=apps.conf
. "$APPS_CONF"

# ---------- 校验 apps.conf ----------
APP_KEYS="APP_ISTORE APP_WIREGUARD_KMOD APP_WIREGUARD_LUCI APP_OPENVPN APP_ADGUARDHOME APP_SMARTDNS APP_TAILSCALE APP_TAILSCALE_LUCI APP_OPENCLASH APP_MOSDNS APP_DDNSGO APP_ZEROTIER APP_WINBOX APP_SAMBA APP_DISKMAN APP_FILETRANSFER APP_KMS APP_AUDIT APP_LUMEN APP_UPNP APP_DDNS APP_WOL APP_RAMFREE APP_ZRAM APP_DIAG APP_TTYD APP_USB_STORAGE"
for key in $APP_KEYS; do
  eval "val=\${$key:-__unset__}"
  case "$val" in
    builtin|istore|off) ;;
    *) die "$key 取值必须是 builtin / istore / off，当前是 '$val'" ;;
  esac
done
on() { [ "$1" = "builtin" ]; }

# ---------- 生成 .config ----------
emit_config() {
  # 目标平台与基础（不要动）
  cat <<'EOF'
CONFIG_TARGET_zte=y
CONFIG_TARGET_zte_zx279133=y
CONFIG_TARGET_zte_zx279133_DEVICE_zte_g7615av5=y
# CONFIG_TARGET_ROOTFS_INITRAMFS is not set
CONFIG_TARGET_SQUASHFS_BLOCK_SIZE=1024
CONFIG_DEVEL=y
CONFIG_CCACHE=y

# ---- NNP target 默认带 CPU 调频，ZX279133 手动调频可能 bootloop，按上游配方显式关闭 ----
# (NNP target/linux/zte/Makefile DEFAULT_PACKAGES 新增 cpufreq / luci-app-cpufreq / i18n)
# CONFIG_PACKAGE_cpufreq is not set
# CONFIG_PACKAGE_luci-app-cpufreq is not set
# CONFIG_PACKAGE_luci-i18n-cpufreq-zh-cn is not set

EOF

  # iStore：旧版配方里的必需依赖，缺一不可
  if on "$APP_ISTORE"; then
    cat <<'EOF'
# ---- iStore 软件中心（旧版 f029061e 配方）----
CONFIG_PACKAGE_xz-utils=y
CONFIG_PACKAGE_luci-app-store=y
CONFIG_PACKAGE_luci-lib-taskd=y
CONFIG_PACKAGE_luci-compat=y
CONFIG_PACKAGE_luci-lib-ipkg=y
CONFIG_PACKAGE_luci-ssl-openssl=y
CONFIG_PACKAGE_luci-theme-argon=y
CONFIG_PACKAGE_luci-app-argon-config=y
CONFIG_PACKAGE_luci-i18n-argon-config-zh-cn=y

EOF
  fi

  # WireGuard：kmod 必须内置，这个魔改内核没有可后装的匹配模块。
  # 拆成两段：kmod 是 Tailscale 内核高性能后端（保留）；luci-proto + tools 是"裸 wg0 接口"配置（用户有 Tailscale 就不维护裸 wg0，可关）。
  if on "$APP_WIREGUARD_KMOD"; then
    cat <<'EOF'
# ---- WireGuard 内核模块（Tailscale 内核后端，必须 builtin）----
CONFIG_PACKAGE_kmod-wireguard=y
# 显式内置 chacha20poly1305：它是 WireGuard 的硬依赖，也避免被 OpenVPN 关闭段误关
CONFIG_PACKAGE_kmod-crypto-chacha20poly1305=y
# NNP：使用标准 kmod-tun（target 默认内置；kmod-nnp 为其提供 NPU fastpath），勿再沿用旧注释

EOF
  fi
  if on "$APP_WIREGUARD_LUCI"; then
    cat <<'EOF'
# ---- 裸 WireGuard 接口（wg0）LuCI 支持 ----
CONFIG_PACKAGE_wireguard-tools=y
CONFIG_PACKAGE_luci-proto-wireguard=y

EOF
  fi

  # DNS 双件套
  if on "$APP_ADGUARDHOME"; then
    cat <<'EOF'
# ---- AdGuard Home ----
CONFIG_PACKAGE_adguardhome=y
CONFIG_PACKAGE_luci-app-adguardhome=y

EOF
  fi
  if on "$APP_SMARTDNS"; then
    cat <<'EOF'
# ---- SmartDNS ----
CONFIG_PACKAGE_smartdns=y
CONFIG_PACKAGE_luci-app-smartdns=y
# smartdns-ui 需要 node/rust 工具链，默认不开

EOF
  fi

  # Tailscale：本体 builtin（依赖 +ca-bundle +kmod-tun；NNP target 默认内置标准 kmod-tun，kmod-nnp 提供 NPU fastpath）。
  # LuCI 面板单独勾：实际包名是 luci-app-tailscale-community（fxfall/luci 没有 luci-app-tailscale）。
  if on "$APP_TAILSCALE"; then
    cat <<'EOF'
# ---- Tailscale（builtin：版本升级需重编译）----
CONFIG_PACKAGE_tailscale=y
# 依赖 +ca-bundle +kmod-tun；NNP 的 kmod-tun 由 target 默认内置并显式 =y 保护（kmod-nnp 加速）
# 注意：tailscale 包自带 /etc/config/tailscale 和 /etc/init.d/tailscale（procd, START=80），无需自写自启脚本

EOF
  fi
  if on "$APP_TAILSCALE_LUCI"; then
    echo '# ---- Tailscale LuCI 面板（真实包名：luci-app-tailscale-community）----'
    echo 'CONFIG_PACKAGE_luci-app-tailscale-community=y'
  fi

  if on "$APP_OPENCLASH"; then echo 'CONFIG_PACKAGE_luci-app-openclash=y'; fi
  if on "$APP_MOSDNS"; then    echo 'CONFIG_PACKAGE_mosdns=y'; fi
  if on "$APP_DDNSGO"; then    echo 'CONFIG_PACKAGE_luci-app-ddns-go=y'; fi
  if on "$APP_ZEROTIER"; then  echo 'CONFIG_PACKAGE_luci-app-zerotier=y'; fi

  # NNP 平台核心能力：始终保留，FTTR / NNP / PON / Mesh 都靠它们
  cat <<'EOF'
# ---- NNP 平台核心（始终保留）----
# NNP 的 apk 由 vhu231/ZWRT-Mod@master 自带（3.0.10-r1），不再用 pin_apk_305.sh 锁 3.0.5
# kmod-mtd-rw 不再内置：勾选 all_kmods 后以独立 apk 发布到自建 NNP kmod 源
# （gh-pages/nnp/packages/packages.adb），需要时 apk add kmod-mtd-rw 即可。
CONFIG_PACKAGE_luci-app-zte-iptv=y
CONFIG_PACKAGE_luci-i18n-zte-iptv-zh-cn=y
CONFIG_PACKAGE_luci-app-prism=y
CONFIG_PACKAGE_luci-app-flowproxy=y
CONFIG_PACKAGE_luci-app-fwupdate=y

# ---- NNP（Native NPU Programmable Offload）核心：必须内置 ----
# ALL_KMODS 只给未选中的 kmod 加 default m；这里显式 =y，确保 NNP 硬件加速与 WED/WOE 不被降级。
CONFIG_PACKAGE_kmod-nnp=y
CONFIG_PACKAGE_nnp-firmware=y
CONFIG_PACKAGE_kmod-zte-nnp-wed=y
CONFIG_PACKAGE_kmod-zte-zx279201=y
CONFIG_PACKAGE_kmod-leds-zx279133-sr=y
CONFIG_PACKAGE_kmod-tun=y

# ---- 宽带接入 / nftables / 流卸载核心（保持路由器常规核心功能）----
CONFIG_PACKAGE_kmod-ppp=y
CONFIG_PACKAGE_kmod-pppoe=y
CONFIG_PACKAGE_kmod-pppox=y
CONFIG_PACKAGE_kmod-slhc=y
CONFIG_PACKAGE_kmod-nf-conntrack=y
CONFIG_PACKAGE_kmod-nft-core=y
CONFIG_PACKAGE_kmod-nft-nat=y
CONFIG_PACKAGE_kmod-nft-offload=y
CONFIG_PACKAGE_kmod-nf-flow=y
CONFIG_PACKAGE_kmod-nf-nat6=y

# ---- G7615AV5 Wi-Fi 驱动栈：显式内置，避免 ALL_KMODS 把它们降为 m ----
# 前 8 个是内核模块；kmod-cfg80211 会把 iw / wireless-regdb 作为硬依赖拉进来，
# 这里一并显式声明，保证刷机后 Wi-Fi 开箱即用，无需 apk 联网补包。
CONFIG_PACKAGE_kmod-cfg80211=y
CONFIG_PACKAGE_kmod-mac80211=y
CONFIG_PACKAGE_kmod-mt76-core=y
CONFIG_PACKAGE_kmod-mt76-connac=y
CONFIG_PACKAGE_kmod-mt7915e=y
CONFIG_PACKAGE_kmod-mt7916-firmware=y
CONFIG_PACKAGE_kmod-hwmon-core=y
CONFIG_PACKAGE_kmod-thermal=y
CONFIG_PACKAGE_iw=y
CONFIG_PACKAGE_wireless-regdb=y

EOF

  # OpenVPN：上游默认内置，这里按勾选显式处理
  if [ "$APP_OPENVPN" = "off" ]; then
    cat <<'EOF'
# ---- OpenVPN 已按要求移除 ----
# CONFIG_PACKAGE_luci-app-openvpn-server is not set
# CONFIG_PACKAGE_openvpn-openssl is not set
# CONFIG_PACKAGE_openvpn-easy-rsa is not set
EOF
    # kmod-crypto-chacha20poly1305 同时是 WireGuard 的依赖；只有不内置 WireGuard 时才关闭
    if ! on "$APP_WIREGUARD_KMOD"; then
      echo '# CONFIG_PACKAGE_kmod-crypto-chacha20poly1305 is not set'
    fi
    echo
  else
    cat <<'EOF'
# ---- OpenVPN（勾选保留）----
CONFIG_PACKAGE_luci-app-openvpn-server=y
CONFIG_PACKAGE_luci-i18n-openvpn-server-zh-cn=y
CONFIG_PACKAGE_openvpn-openssl=y
CONFIG_PACKAGE_openvpn-easy-rsa=y
CONFIG_PACKAGE_kmod-crypto-chacha20poly1305=y
# CONFIG_OPENVPN_openssl_ENABLE_DCO is not set
# NNP：使用标准 kmod-tun（target 默认内置，kmod-nnp 提供 NPU fastpath）；不要选 ovpn-backports DCO

EOF
  fi

  # 上游 Full 的大件：按勾选。i18n 语言包跟随主包，避免"有页面没中文"
  if on "$APP_WINBOX"; then
    cat <<'EOF'
# ---- WinBox 主题（非默认）----
CONFIG_PACKAGE_luci-theme-winbox=y
CONFIG_PACKAGE_luci-theme-winbox-legacy=y
CONFIG_PACKAGE_luci-theme-winbox-addon-zwrt=y
CONFIG_PACKAGE_luci-theme-winbox-addon-lede=y

EOF
  fi
  if on "$APP_SAMBA"; then
    cat <<'EOF'
CONFIG_PACKAGE_luci-app-samba4=y
CONFIG_PACKAGE_luci-i18n-samba4-zh-cn=y
CONFIG_PACKAGE_luci-app-vsftpd=y
CONFIG_PACKAGE_luci-i18n-vsftpd-zh-cn=y
CONFIG_PACKAGE_vsftpd=y
CONFIG_PACKAGE_luci-app-cifs-mount=y
CONFIG_PACKAGE_luci-i18n-cifs-mount-zh-cn=y

EOF
  fi
  if on "$APP_DISKMAN"; then
    echo 'CONFIG_PACKAGE_luci-app-diskman=y'
    echo 'CONFIG_PACKAGE_luci-i18n-diskman-zh-cn=y'
  fi
  if on "$APP_FILETRANSFER"; then
    echo 'CONFIG_PACKAGE_luci-app-filetransfer=y'
    echo 'CONFIG_PACKAGE_luci-i18n-filetransfer-zh-cn=y'
  fi
  if on "$APP_KMS"; then
    echo 'CONFIG_PACKAGE_luci-app-vlmcsd=y'
    echo 'CONFIG_PACKAGE_luci-i18n-vlmcsd-zh-cn=y'
    echo 'CONFIG_PACKAGE_vlmcsd=y'
  fi
  if on "$APP_AUDIT"; then      echo 'CONFIG_PACKAGE_luci-app-zte-audit=y'; fi
  if on "$APP_LUMEN"; then      echo 'CONFIG_PACKAGE_luci-app-lumen=y'; fi
  if on "$APP_UPNP"; then
    echo 'CONFIG_PACKAGE_luci-app-upnp=y'
    echo 'CONFIG_PACKAGE_luci-i18n-upnp-zh-cn=y'
  fi
  if on "$APP_DDNS"; then
    echo 'CONFIG_PACKAGE_luci-app-ddns=y'
    echo 'CONFIG_PACKAGE_luci-i18n-ddns-zh-cn=y'
    echo 'CONFIG_PACKAGE_ddns-scripts-services=y'
  fi
  if on "$APP_WOL"; then
    echo 'CONFIG_PACKAGE_luci-app-wol=y'
    echo 'CONFIG_PACKAGE_luci-i18n-wol-zh-cn=y'
  fi
  if on "$APP_RAMFREE"; then
    echo 'CONFIG_PACKAGE_luci-app-ramfree=y'
    echo 'CONFIG_PACKAGE_luci-i18n-ramfree-zh-cn=y'
  fi
  echo

  # 基础能力
  if on "$APP_ZRAM"; then
    cat <<'EOF'
# ---- 内存与诊断 ----
CONFIG_PACKAGE_zram-swap=y
CONFIG_PACKAGE_kmod-zram=y
CONFIG_PACKAGE_kmod-inet-diag=y
CONFIG_PACKAGE_kmod-tcp-bbr=y
CONFIG_PACKAGE_ucode-mod-socket=y
CONFIG_PACKAGE_ss=y

EOF
  fi
  if on "$APP_USB_STORAGE"; then
    cat <<'EOF'
# ---- USB 存储 ----
CONFIG_PACKAGE_kmod-usb-storage=y
CONFIG_PACKAGE_kmod-usb-storage-extras=y
CONFIG_PACKAGE_kmod-usb-storage-uas=y
CONFIG_PACKAGE_kmod-fs-ext4=y
CONFIG_PACKAGE_kmod-fs-exfat=y
CONFIG_PACKAGE_kmod-fs-ntfs3=y
CONFIG_PACKAGE_kmod-fs-vfat=y
CONFIG_PACKAGE_kmod-fs-cifs=y
CONFIG_PACKAGE_ntfs3-mount=y
CONFIG_PACKAGE_automount=y
CONFIG_PACKAGE_autosamba=y
# USB 网络共享（上游 NNP Full 默认：CDC-ECM / NCM / RNDIS + WDM）
CONFIG_PACKAGE_kmod-usb-net=y
CONFIG_PACKAGE_kmod-usb-net-cdc-ether=y
CONFIG_PACKAGE_kmod-usb-net-cdc-ncm=y
CONFIG_PACKAGE_kmod-usb-net-rndis=y
CONFIG_PACKAGE_kmod-usb-wdm=y

EOF
  fi
  if on "$APP_DIAG"; then
    cat <<'EOF'
# ---- CLI 诊断 ----
CONFIG_PACKAGE_bash=y
CONFIG_PACKAGE_unzip=y
CONFIG_PACKAGE_coreutils-timeout=y
CONFIG_PACKAGE_curl=y
CONFIG_PACKAGE_htop=y
CONFIG_PACKAGE_iperf3=y
CONFIG_PACKAGE_openssh-sftp-server=y
CONFIG_PACKAGE_nano=y
CONFIG_PACKAGE_lsblk=y
CONFIG_PACKAGE_blkid=y

EOF
  fi
  if on "$APP_TTYD"; then
    echo 'CONFIG_PACKAGE_luci-app-ttyd=y'
    echo 'CONFIG_PACKAGE_luci-i18n-ttyd-zh-cn=y'
  fi
}

# ---------- 输出摘要到 stderr（不污染 stdout 的 .config）----------
print_summary() {
  printf '\n=== 本次定制摘要（清单：%s）===\n' "$APPS_CONF" >&2
  printf '  内置  : ' >&2
  for key in $APP_KEYS; do
    eval "val=\${$key:-}"
    [ "$val" = "builtin" ] && printf '%s ' "${key#APP_}" >&2
  done
  printf '\n  iStore: ' >&2
  for key in $APP_KEYS; do
    eval "val=\${$key:-}"
    [ "$val" = "istore" ] && printf '%s ' "${key#APP_}" >&2
  done
  printf '\n  已关闭: ' >&2
  for key in $APP_KEYS; do
    eval "val=\${$key:-}"
    [ "$val" = "off" ] && printf '%s ' "${key#APP_}" >&2
  done
  printf '\n' >&2
}

# ---------- 主流程 ----------
MODE="${1:-file}"
case "$MODE" in
  --print)
    # 给云端 workflow 用：.config 走 stdout，摘要走 stderr
    print_summary
    emit_config
    ;;
  --dry-run)
    # 本机预览：写文件 + 摘要
    print_summary
    emit_config > "$GEN_CONFIG"
    chmod 0644 "$GEN_CONFIG"
    printf '配置已写入: %s\n' "$GEN_CONFIG" >&2
    ;;
  file)
    print_summary
    emit_config > "$GEN_CONFIG"
    chmod 0644 "$GEN_CONFIG"
    printf '配置已写入: %s\n' "$GEN_CONFIG" >&2
    ;;
  *)
    die "未知参数：$MODE（可用：--print / --dry-run / 无参数）"
    ;;
esac
