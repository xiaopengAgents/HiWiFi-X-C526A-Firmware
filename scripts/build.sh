#!/usr/bin/env bash
set -Eeuo pipefail

KIT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$KIT_DIR/.." && pwd)}"
SOURCE_DIR="${SOURCE_DIR:-$WORKSPACE/immortalwrt}"

bash "$KIT_DIR/scripts/validate-kit.sh"

: > "$WORKSPACE/source-info.txt"
if [[ ! -d "$SOURCE_DIR/.git" ]]; then
	git clone --depth 1 --branch v25.12.2 https://github.com/immortalwrt/immortalwrt.git "$SOURCE_DIR"
fi

cd "$SOURCE_DIR"

# ==================== C526A ARM site configuration repair ====================

ARM_SITE="$SOURCE_DIR/include/site/arm"

echo "========== ARM SITE CONFIG PRECHECK =========="

mkdir -p "$SOURCE_DIR/include/site"

if [[ ! -s "$ARM_SITE" ]]; then
    echo "WARNING: ARM site config missing; restoring standard ARM configuration."

    cat > "$ARM_SITE" <<'EOF'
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
EOF
fi

if [[ ! -s "$SOURCE_DIR/include/site/linux" ]]; then
    echo "ERROR: include/site/linux is also missing"
    exit 1
fi

if ! grep -q 'include/site/linux' "$ARM_SITE"; then
    echo "ERROR: ARM site configuration is invalid"
    exit 1
fi

echo "========== ARM SITE CONFIG VERIFIED =========="
ls -l "$ARM_SITE"
sha256sum "$ARM_SITE"

# ==================== End ARM site configuration repair ====================

printf 'IMMORTALWRT_TAG=v25.12.2\nIMMORTALWRT_COMMIT=%s\n' "$(git rev-parse HEAD)" >> "$WORKSPACE/source-info.txt"

# Install the C526A LuCI pages through OpenWrt's standard rootfs overlay.
# Wireless temperatures are already shown in the existing top summary bar via
# /sbin/tempinfo, so do not install a duplicate overview widget or its RPC helper.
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
# Retire v10's redundant overview card and RPC helper even if SOURCE_DIR is reused.
rm -f \
    "$SOURCE_DIR/files/www/luci-static/resources/view/status/include/28_c526a_temp.js" \
    "$SOURCE_DIR/files/usr/libexec/rpcd/luci.c526a_temp"
cp -a "$WIZARD_OVERLAY/." "$SOURCE_DIR/files/"
chmod 0755 "$SOURCE_DIR/files/sbin/tempinfo"
chmod 0755 "$SOURCE_DIR/files/usr/libexec/rpcd/liquid_formula"
# Remove stale package copies; the wizard is an overlay, not a separate APK package.
rm -rf "$SOURCE_DIR/package/luci-app-c526a-wizard" \
    "$SOURCE_DIR/package/feeds/c526a_local/luci-app-c526a-wizard"

# Add feeds required by this .config BEFORE running feeds update/install.
# PassWall's upstream README recommends placing its feeds before stock feeds
# so the current PassWall packages win over older duplicates.
LIQUID_SRC="$WORKSPACE/SingBox-Formula"
if [[ ! -d "$LIQUID_SRC/.git" ]]; then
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
printf 'LIQUID_FORMULA_COMMIT=%s\n' "$(git -C "$LIQUID_SRC" rev-parse HEAD)" >> "$WORKSPACE/source-info.txt"

# Argon 3.1.0 is a standalone package repository, so wrap it as a one-package
# feed instead of pointing feeds.conf.default directly at a package root.
ARGON_SRC="$WORKSPACE/luci-theme-argon-src"
ARGON_FEED="$WORKSPACE/argon-feed"
if [[ ! -d "$ARGON_SRC/.git" ]]; then
    git clone --depth 1 --branch v3.1.0 https://github.com/jerrykuku/luci-theme-argon.git "$ARGON_SRC"
else
    git -C "$ARGON_SRC" fetch --depth 1 origin tag v3.1.0
    git -C "$ARGON_SRC" checkout -q v3.1.0
fi
rm -rf "$ARGON_FEED"
mkdir -p "$ARGON_FEED/luci-theme-argon"
git -C "$ARGON_SRC" archive --format=tar v3.1.0 | tar -xf - -C "$ARGON_FEED/luci-theme-argon"
printf 'ARGON_COMMIT=%s\n' "$(git -C "$ARGON_SRC" rev-parse v3.1.0)" >> "$WORKSPACE/source-info.txt"

