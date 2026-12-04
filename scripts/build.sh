#!/usr/bin/env bash
set -Eeuo pipefail

KIT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$KIT_DIR/.." && pwd)}"
SOURCE_DIR="${SOURCE_DIR:-$WORKSPACE/immortalwrt}"

bash "$KIT_DIR/scripts/validate-kit.sh"

: > "$WORKSPACE/source-info.txt"

if [[ ! -d "$SOURCE_DIR/.git" ]]; then
    if [[ -e "$SOURCE_DIR" ]]; then
        echo "ERROR: SOURCE_DIR exists but is not a Git checkout: $SOURCE_DIR" >&2
        exit 1
    fi
    git clone --depth 1 --branch v25.12.2 \
        https://github.com/immortalwrt/immortalwrt.git "$SOURCE_DIR"
fi

cd "$SOURCE_DIR"

# The ipq40xx C526A target uses the 32-bit ARM site configuration.
# Restore the exact file from the pinned source when present; otherwise use
# the standard OpenWrt/ImmortalWrt ARM site configuration.
ensure_arm_site_config() {
    local arm_site="$SOURCE_DIR/include/site/arm"

    mkdir -p "$SOURCE_DIR/include/site"

    if git -C "$SOURCE_DIR" cat-file -e HEAD:include/site/arm 2>/dev/null; then
        git -C "$SOURCE_DIR" show HEAD:include/site/arm > "$arm_site"
        echo "Restored include/site/arm from pinned ImmortalWrt source."
    elif [[ ! -s "$arm_site" ]]; then
        echo "Pinned source has no include/site/arm; writing the standard 32-bit ARM site file."
        cat > "$arm_site" <<'ARM_SITE_EOF'
#!/bin/sh
. $TOPDIR/include/site/linux
ac_cv_c_littleendian=${ac_cv_c_littleendian=yes}
ac_cv_c_bigendian=${ac_cv_c_bigendian=no}

ac_cv_sizeof___int64=0
ac_cv_sizeof_char=1
ac_cv_sizeof_int=4
ac_cv_sizeof_int16_t=2
ac_cv_sizeof_int32_t=4
ac_cv_sizeof_int64_t=8
ac_cv_sizeof_long_int=4
ac_cv_sizeof_long_long=8
ac_cv_sizeof_long=4
ac_cv_sizeof_off_t=8
ac_cv_sizeof_short_int=2
ac_cv_sizeof_short=2
ac_cv_sizeof_size_t=4
ac_cv_sizeof_ssize_t=4
ac_cv_sizeof_u_int16_t=2
ac_cv_sizeof_u_int32_t=4
ac_cv_sizeof_u_int64_t=8
ac_cv_sizeof_uint16_t=2
ac_cv_sizeof_uint32_t=4
ac_cv_sizeof_uint64_t=8
ac_cv_sizeof_unsigned_int=4
ac_cv_sizeof_unsigned_long=4
ac_cv_sizeof_unsigned_long_long=8
ac_cv_sizeof_unsigned_short=2
ac_cv_sizeof_void_p=4
ARM_SITE_EOF
    fi

    if [[ ! -s "$SOURCE_DIR/include/site/linux" ]]; then
        echo "ERROR: include/site/linux is missing; refusing to continue." >&2
        exit 1
    fi

    if [[ ! -s "$arm_site" ]] || ! grep -Fq '. $TOPDIR/include/site/linux' "$arm_site"; then
        echo "ERROR: include/site/arm is missing or invalid." >&2
        exit 1
    fi

    chmod 0644 "$arm_site"
    echo "========== ARM SITE CONFIG VERIFIED =========="
    ls -lh "$arm_site"
    sha256sum "$arm_site"
}

ensure_arm_site_config

printf 'IMMORTALWRT_TAG=v25.12.2\nIMMORTALWRT_COMMIT=%s\n' \
    "$(git -C "$SOURCE_DIR" rev-parse HEAD)" >> "$WORKSPACE/source-info.txt"

