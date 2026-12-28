#!/usr/bin/env bash
# Pin package/system/apk to the 12-26 working 3.0.5 (Makefile-based) release.
# Upstream 7.3.11 security batch bumped apk to 3.0.10 (Meson), whose host tool
# fails to build in this workflow. apk is the runtime package manager used by
# iStore; removing USE_APK would fall back to opkg and trigger a feed file clash
# (luci-app-argon-config vs luci-theme-argon on /usr/share/rpcd/acl.d).
#
# Usage: bash pin_apk_305.sh [ZWRT_DIR]     (default ZWRT_DIR = ".")
#   ZWRT_DIR is the OpenWrt source tree (the clone of vhu231/ZWRT-Mod@next).
#   The script patches ${ZWRT_DIR}/package/system/apk in place, so it MUST be
#   pointed at the real tree. CWD-independent by design.
set -euo pipefail

PIN_SHA=ff2945ad1ba175188ba7891f09dd1f7f0cdf7e9c
ZWRT_DIR="${1:-.}"

# Resolve and validate the target tree before touching anything.
if [ ! -d "${ZWRT_DIR}/package/system" ]; then
  echo "[!!] ${ZWRT_DIR} does not look like an OpenWrt tree (no package/system)" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

curl -fsSL "https://codeload.github.com/vhu231/ZWRT-Mod/tar.gz/${PIN_SHA}" \
  | tar xz -C "$TMP_DIR" --strip-components=4 "ZWRT-Mod-${PIN_SHA}/package/system/apk"

rm -rf "${ZWRT_DIR}/package/system/apk"
mkdir -p "${ZWRT_DIR}/package/system/apk"
cp -a "$TMP_DIR"/. "${ZWRT_DIR}/package/system/apk/"

# Fail loudly if the pin did not actually land on 3.0.5.
VER="$(grep -E '^PKG_VERSION=' "${ZWRT_DIR}/package/system/apk/Makefile" | head -1 | cut -d= -f2)"
if [ "$VER" != "3.0.5" ]; then
  echo "[!!] Pin verification failed: expected PKG_VERSION=3.0.5, got '${VER}'" >&2
  exit 1
fi
echo "[+] Pinned package/system/apk to 3.0.5 @ ${PIN_SHA:0:10} in ${ZWRT_DIR}"
