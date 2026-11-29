#!/usr/bin/env bash
# Build the existing Gaokun3 kernel for a UEFI-booted Zaviya Steam Frame rootfs.
# Output is deliberately *not* an Android/OpenABL boot.img.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
source "$HERE/source.env"
WORK="${GAOKUN3_WORK:-${STEAMOS_WORK:-$ROOT/.work}/gaokun3}"
SRC="${GAOKUN3_KERNEL_SRC:-$WORK/linux}"
OBJ="${GAOKUN3_KERNEL_OBJ:-$WORK/obj}"
STAGE="$WORK/stage"
OUT="${GAOKUN3_KERNEL_OUT:-$WORK/output}"
JOBS="${JOBS:-$(nproc)}"
export ARCH=arm64
if [[ "$(uname -m)" != aarch64 ]]; then
    export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
fi
log() { printf '[gaokun3-kernel] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

for cmd in git make rsync depmod python3; do
    command -v "$cmd" >/dev/null || die "missing dependency: $cmd"
done
command -v "${CROSS_COMPILE:-}gcc" >/dev/null || die "missing ${CROSS_COMPILE:-}gcc"
mkdir -p "$WORK" "$OUT"

# Use the user's maintained kernel tree; do not apply SM8550/8650 patches.
if [[ ! -d "$SRC/.git" ]]; then
    mkdir -p "$SRC"
    git -C "$SRC" init -q
    git -C "$SRC" remote add origin "https://github.com/$KERNEL_REPOSITORY.git"
fi
if [[ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null || true)" != "$KERNEL_COMMIT" ]]; then
    log "fetch pinned $KERNEL_REPOSITORY@$KERNEL_COMMIT"
    git -C "$SRC" fetch --depth=1 origin "$KERNEL_COMMIT"
    git -C "$SRC" checkout -q --detach "$KERNEL_COMMIT"
fi
[[ "$(git -C "$SRC" rev-parse HEAD)" == "$KERNEL_COMMIT" ]] || die 'kernel commit mismatch'

mkdir -p "$OBJ"
log 'configure gaokun3_defconfig + SteamOS fragment'
make -s -C "$SRC" O="$OBJ" ARCH=arm64 gaokun3_defconfig
(
    cd "$SRC"
    scripts/kconfig/merge_config.sh -m -O "$OBJ" "$OBJ/.config" "$HERE/steamos.config"
)
make -s -C "$SRC" O="$OBJ" ARCH=arm64 olddefconfig

# Fail on options essential to a rootfs boot (other requested Steam flags
# may be unavailable in this exact kernel and are reported, not invented).
for req in CONFIG_EFI=y CONFIG_OVERLAY_FS=y CONFIG_EXT4_FS=y CONFIG_BLK_DEV_NVME=y CONFIG_DEVTMPFS=y CONFIG_DRM_MSM=m CONFIG_ANDROID_BINDER_IPC=y; do
    grep -qxF "$req" "$OBJ/.config" || die "required kernel option not retained: $req"
done
for option in CONFIG_NTSYNC CONFIG_HID_STEAM CONFIG_TRACEFS_FS CONFIG_EFI_STUB; do
    grep -E "^(# )?${option}([= ]|$)" "$OBJ/.config" || log "WARN: ${option} not present"
done

log "make -j$JOBS Image modules qcom/$DTB_NAME"
make -C "$SRC" O="$OBJ" ARCH=arm64 -j"$JOBS" Image modules "qcom/$DTB_NAME"
KREL="$(make -s -C "$SRC" O="$OBJ" ARCH=arm64 kernelrelease)"
DEST="$OUT/$KREL"
rm -rf "$STAGE" "$DEST"
mkdir -p "$STAGE" "$DEST/boot" "$DEST/modules" "$DEST/dtbs/qcom" "$DEST/firmware"
make -s -C "$SRC" O="$OBJ" ARCH=arm64 INSTALL_MOD_PATH="$STAGE" modules_install
MODULES="$(find "$STAGE" -type d -path "*/modules/$KREL" -print -quit)"
[[ -n "$MODULES" ]] || die "modules_install did not produce modules/$KREL"
cp -a "$MODULES" "$DEST/modules/"
rm -f "$DEST/modules/$KREL/build" "$DEST/modules/$KREL/source"
cp "$OBJ/arch/arm64/boot/Image" "$DEST/boot/Image"
cp "$OBJ/arch/arm64/boot/dts/qcom/$DTB_NAME" "$DEST/dtbs/qcom/"
cp "$OBJ/.config" "$DEST/config-$KREL"
printf '%s\n' "$KREL" >"$DEST/kernel-release.txt"
[[ -s "$DEST/boot/Image" && -s "$DEST/dtbs/qcom/$DTB_NAME" ]] || die 'kernel or DTB missing'
if [[ -n "${GAOKUN_FIRMWARE_DIR:-}" ]]; then
    [[ -d "$GAOKUN_FIRMWARE_DIR/qcom/sc8280xp" ]] || die "GAOKUN_FIRMWARE_DIR lacks qcom/sc8280xp"
    rsync -a --exclude='/ath11k/WCN6855/hw2.1' "$GAOKUN_FIRMWARE_DIR/" "$DEST/firmware/"
fi
ln -sfn "$KREL" "$OUT/current"
log "output: $DEST (UEFI arm64 Image, DTB, modules, optional firmware)"