# Install the C526A LuCI pages through OpenWrt's standard rootfs overlay.
# Wireless temperatures remain in the existing top summary via /sbin/tempinfo.
WIZARD_OVERLAY="$KIT_DIR/rootfs-overlay"
for rel in \
    www/luci-static/resources/view/c526a/wizard.js \
    www/luci-static/resources/view/c526a/guestwifi.js \
    www/luci-static/resources/view/liquid-formula/overview.js \
    www/luci-static/resources/view/liquid-formula/fakehttp.js \
    www/luci-static/resources/view/liquid-formula/fakesip.js \
    www/luci-static/resources/view/liquid-formula/customlogo.js \
    usr/libexec/rpcd/liquid_formula \
    usr/share/rpcd/acl.d/luci-app-liquid-formula.json \
    usr/share/luci/menu.d/luci-app-liquid-formula.json \
    usr/share/rpcd/acl.d/luci-app-c526a-wizard.json \
    usr/share/luci/menu.d/luci-app-c526a-wizard.json \
    sbin/tempinfo; do
    [[ -f "$WIZARD_OVERLAY/$rel" ]] || {
        echo "ERROR: required C526A LuCI overlay file is missing: $WIZARD_OVERLAY/$rel" >&2
        exit 1
    }
done

mkdir -p "$SOURCE_DIR/files"
# Remove remnants from an earlier kit in case SOURCE_DIR is reused locally.
rm -f \
    "$SOURCE_DIR/files/etc/init.d/mt7615_reboot" \
    "$SOURCE_DIR/files/etc/uci-defaults/90-c526a-enable-mt7615-reboot" \
    "$SOURCE_DIR/files/lib/upgrade/c526a-mt7615-sysupgrade" \
    "$SOURCE_DIR/target/linux/ipq40xx/base-files/etc/init.d/mt7615_reboot"
# Retire v10's redundant overview card and RPC helper.
rm -f \
    "$SOURCE_DIR/files/www/luci-static/resources/view/status/include/28_c526a_temp.js" \
    "$SOURCE_DIR/files/usr/libexec/rpcd/luci.c526a_temp"

cp -a "$WIZARD_OVERLAY/." "$SOURCE_DIR/files/"
chmod 0755 "$SOURCE_DIR/files/sbin/tempinfo"
chmod 0755 "$SOURCE_DIR/files/usr/libexec/rpcd/liquid_formula"

# Remove stale package copies; the wizard is an overlay, not a separate package.
rm -rf "$SOURCE_DIR/package/luci-app-c526a-wizard" \
    "$SOURCE_DIR/package/feeds/c526a_local/luci-app-c526a-wizard"

# -----------------------------------------------------------------------------
# Prepare third-party feed sources.
# -----------------------------------------------------------------------------
LIQUID_SRC="$WORKSPACE/SingBox-Formula"
if [[ ! -d "$LIQUID_SRC/.git" ]]; then
    rm -rf "$LIQUID_SRC"
    git clone --depth 1 https://github.com/crackerfly/SingBox-Formula.git "$LIQUID_SRC"
else
    git -C "$LIQUID_SRC" fetch --depth 1 origin main
    git -C "$LIQUID_SRC" checkout -q FETCH_HEAD
fi

[[ -d "$LIQUID_SRC/openwrt-feed/liquid-formula" ]] || {
    echo "ERROR: Liquid Formula OpenWrt feed is missing" >&2
    exit 1
}
[[ -d "$LIQUID_SRC/openwrt-feed/luci-app-liquid-formula" ]] || {
    echo "ERROR: Liquid Formula LuCI feed is missing" >&2
    exit 1
}
printf 'LIQUID_FORMULA_COMMIT=%s\n' \
    "$(git -C "$LIQUID_SRC" rev-parse HEAD)" >> "$WORKSPACE/source-info.txt"