python3 - "$WORKSPACE/SingBox-Formula/openwrt-feed" "$ARGON_FEED" <<'PYFEEDS'
from pathlib import Path
import sys
feed_file = Path("feeds.conf.default")
liquid_source = Path(sys.argv[1]).resolve()
argon_source = Path(sys.argv[2]).resolve()
if not feed_file.exists():
    raise SystemExit("ERROR: feeds.conf.default not found")
existing = feed_file.read_text().splitlines()
required = [
    "src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git;main",
    "src-git passwall_luci https://github.com/Openwrt-Passwall/openwrt-passwall.git;main",
    f"src-link argon {argon_source}",
    f"src-link liquid_formula {liquid_source}",
]
# Feed order matters for duplicate package names; these entries go first.
missing = [line for line in required if line not in existing]
if missing:
    feed_file.write_text("\n".join(missing + existing).rstrip() + "\n")
print("Configured PassWall, Argon 3.1.0 and Liquid Formula feeds")
PYFEEDS

# ==================== PassWall Feed connectivity check ====================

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


# ==================== C526A Rust feed registration repair ====================

echo "========== VERIFY RUST FEED SOURCE =========="

RUST_FEED="$SOURCE_DIR/feeds/packages/lang/rust"
RUST_LINK="$SOURCE_DIR/package/feeds/packages/rust"

if [[ ! -f "$RUST_FEED/Makefile" ]]; then
    echo "ERROR: Rust source Makefile is missing"
    exit 1
fi

echo "Rust source:"
ls -l "$RUST_FEED/Makefile"

echo "========== REGISTER RUST PACKAGE LINK =========="

mkdir -p "$SOURCE_DIR/package/feeds/packages"

if [[ -e "$RUST_LINK" && ! -L "$RUST_LINK" ]]; then
    echo "ERROR: Rust package destination exists but is not a symlink"
    ls -ld "$RUST_LINK"
    exit 1
fi

# Same relative symlink layout used by scripts/feeds.
ln -sfn ../../../feeds/packages/lang/rust "$RUST_LINK"

if [[ ! -f "$RUST_LINK/Makefile" ]]; then
    echo "ERROR: Rust package symlink is invalid"
    exit 1
fi

echo "Rust package symlink:"
ls -ld "$RUST_LINK"
readlink -f "$RUST_LINK"

echo "========== REFRESH PACKAGE METADATA =========="

rm -f \
    "$SOURCE_DIR/tmp/.packageinfo" \
    "$SOURCE_DIR/tmp/.packagedeps"

make -s prepare-tmpinfo

if [[ ! -s "$SOURCE_DIR/tmp/.packageinfo" ]]; then
    echo "ERROR: package metadata was not regenerated"
    exit 1
fi

echo "========== VERIFY RUST HOST DEPENDENCY =========="

grep -n -E 'rust/host|rustc-' \
    "$SOURCE_DIR/tmp/.packageinfo" \
    "$SOURCE_DIR/tmp/.packagedeps" 2>/dev/null || true

echo "========== RUST FEED REGISTRATION CHECK COMPLETE =========="

# ==================== End Rust registration repair ====================


# ==================== Explicitly install Rust host package ====================

echo "========== INSTALL RUST HOST FEED PACKAGE =========="

# Explicitly register Rust from the packages feed.
./scripts/feeds install -p packages rust

# Verify the original feed Makefile exists.
RUST_FEED_MAKEFILE="$SOURCE_DIR/feeds/packages/lang/rust/Makefile"

if [[ ! -f "$RUST_FEED_MAKEFILE" ]]; then
    echo "ERROR: Rust Makefile is missing from packages feed"
    exit 1
fi

# Verify the feed package has been linked into the build tree.
RUST_PACKAGE_LINK="$SOURCE_DIR/package/feeds/packages/rust"

if [[ ! -f "$RUST_PACKAGE_LINK/Makefile" ]]; then
    echo "ERROR: Rust package was not registered in package/feeds/packages"
    echo "Expected: $RUST_PACKAGE_LINK/Makefile"
    exit 1
fi

echo "Rust package link:"
ls -l "$RUST_PACKAGE_LINK"

echo "Resolved Rust package path:"
readlink -f "$RUST_PACKAGE_LINK"

echo "========== RUST HOST PACKAGE REGISTRATION PASSED =========="

# ==================== End Rust host registration ====================


# ==================== Fix Rust CI LLVM 404 ====================

