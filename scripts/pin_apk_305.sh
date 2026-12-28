#!/usr/bin/env bash
# Pin package/system/apk to the 12-26 working 3.0.5 (Makefile-based) release.
# Upstream 7.3.11 security batch bumped apk to 3.0.10 (Meson), whose host tool
# fails to build in this workflow. apk is the runtime package manager used by
# iStore; removing USE_APK would fall back to opkg and trigger a feed file clash
# (luci-app-argon-config vs luci-theme-argon on /usr/share/rpcd/acl.d).
set -euo pipefail

PIN_SHA=ff2945ad1ba175188ba7891f09dd1f7f0cdf7e9c
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

curl -fsSL "https://codeload.github.com/vhu231/ZWRT-Mod/tar.gz/${PIN_SHA}" \
  | tar xz -C "$TMP_DIR" --strip-components=4 "ZWRT-Mod-${PIN_SHA}/package/system/apk"

rm -rf package/system/apk
mkdir -p package/system/apk
cp -a "$TMP_DIR"/. package/system/apk/
echo "[+] Pinned package/system/apk to 3.0.5 @ ${PIN_SHA:0:10}"