# Argon 3.1.0 is a standalone package repository; wrap it as a one-package feed.
ARGON_SRC="$WORKSPACE/luci-theme-argon-src"
ARGON_FEED="$WORKSPACE/argon-feed"
if [[ ! -d "$ARGON_SRC/.git" ]]; then
    rm -rf "$ARGON_SRC"
    git clone --depth 1 --branch v3.1.0 \
        https://github.com/jerrykuku/luci-theme-argon.git "$ARGON_SRC"
else
    git -C "$ARGON_SRC" fetch --depth 1 origin tag v3.1.0
    git -C "$ARGON_SRC" checkout -q v3.1.0
fi

rm -rf "$ARGON_FEED"
mkdir -p "$ARGON_FEED/luci-theme-argon"
git -C "$ARGON_SRC" archive --format=tar v3.1.0 | tar -xf - -C "$ARGON_FEED/luci-theme-argon"
printf 'ARGON_COMMIT=%s\n' \
    "$(git -C "$ARGON_SRC" rev-parse v3.1.0)" >> "$WORKSPACE/source-info.txt"

# Put PassWall feeds first so their packages take precedence over stock duplicates.
python3 - "$WORKSPACE/SingBox-Formula/openwrt-feed" "$ARGON_FEED" <<'PYFEEDS'
from pathlib import Path
import sys

feed_file = Path("feeds.conf.default")
liquid_source = Path(sys.argv[1]).resolve()
argon_source = Path(sys.argv[2]).resolve()
if not feed_file.exists():
    raise SystemExit("ERROR: feeds.conf.default not found")

required = [
    "src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git;main",
    "src-git passwall_luci https://github.com/Openwrt-Passwall/openwrt-passwall.git;main",
    f"src-link argon {argon_source}",
    f"src-link liquid_formula {liquid_source}",
]
existing = feed_file.read_text().splitlines()
# Remove old copies and prepend the required lines in the intended precedence.
remaining = [line for line in existing if line not in required]
feed_file.write_text("\n".join(required + remaining).rstrip() + "\n")
print("Configured PassWall, Argon 3.1.0 and Liquid Formula feeds")
PYFEEDS

# -----------------------------------------------------------------------------
# Verify GitHub connectivity, then update and install feeds.
# -----------------------------------------------------------------------------
export GIT_TERMINAL_PROMPT=0

echo "========== PASSWALL PACKAGE FEED TEST =========="
timeout 60s git ls-remote --exit-code \
    https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git \
    refs/heads/main

echo "========== PASSWALL LUCI FEED TEST =========="
timeout 60s git ls-remote --exit-code \
    https://github.com/Openwrt-Passwall/openwrt-passwall.git \
    refs/heads/main

echo "========== START FEEDS UPDATE =========="
export GIT_TRACE=1
export GIT_CURL_VERBOSE=1
timeout 900s ./scripts/feeds update -a
unset GIT_TRACE
unset GIT_CURL_VERBOSE

echo "========== ALL FEEDS UPDATED SUCCESSFULLY =========="

./scripts/feeds install -a
# Explicitly install the Rust host package definition from the packages feed.
./scripts/feeds install -p packages rust

RUST_FEED_MAKEFILE="$SOURCE_DIR/feeds/packages/lang/rust/Makefile"
RUST_PACKAGE_LINK="$SOURCE_DIR/package/feeds/packages/rust"
[[ -f "$RUST_FEED_MAKEFILE" ]] || {
    echo "ERROR: Rust source Makefile is missing: $RUST_FEED_MAKEFILE" >&2
    exit 1
}
[[ -f "$RUST_PACKAGE_LINK/Makefile" ]] || {
    echo "ERROR: Rust feed package link is missing: $RUST_PACKAGE_LINK/Makefile" >&2
    exit 1
}
echo "Rust feed link: $(readlink -f "$RUST_PACKAGE_LINK")"