RUST_MAKEFILE="$SOURCE_DIR/feeds/packages/lang/rust/Makefile"

python3 - "$RUST_MAKEFILE" <<'PYRUST'
from pathlib import Path
import re
import sys

p = Path(sys.argv[1])

if not p.is_file():
    raise SystemExit(f"ERROR: Rust Makefile not found: {p}")

s = p.read_text()

if not re.search(r"(?m)^\s*PKG_NAME\s*:=\s*rust\s*$", s):
    raise SystemExit("ERROR: unexpected Rust Makefile; refusing to patch")

pattern = re.compile(
    r"(?ms)(^HOST_CONFIGURE_ARGS\s*=\s*\\\s*\n)(.*?)(?=^define Host/Uninstall\b)"
)

m = pattern.search(s)

if not m:
    raise SystemExit("ERROR: HOST_CONFIGURE_ARGS block not found")

body = m.group(2)

# Remove any existing true/false setting to avoid duplicates.
body = re.sub(
    r"(?m)^[ \t]*--set=llvm\.download-ci-llvm=(?:true|false)[ \t]*\\?[ \t]*\r?\n",
    "",
    body
)

if body.count("$(TARGET_CONFIGURE_ARGS)") != 1:
    raise SystemExit("ERROR: unexpected TARGET_CONFIGURE_ARGS entry")

# Force Rust to build LLVM locally instead of downloading CI artifacts.
body = body.replace(
    "$(TARGET_CONFIGURE_ARGS)",
    "--set=llvm.download-ci-llvm=false \\\n\n$(TARGET_CONFIGURE_ARGS)",
    1
)

new_block = m.group(1) + body

if new_block.count("--set=llvm.download-ci-llvm=false") != 1:
    raise SystemExit("ERROR: LLVM setting verification failed")

s = s[:m.start()] + new_block + s[m.end():]
p.write_text(s)

print("Rust LLVM CI download disabled successfully.")
print("Rust will build LLVM locally.")
PYRUST

grep -n -B3 -A3 -- \
    '--set=llvm.download-ci-llvm=false' "$RUST_MAKEFILE"

echo "========== RUST LLVM FIX VERIFIED =========="
# ==================== End Rust CI LLVM Fix ====================


# Translate the Liquid Formula LuCI views before configuring/building packages.
python3 "$KIT_DIR/scripts/patch-liquid-formula-zh.py" "$SOURCE_DIR/feeds/liquid_formula/luci-app-liquid-formula"
# Heuristic translation audit: report remaining English labels for review, but do not fail the build.
python3 "$KIT_DIR/scripts/audit-liquid-formula-zh.py" "$SOURCE_DIR/feeds/liquid_formula/luci-app-liquid-formula" || \
    echo "WARNING: Liquid Formula translation audit could not complete; continuing the firmware build" >&2

# ImmortalWrt 25.12.2's packages feed builds Go 1.26.8. Xray-core >= 26.9.8
# requires Go 1.27, so pin PassWall's xray-core recipe to v26.7.28 (go 1.26)
# rather than mutating go.mod or trying to let GOTOOLCHAIN download a toolchain.
XRAY_MAKEFILE="$SOURCE_DIR/feeds/passwall_packages/xray-core/Makefile"
python3 - "$XRAY_MAKEFILE" <<'PYXRAY'
from pathlib import Path
import re, sys
p = Path(sys.argv[1])
if not p.is_file():
    raise SystemExit(f"ERROR: PassWall xray-core Makefile not found: {p}")
s = p.read_text()
if not re.search(r"(?m)^\s*PKG_NAME\s*:=\s*xray-core\s*$", s, re.IGNORECASE):
    raise SystemExit("ERROR: unexpected xray-core Makefile; refusing to patch unknown package")
if "github.com/XTLS/Xray-core" not in s and "github.com/xtls/Xray-core" not in s and "codeload.github.com/XTLS/Xray-core" not in s:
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
print("Pinned PassWall xray-core to v26.7.28 (go.mod: go 1.26) for the Go 1.26.8 toolchain")
PYXRAY

# Fail early if any requested application feed was not installed.
for pkgdir in \
    feeds/passwall_luci/luci-app-passwall \
    feeds/argon/luci-theme-argon \
    feeds/liquid_formula/liquid-formula \
    feeds/liquid_formula/luci-app-liquid-formula; do
    [[ -d "$pkgdir" ]] || {
        echo "ERROR: required feed package was not installed: $pkgdir" >&2
        exit 1
    }
done