# Disable Rust's prebuilt CI LLVM download. This avoids the upstream CI artifact
# URL returning 404; Rust will build LLVM locally using the feed recipe.
python3 - "$RUST_FEED_MAKEFILE" <<'PYRUST'
from pathlib import Path
import re
import sys

p = Path(sys.argv[1])
s = p.read_text()
if not re.search(r"(?m)^\s*PKG_NAME\s*:=\s*rust\s*$", s):
    raise SystemExit(f"ERROR: unexpected Rust Makefile: {p}")

setting = "--set=llvm.download-ci-llvm=false"
line_pattern = re.compile(
    r"(?m)^([ \t]*)--set=llvm\.download-ci-llvm=(?:true|false)([ \t]*\\?)$"
)
matches = list(line_pattern.finditer(s))
if len(matches) > 1:
    raise SystemExit("ERROR: multiple LLVM CI download settings found in Rust Makefile")
if matches:
    s = line_pattern.sub(lambda m: f"{m.group(1)}{setting}{m.group(2)}", s, count=1)
elif setting not in s:
    anchor = "$(TARGET_CONFIGURE_ARGS)"
    if s.count(anchor) != 1:
        raise SystemExit("ERROR: cannot locate unique TARGET_CONFIGURE_ARGS in Rust Makefile")
    s = s.replace(anchor, setting + " \\\n\t" + anchor, 1)

if s.count(setting) != 1:
    raise SystemExit("ERROR: Rust LLVM setting is missing or duplicated")
p.write_text(s)
print("Rust CI LLVM download disabled; local LLVM build selected.")
PYRUST

grep -n -B2 -A2 -- '--set=llvm.download-ci-llvm=false' "$RUST_FEED_MAKEFILE"

# Apply the Xray version pin required by the packages-feed Go toolchain.
XRAY_MAKEFILE="$SOURCE_DIR/feeds/passwall_packages/xray-core/Makefile"
python3 - "$XRAY_MAKEFILE" <<'PYXRAY'
from pathlib import Path
import re
import sys

p = Path(sys.argv[1])
if not p.is_file():
    raise SystemExit(f"ERROR: PassWall xray-core Makefile not found: {p}")
s = p.read_text()
if not re.search(r"(?m)^\s*PKG_NAME\s*:=\s*xray-core\s*$", s, re.IGNORECASE):
    raise SystemExit("ERROR: unexpected xray-core Makefile; refusing to patch")
if not any(url in s for url in (
    "github.com/XTLS/Xray-core",
    "github.com/xtls/Xray-core",
    "codeload.github.com/XTLS/Xray-core",
)):
    raise SystemExit("ERROR: xray-core source URL was not recognized; refusing to patch")

for key, value in (
    ("PKG_VERSION", "26.7.28"),
    ("PKG_HASH", "a9afe86349c7bd3e6cae60125e62a5ada09d102e1a2760623e77c24a84dbfb46"),
):
    pattern = rf"(?m)^\s*{key}\s*:=.*$"
    matches = list(re.finditer(pattern, s))
    if len(matches) != 1:
        raise SystemExit(f"ERROR: expected one {key} line in {p}, found {len(matches)}")
    s = re.sub(pattern, f"{key}:={value}", s, count=1, flags=re.M)

p.write_text(s)
print("Pinned PassWall xray-core to v26.7.28 for the Go 1.26.8 toolchain.")
PYXRAY

# Translate the Liquid Formula LuCI views before configuring/building packages.
python3 "$KIT_DIR/scripts/patch-liquid-formula-zh.py" \
    "$SOURCE_DIR/feeds/liquid_formula/luci-app-liquid-formula"
python3 "$KIT_DIR/scripts/audit-liquid-formula-zh.py" \
    "$SOURCE_DIR/feeds/liquid_formula/luci-app-liquid-formula" || \
    echo "WARNING: Liquid Formula translation audit could not complete; continuing." >&2

# Confirm required feed package directories exist.
for pkgdir in \
    feeds/passwall_luci/luci-app-passwall \
    feeds/argon/luci-theme-argon \
    feeds/liquid_formula/liquid-formula \
    feeds/liquid_formula/luci-app-liquid-formula; do
    [[ -d "$SOURCE_DIR/$pkgdir" ]] || {
        echo "ERROR: required feed package was not installed: $pkgdir" >&2
        exit 1
    }
done

# Apply C526A-specific DTS, upgrade, MT7615 and related customizations.
bash "$KIT_DIR/scripts/apply-c526a.sh" "$SOURCE_DIR"

# Make sure custom scripts did not remove the ARM autoconf site file.
ensure_arm_site_config

grep -Fq 'lan) ipad=${ipaddr:-"192.168.5.1"} ;;' \
    "$SOURCE_DIR/package/base-files/files/bin/config_generate" || {
    echo "ERROR: config_generate does not use 192.168.5.1 as the clean-install LAN fallback" >&2
    exit 1
}

# Use the repository's complete configuration, then regenerate package metadata
# and resolve Kconfig dependencies with the installed feeds available.
cp "$KIT_DIR/.config" "$SOURCE_DIR/.config"
rm -f \
    "$SOURCE_DIR/tmp/.packageinfo" \
    "$SOURCE_DIR/tmp/.packagedeps" \
    "$SOURCE_DIR/tmp/.packageauxvars" \
    "$SOURCE_DIR/tmp/.packageusergroup" \
    "$SOURCE_DIR/tmp/.config-feeds.in" \
    "$SOURCE_DIR/tmp/.config-package.in"

make -s prepare-tmpinfo
make defconfig

# Verify configuration and Rust package discovery before compiling.
echo "========== C526A BUILD ENVIRONMENT CHECK =========="
echo "EXPECTED_TARGET_ARCH=arm (HiWiFi C526A / IPQ4019)"
[[ -s "$SOURCE_DIR/include/site/arm" ]] || {
    echo "ERROR: ARM site configuration missing after defconfig" >&2
    exit 1
}

echo "========== RUST TOOLCHAIN MODE =========="
grep -E '^CONFIG_(USE_RUST_TOOLCHAIN|RUST_TOOLCHAIN_[A-Z_]+)=y$' .config || true
if grep -qx 'CONFIG_USE_RUST_TOOLCHAIN=y' .config; then
    echo "ERROR: CONFIG_USE_RUST_TOOLCHAIN=y; this script expects the packages-feed rust/host mode." >&2
    echo "Disable the separate Rust toolchain selection or adjust this build flow." >&2
    exit 1
fi

echo "========== RUST FEED REGISTRATION =========="
[[ -f "$RUST_PACKAGE_LINK/Makefile" ]] || {
    echo "ERROR: Rust Makefile link disappeared after metadata preparation" >&2
    exit 1
}
readlink -f "$RUST_PACKAGE_LINK"

# Build the packages-feed host Rust compiler first. Do not run a separate clean:
# this is a fresh GitHub Actions runner, and the earlier clean command only
# obscured the actual prerequisite failure.
echo "========== BUILD RUST HOST TOOLCHAIN =========="
make -j1 package/feeds/packages/rust/host/compile V=s