bash "$KIT_DIR/scripts/apply-c526a.sh" "$SOURCE_DIR"

# ==================== Restore ARM site configuration ====================

ARM_SITE="$SOURCE_DIR/include/site/arm"

echo "========== CHECK IMMORTALWRT ARM SITE CONFIG =========="

if [[ ! -s "$ARM_SITE" ]]; then
    echo "WARNING: include/site/arm is missing or empty."

    # Restore the exact file from the checked-out ImmortalWrt commit.
    if git -C "$SOURCE_DIR" cat-file -e HEAD:include/site/arm 2>/dev/null; then
        git -C "$SOURCE_DIR" show HEAD:include/site/arm > "$ARM_SITE"
        echo "Restored include/site/arm from current source commit."
    else
        echo "ERROR: include/site/arm is also missing from Git HEAD."
        echo "ImmortalWrt source commit:"
        git -C "$SOURCE_DIR" rev-parse HEAD
        echo "Please verify the source revision."
        exit 1
    fi
fi

if [[ ! -s "$ARM_SITE" ]] || ! grep -q 'include/site/linux' "$ARM_SITE"; then
    echo "ERROR: ARM site configuration is incomplete or invalid."
    exit 1
fi

echo "========== ARM SITE CONFIG VERIFIED =========="
sed -n '1,35p' "$ARM_SITE"

# ==================== End ARM site configuration ====================

grep -Fq 'lan) ipad=${ipaddr:-"192.168.5.1"} ;;' "$SOURCE_DIR/package/base-files/files/bin/config_generate" || {
    echo "ERROR: config_generate does not use 192.168.5.1 as the clean-install LAN fallback" >&2
    exit 1
}
cp "$KIT_DIR/.config" .config
make defconfig


# ==================== C526A Rust ARM std verification ====================

RUST_TARGET="armv7-unknown-linux-musleabihf"

echo "========== RUST TOOLCHAIN CONFIG =========="

grep -E '^CONFIG_(RUST_TOOLCHAIN_(HOST|BUILD|PREBUILT|NONE)|USE_RUST[^=]*)=y$' \
    .config || true

# This diagnostic block is for the packages-feed rust/host mode.
if grep -Eq '^CONFIG_RUST_TOOLCHAIN_(BUILD|PREBUILT|HOST)=y$' .config; then
    echo "ERROR: A separate Rust toolchain mode is selected."
    echo "The packages-feed rust/host check is not sufficient."
    echo "Inspect package/libs/libstd-rust and its target sysroot instead."
    exit 1
fi


# ==================== Rust feed target diagnostic ====================

echo "========== RUST FEED LINK =========="

RUST_LINK="package/feeds/packages/rust"

ls -ld "$RUST_LINK" || true
readlink -f "$RUST_LINK" || true

if [[ ! -f "$RUST_LINK/Makefile" ]]; then
    echo "ERROR: Rust feed Makefile is not registered"
    exit 1
fi

echo "========== RUST PACKAGE METADATA =========="

grep -n -B3 -A15 \
    'Source-Makefile: feeds/packages/lang/rust/Makefile' \
    tmp/.packageinfo || true

echo "========== RUST HOST CLEAN DRY RUN =========="

make -n package/feeds/packages/rust/host/clean

echo "========== RUST HOST COMPILE DRY RUN =========="

make -n package/feeds/packages/rust/host/compile

echo "========== RUST FEED TARGET DIAGNOSTIC COMPLETE =========="

# ==================== End diagnostic ====================

RUST_STD_OK=0

while IFS= read -r RUSTC; do
    [[ -x "$RUSTC" ]] || continue

    echo "----- Rust compiler: $RUSTC -----"

    if ! SYSROOT=$("$RUSTC" --print sysroot 2>/dev/null); then
        echo "Cannot query sysroot; skipping this compiler."
        continue
    fi

    if ! LIBDIR=$("$RUSTC" --print target-libdir \
        --target="$RUST_TARGET" 2>/dev/null); then
        echo "Cannot query target libdir; skipping this compiler."
        continue
    fi

    echo "SYSROOT=$SYSROOT"
    echo "TARGET_LIBDIR=$LIBDIR"

    if compgen -G "$LIBDIR/libcore-*.rlib" >/dev/null; then
        echo "PASS: ARM target core library found."
        ls -lh "$LIBDIR"/libcore-*.rlib
        RUST_STD_OK=1
    else
        echo "MISSING: ARM target core library not found in this sysroot."
    fi

done < <(find staging_dir \( -type f -o -type l \) -name rustc -print)