# Locate rustc under the target staging directory. In packages-feed mode Rust's
# Makefile installs to $(STAGING_DIR)/host, not necessarily staging_dir/host.
RUST_TARGET="armv7-unknown-linux-musleabihf"
RUST_STD_OK=0
while IFS= read -r -d '' RUSTC; do
    [[ -x "$RUSTC" ]] || continue
    echo "----- Rust compiler: $RUSTC -----"
    "$RUSTC" --version
    SYSROOT="$($RUSTC --print sysroot)"
    LIBDIR="$($RUSTC --print target-libdir --target="$RUST_TARGET")"
    echo "SYSROOT=$SYSROOT"
    echo "TARGET=$RUST_TARGET"
    echo "TARGET_LIBDIR=$LIBDIR"
    shopt -s nullglob
    CORE_FILES=("$LIBDIR"/libcore-*.rlib)
    if (( ${#CORE_FILES[@]} > 0 )); then
        printf 'Found ARM core library: %s\n' "${CORE_FILES[@]}"
        RUST_STD_OK=1
        break
    fi
done < <(find "$SOURCE_DIR/staging_dir" \( -type f -o -type l \) -name rustc -print0)

if [[ "$RUST_STD_OK" -ne 1 ]]; then
    echo "ERROR: ARM Rust libcore not found in any installed Rust sysroot." >&2
    echo "Rust host build completed but target standard library is unavailable." >&2
    exit 1
fi

echo "========== RUST HOST AND ARM STD CHECK PASSED =========="

# Verify required applications survived make defconfig.
for symbol in \
    CONFIG_PACKAGE_luci-i18n-base-zh-cn \
    CONFIG_PACKAGE_luci-i18n-passwall-zh-cn \
    CONFIG_PACKAGE_luci-app-firewall \
    CONFIG_PACKAGE_luci-i18n-firewall-zh-cn \
    CONFIG_PACKAGE_luci-app-passwall \
    CONFIG_PACKAGE_luci-app-passwall_Nftables_Transparent_Proxy \
    CONFIG_PACKAGE_luci-app-passwall_INCLUDE_SingBox \
    CONFIG_PACKAGE_luci-app-passwall_INCLUDE_Xray \
    CONFIG_PACKAGE_luci-app-passwall_INCLUDE_Shadowsocks_Rust_Client \
    CONFIG_PACKAGE_luci-compat \
    CONFIG_PACKAGE_kmod-nft-socket \
    CONFIG_PACKAGE_kmod-nft-tproxy \
    CONFIG_PACKAGE_kmod-nf-socket \
    CONFIG_PACKAGE_kmod-nf-tproxy \
    CONFIG_PACKAGE_kmod-nft-nat \
    CONFIG_PACKAGE_kmod-tun \
    CONFIG_PACKAGE_kmod-inet-diag \
    CONFIG_PACKAGE_kmod-netlink-diag \
    CONFIG_PACKAGE_liquid-formula \
    CONFIG_PACKAGE_luci-app-liquid-formula \
    CONFIG_PACKAGE_luci-app-ddns \
    CONFIG_PACKAGE_luci-proto-ipv6 \
    CONFIG_PACKAGE_zerotier \
    CONFIG_PACKAGE_luci-theme-argon \
    CONFIG_PACKAGE_kmod-usb-storage \
    CONFIG_PACKAGE_kmod-fs-ext4 \
    CONFIG_PACKAGE_kmod-fs-vfat \
    CONFIG_PACKAGE_kmod-fs-exfat \
    CONFIG_PACKAGE_kmod-fs-ntfs3 \
    CONFIG_PACKAGE_block-mount \
    CONFIG_PACKAGE_usbutils \
    CONFIG_PACKAGE_e2fsprogs; do
    if ! grep -qx "${symbol}=y" .config; then
        echo "ERROR: make defconfig did not retain ${symbol}=y; check .config and package dependencies" >&2
        exit 1
    fi
done

# Build the exact previously failing Rust package separately, with verbose logs.
echo "========== TEST SHADOWSOCKS RUST PACKAGE =========="
make -j1 package/feeds/passwall_packages/shadowsocks-rust/compile V=s
echo "========== SHADOWSOCKS RUST BUILD PASSED =========="

# Download remaining sources and build the complete firmware.
make download -j8
make -j2 V=s

# -----------------------------------------------------------------------------
# Post-build validation.
# -----------------------------------------------------------------------------
IMAGE_DIR="bin/targets/ipq40xx/generic"

# Fail rather than emit an image where ath10k cannot find QCA4019 board data.
BDF_IN_ROOT="$(find build_dir -type f -path '*/root-ipq40xx/lib/firmware/ath10k/QCA4019/hw1.0/board-2.bin' -print -quit)"
if [[ -z "$BDF_IN_ROOT" || ! -s "$BDF_IN_ROOT" ]]; then
    echo "ERROR: C526A rootfs is missing QCA4019 board-2.bin" >&2
    exit 1
fi

python3 - "$BDF_IN_ROOT" <<'PYBDF'
from pathlib import Path
import hashlib
import sys

p = Path(sys.argv[1])
data = p.read_bytes()
blob_sha = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
expected = "ce91af5b144d1238ca4eb35dcfdf34c537f9cc7a"
if len(data) != 24300 or blob_sha != expected:
    raise SystemExit(f"ERROR: wrong C526A board-2.bin: bytes={len(data)} git_blob_sha1={blob_sha}")
print(f"Verified C526A board-2.bin: {len(data)} bytes, git blob SHA-1 {blob_sha}")
PYBDF

ROOTFS_DIR="${BDF_IN_ROOT%/lib/firmware/ath10k/QCA4019/hw1.0/board-2.bin}"

# Verify v10's duplicate overview card/backend are absent.
for obsolete in \
    "$ROOTFS_DIR/www/luci-static/resources/view/status/include/28_c526a_temp.js" \
    "$ROOTFS_DIR/usr/libexec/rpcd/luci.c526a_temp"; do
    [[ ! -e "$obsolete" ]] || {
        echo "ERROR: obsolete standalone wireless-temperature component remains: $obsolete" >&2
        exit 1
    }
done

[[ -f "$ROOTFS_DIR/www/luci-static/resources/view/c526a/guestwifi.js" ]] || {
    echo "ERROR: C526A guest Wi-Fi LuCI page is missing from image rootfs" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/usr/share/luci/menu.d/luci-app-c526a-wizard.json" ]] || {
    echo "ERROR: C526A LuCI menu definition is missing from image rootfs" >&2
    exit 1
}

# Verify MT7615 protection paths: ordinary soft reboot and sysupgrade stage2.
[[ -x "$ROOTFS_DIR/etc/init.d/mt7615_reboot" ]] || {
    echo "ERROR: C526A MT7615 reboot service is missing or not executable" >&2
    exit 1
}
[[ -x "$ROOTFS_DIR/etc/uci-defaults/95-c526a-enable-mt7615-reboot" ]] || {
    echo "ERROR: C526A MT7615 reboot service enable script is missing or not executable" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/lib/upgrade/99-c526a-mt7615.sh" ]] || {
    echo "ERROR: C526A MT7615 stage2 pre-upgrade hook is missing" >&2
    exit 1
}
grep -Fq '# C526A MT7615 pre-upgrade failure guard' "$ROOTFS_DIR/lib/upgrade/stage2" || {
    echo "ERROR: stage2 does not abort if MT7615 pre-upgrade hook fails" >&2
    exit 1
}
grep -Fq '        echo "<3>C526A: MT7615 safe unload failed; aborting firmware write" > /dev/kmsg' \
    "$ROOTFS_DIR/lib/upgrade/stage2" || {
    echo "ERROR: stage2 guard echo command is malformed or missing" >&2
    exit 1
}
grep -Fq '        exit 1' "$ROOTFS_DIR/lib/upgrade/stage2" || {
    echo "ERROR: stage2 does not exit when MT7615 unload fails" >&2
    exit 1
}
grep -Fq 'mt7615e unloaded successfully before sysupgrade image write' \
    "$ROOTFS_DIR/lib/upgrade/99-c526a-mt7615.sh" || {
    echo "ERROR: C526A stage2 hook success check is missing" >&2
    exit 1
}

[[ -x "$ROOTFS_DIR/sbin/tempinfo" ]] || {
    echo "ERROR: C526A /sbin/tempinfo is missing or not executable" >&2
    exit 1
}
grep -Fq 'C526A overview temperature summary' "$ROOTFS_DIR/sbin/tempinfo" || {
    echo "ERROR: /sbin/tempinfo is not the C526A hwmon-aware override" >&2
    exit 1
}
grep -Fq 'WiFi: %s\n' "$ROOTFS_DIR/sbin/tempinfo" || {
    echo "ERROR: C526A /sbin/tempinfo output formatter is missing" >&2
    exit 1
}

if grep -Eq 'C526A 快速设置向导|C526A 访客 Wi-Fi' \
    "$ROOTFS_DIR/usr/share/luci/menu.d/luci-app-c526a-wizard.json"; then
    echo "ERROR: old C526A-prefixed menu titles remain in staged rootfs" >&2
    exit 1
fi

# Verify Liquid Formula UI, menu/ACL and rpcd executable.
for view in overview fakehttp fakesip customlogo; do
    [[ -s "$ROOTFS_DIR/www/luci-static/resources/view/liquid-formula/$view.js" ]] || {
        echo "ERROR: Liquid Formula $view LuCI view is missing from image rootfs" >&2
        exit 1
    }
done
[[ -x "$ROOTFS_DIR/usr/libexec/rpcd/liquid_formula" ]] || {
    echo "ERROR: Liquid Formula rpcd backend is missing or not executable" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/usr/share/rpcd/acl.d/luci-app-liquid-formula.json" ]] || {
    echo "ERROR: Liquid Formula rpcd ACL is missing" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/usr/share/luci/menu.d/luci-app-liquid-formula.json" ]] || {
    echo "ERROR: Liquid Formula LuCI menu definition is missing" >&2
    exit 1
}
grep -Fq "_('默认管理地址为 ') + currentLanIP" \
    "$ROOTFS_DIR/www/luci-static/resources/view/c526a/wizard.js" || {
    echo "ERROR: dynamic current LAN address description is missing from image" >&2
    exit 1
}
grep -Fq 'HiWiFi-X' "$ROOTFS_DIR/www/luci-static/resources/view/c526a/guestwifi.js" || {
    echo "ERROR: guest Wi-Fi default SSID is missing from image" >&2
    exit 1
}

# Validate generated manifest and firmware images.
MANIFEST="$(find "$IMAGE_DIR" -maxdepth 1 -type f -name '*.manifest' -print -quit)"
[[ -n "$MANIFEST" ]] || {
    echo "ERROR: target package manifest was not generated" >&2
    exit 1
}
FACTORY="$(find "$IMAGE_DIR" -maxdepth 1 -type f -name '*hiwifi_c526a*factory.ubi' -print -quit)"
SYSUPGRADE="$(find "$IMAGE_DIR" -maxdepth 1 -type f -name '*hiwifi_c526a*sysupgrade.bin' -print -quit)"
[[ -n "$FACTORY" ]] || {
    echo "ERROR: factory.ubi for hiwifi_c526a was not generated" >&2
    exit 1
}
[[ -n "$SYSUPGRADE" ]] || {
    echo "ERROR: sysupgrade.bin for hiwifi_c526a was not generated" >&2
    exit 1
}

for pkg in \
    liquid-formula \
    luci-app-liquid-formula \
    luci-i18n-base-zh-cn \
    luci-i18n-passwall-zh-cn \
    kmod-usb-storage \
    kmod-fs-ext4 \
    kmod-fs-vfat \
    kmod-fs-exfat \
    kmod-fs-ntfs3 \
    block-mount \
    usbutils \
    e2fsprogs; do
    grep -qE "^${pkg}[[:space:]]" "$MANIFEST" || {
        echo "ERROR: expected package missing from firmware manifest: ${pkg}" >&2
        exit 1
    }
done

printf 'Factory image: %s\nSysupgrade image: %s\n' "$FACTORY" "$SYSUPGRADE"
echo "========== C526A FIRMWARE BUILD AND VALIDATION PASSED =========="