if [[ "$RUST_STD_OK" -ne 1 ]]; then
    echo "ERROR: No Rust sysroot contains ARM libcore."
    exit 1
fi

echo "========== RUST ARM STD CHECK PASSED =========="

# ==================== End Rust verification ====================



# These kernel modules must be part of this exact custom kernel build. Never rely on
# installing kmods from a public feed later, because kernel ABI hashes may differ.
for symbol in \
    CONFIG_PACKAGE_luci-i18n-base-zh-cn \
    CONFIG_PACKAGE_luci-i18n-passwall-zh-cn \
    CONFIG_PACKAGE_luci-app-firewall \
    CONFIG_PACKAGE_luci-i18n-firewall-zh-cn \
    CONFIG_PACKAGE_luci-app-passwall \
    CONFIG_PACKAGE_luci-app-passwall_Nftables_Transparent_Proxy \
    CONFIG_PACKAGE_luci-app-passwall_INCLUDE_SingBox \
    CONFIG_PACKAGE_luci-app-passwall_INCLUDE_Xray \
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
    CONFIG_PACKAGE_luci-theme-argon; do
    if ! grep -qx "${symbol}=y" .config; then
        echo "ERROR: make defconfig did not retain ${symbol}=y; check package discovery and dependencies" >&2
        exit 1
    fi
done

echo "========== TEST SHADOWSOCKS RUST PACKAGE =========="

make package/feeds/passwall_packages/shadowsocks-rust/clean

make package/feeds/passwall_packages/shadowsocks-rust/compile V=s

echo "========== SHADOWSOCKS RUST BUILD PASSED =========="

make download -j8
# v25.12.2 targets Linux 6.12 for ipq40xx; all images are built from the target config.
make -j2 V=s

# Fail rather than emit an image where ath10k cannot find QCA4019 board data.
BDF_IN_ROOT="$(find build_dir -type f -path '*/root-ipq40xx/lib/firmware/ath10k/QCA4019/hw1.0/board-2.bin' -print -quit)"
if [[ -z "$BDF_IN_ROOT" || ! -s "$BDF_IN_ROOT" ]]; then
    echo "ERROR: C526A rootfs is missing QCA4019 board-2.bin" >&2
    exit 1
fi
python3 - "$BDF_IN_ROOT" <<'PYBDF'
from pathlib import Path
import hashlib, sys
p = Path(sys.argv[1])
data = p.read_bytes()
blob_sha = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
expected = "ce91af5b144d1238ca4eb35dcfdf34c537f9cc7a"
if len(data) != 24300 or blob_sha != expected:
    raise SystemExit(f"ERROR: wrong C526A board-2.bin: bytes={len(data)} git_blob_sha1={blob_sha}")
print(f"Verified C526A board-2.bin: {len(data)} bytes, git blob SHA-1 {blob_sha}")
PYBDF

# Verify the retained top temperature summary is present and v10's duplicate
# standalone wireless-temperature overview card/backend are absent.
ROOTFS_DIR="${BDF_IN_ROOT%/lib/firmware/ath10k/QCA4019/hw1.0/board-2.bin}"
for obsolete in \
    "$ROOTFS_DIR/www/luci-static/resources/view/status/include/28_c526a_temp.js" \
    "$ROOTFS_DIR/usr/libexec/rpcd/luci.c526a_temp"; do
    [[ ! -e "$obsolete" ]] || {
        echo "ERROR: obsolete standalone wireless-temperature component remains: $obsolete" >&2
        exit 1
    }
done
[[ -f "$ROOTFS_DIR/www/luci-static/resources/view/c526a/guestwifi.js" ]] || {
    echo "ERROR: C526A guest Wi-Fi LuCI page is missing from the image rootfs" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/usr/share/luci/menu.d/luci-app-c526a-wizard.json" ]] || {
    echo "ERROR: C526A LuCI menu definition is missing from the image rootfs" >&2
    exit 1
}
# Verify both MT7615 protection paths are included: K60/S99 for ordinary
# soft reboot, and stage2 platform_pre_upgrade for Web/CLI sysupgrade.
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
    echo "ERROR: stage2 does not abort if the MT7615 pre-upgrade hook fails" >&2
    exit 1
}
grep -Fq '        echo "<3>C526A: MT7615 safe unload failed; aborting firmware write" > /dev/kmsg' "$ROOTFS_DIR/lib/upgrade/stage2" || {
    echo "ERROR: stage2 guard echo command is malformed or missing" >&2
    exit 1
}
grep -Fq '        exit 1' "$ROOTFS_DIR/lib/upgrade/stage2" || {
    echo "ERROR: stage2 does not exit when MT7615 unload fails" >&2
    exit 1
}
grep -Fq 'mt7615e unloaded successfully before sysupgrade image write' "$ROOTFS_DIR/lib/upgrade/99-c526a-mt7615.sh" || {
    echo "ERROR: C526A stage2 hook success check is missing" >&2
    exit 1
}
[[ -x "$ROOTFS_DIR/sbin/tempinfo" ]] || {
    echo "ERROR: C526A temperature summary override /sbin/tempinfo is missing or not executable" >&2
    exit 1
}
grep -Fq 'C526A overview temperature summary' "$ROOTFS_DIR/sbin/tempinfo" || {
    echo "ERROR: /sbin/tempinfo in the staged rootfs is not the C526A hwmon-aware override; refusing to ship broken WiFi temperature output" >&2
    exit 1
}
grep -Fq 'WiFi: %s\n' "$ROOTFS_DIR/sbin/tempinfo" || {
    echo "ERROR: C526A /sbin/tempinfo output formatter is missing from the staged rootfs" >&2
    exit 1
}
if grep -Eq 'C526A 快速设置向导|C526A 访客 Wi-Fi' "$ROOTFS_DIR/usr/share/luci/menu.d/luci-app-c526a-wizard.json"; then
    echo "ERROR: old C526A-prefixed menu titles remain in the staged rootfs" >&2
    exit 1
fi

# Verify the exact Liquid Formula UI snapshot, menu/ACL and rpcd executable are in the image.
for view in overview fakehttp fakesip customlogo; do
    [[ -s "$ROOTFS_DIR/www/luci-static/resources/view/liquid-formula/$view.js" ]] || {
        echo "ERROR: Liquid Formula $view LuCI view is missing from the image rootfs" >&2
        exit 1
    }
done
[[ -x "$ROOTFS_DIR/usr/libexec/rpcd/liquid_formula" ]] || {
    echo "ERROR: Liquid Formula rpcd backend is missing or not executable in the image rootfs" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/usr/share/rpcd/acl.d/luci-app-liquid-formula.json" ]] || {
    echo "ERROR: Liquid Formula rpcd ACL is missing from the image rootfs" >&2
    exit 1
}
[[ -f "$ROOTFS_DIR/usr/share/luci/menu.d/luci-app-liquid-formula.json" ]] || {
    echo "ERROR: Liquid Formula LuCI menu definition is missing from the image rootfs" >&2
    exit 1
}
grep -Fq "_('默认管理地址为 ') + currentLanIP" "$ROOTFS_DIR/www/luci-static/resources/view/c526a/wizard.js" || {
    echo "ERROR: dynamic current LAN address description did not make it into the image" >&2
    exit 1
}
grep -Fq 'HiWiFi-X' "$ROOTFS_DIR/www/luci-static/resources/view/c526a/guestwifi.js" || {
    echo "ERROR: guest Wi-Fi default SSID did not make it into the image" >&2
    exit 1
}

IMAGE_DIR="bin/targets/ipq40xx/generic"
MANIFEST="$(find "$IMAGE_DIR" -maxdepth 1 -type f -name '*.manifest' -print -quit)"
[[ -n "$MANIFEST" ]] || { echo "ERROR: target package manifest was not generated" >&2; exit 1; }
FACTORY="$(find "$IMAGE_DIR" -maxdepth 1 -type f -name '*hiwifi_c526a*factory.ubi' -print -quit)"
SYSUPGRADE="$(find "$IMAGE_DIR" -maxdepth 1 -type f -name '*hiwifi_c526a*sysupgrade.bin' -print -quit)"
[[ -n "$FACTORY" ]] || { echo "ERROR: factory.ubi for hiwifi_c526a was not generated" >&2; exit 1; }
[[ -n "$SYSUPGRADE" ]] || { echo "ERROR: sysupgrade.bin for hiwifi_c526a was not generated" >&2; exit 1; }
for pkg in liquid-formula luci-app-liquid-formula luci-i18n-base-zh-cn luci-i18n-passwall-zh-cn; do
    grep -qE "^${pkg}[[:space:]]" "$MANIFEST" || {
        echo "ERROR: expected package missing from firmware manifest: ${pkg}" >&2
        exit 1
    }
done
printf 'Factory image: %s\nSysupgrade image: %s\n' "$FACTORY" "$SYSUPGRADE"
