#!/usr/bin/env bash
# Build the pinned Gaokun3 kernel for Zaviya. No OpenABL/Android boot image.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
KERNEL_REPOSITORY="${GAOKUN3_KERNEL_REPOSITORY:-https://github.com/grayawa/gaokun3-kernel-radxa-remix.git}"
KERNEL_REF="${GAOKUN3_KERNEL_REF:-7.2.15-bore}"
KERNEL_COMMIT="${GAOKUN3_KERNEL_COMMIT:-5b35961926519b845cb919c94e275679d7e42f69}"
WORK="${GAOKUN3_WORK:-$REPO_ROOT/gaokun3-work}"
SOURCE="${GAOKUN3_KERNEL_SOURCE:-$WORK/linux}"
BUILD="$WORK/kernel-build"
OUT="${GAOKUN3_KERNEL_OUT:-$WORK/kernel-output}"
JOBS="${JOBS:-$(nproc)}"
DTB="sc8280xp-huawei-gaokun3.dtb"
export ARCH=arm64

if [[ "$(uname -m)" != aarch64 ]]; then
  export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
else
  export CROSS_COMPILE="${CROSS_COMPILE:-}"
fi

log() { printf '[gaokun3-kernel] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

for tool in git make rsync depmod; do
  command -v "$tool" >/dev/null || die "Missing tool: $tool"
done
command -v "${CROSS_COMPILE}gcc" >/dev/null ||
  die "Missing compiler: ${CROSS_COMPILE}gcc"

mkdir -p "$WORK"
if [[ ! -d "$SOURCE/.git" ]]; then
  [[ ! -e "$SOURCE" ]] || die "Kernel source path exists but is not a Git checkout: $SOURCE"
  git clone --filter=blob:none --single-branch --branch "$KERNEL_REF" \
    --depth 1 "$KERNEL_REPOSITORY" "$SOURCE"
fi
actual="$(git -C "$SOURCE" rev-parse HEAD)"
[[ "$actual" == "$KERNEL_COMMIT" ]] ||
  die "Kernel source is $actual, expected pinned $KERNEL_COMMIT; explicitly update the pin before building"

[[ -f "$SOURCE/arch/arm64/configs/gaokun3_defconfig" ]] || die "Missing Gaokun3 defconfig"
mkdir -p "$BUILD" "$OUT"
make -C "$SOURCE" O="$BUILD" gaokun3_defconfig
sc="$SOURCE/scripts/config"
common="$REPO_ROOT/external-and-mods/kernel-common/steamos.config"
specific="$REPO_ROOT/external-and-mods/kernel-gaokun3/steamos.config"
# Use Zaviya's common SteamOS requirements on top of Gaokun3's working board config.
while IFS= read -r line || [[ -n "$line" ]]; do
  [[ "$line" == CONFIG_*=* ]] || continue
  key="${line%%=*}"
  val="${line#*=}"
  opt="${key#CONFIG_}"
  case "$val" in
    y) "$sc" --file "$BUILD/.config" --enable "$opt" ;;
    m) "$sc" --file "$BUILD/.config" --module "$opt" ;;
    n) "$sc" --file "$BUILD/.config" --disable "$opt" ;;
    \"*\") "$sc" --file "$BUILD/.config" --set-str "$opt" "${val:1:${#val}-2}" ;;
    *) "$sc" --file "$BUILD/.config" --set-val "$opt" "$val" ;;
  esac
done < <(cat "$common" "$specific")
"$sc" --file "$BUILD/.config" --set-str LOCALVERSION "-gaokun3-zaviya"
"$sc" --file "$BUILD/.config" --disable LOCALVERSION_AUTO
make -C "$SOURCE" O="$BUILD" olddefconfig

# No initramfs in the first UEFI image: NVMe and ext4 must be built-in.
for option in EFI EFI_STUB OVERLAY_FS FTRACE KPROBES ANDROID_BINDER_IPC BLK_DEV_NVME EXT4_FS SCSI BLK_DEV_SD USB_STORAGE USB_UAS PHY_QCOM_USB_SNPS_FEMTO_V2 USB_XHCI_HCD USB_XHCI_PLATFORM USB_DWC3 USB_DWC3_QCOM; do
  grep -qx "CONFIG_$option=y" "$BUILD/.config" ||
    die "Missing CONFIG_$option=y after olddefconfig"
done
grep -Eq '^CONFIG_NTSYNC=(m|y)$' "$BUILD/.config" ||
  die "Missing NTSYNC for ARM64 Proton"

log "Compiling kernel, modules and DTBs"
make -C "$SOURCE" O="$BUILD" -j"$JOBS" Image modules dtbs
KREL="$(make -s -C "$SOURCE" O="$BUILD" kernelrelease)"
IMAGE="$BUILD/arch/arm64/boot/Image"
DTB_FILE="$BUILD/arch/arm64/boot/dts/qcom/$DTB"
[[ -s "$IMAGE" && -s "$DTB_FILE" ]] || die "Missing Image or Gaokun3 DTB"

STAGING="$WORK/module-stage"
rm -rf "$STAGING"
mkdir -p "$STAGING" "$OUT/boot" "$OUT/dtbs" "$OUT/modules"
make -C "$SOURCE" O="$BUILD" INSTALL_MOD_PATH="$STAGING" modules_install
depmod -b "$STAGING" "$KREL"
[[ -d "$STAGING/lib/modules/$KREL" ]] || die "Kernel modules not installed"
# Do not retain build/source links or replace modules for a different KREL.
rm -rf "$OUT/modules/$KREL"
mv "$STAGING/lib/modules/$KREL" "$OUT/modules/$KREL"
rm -f "$OUT/modules/$KREL/build" "$OUT/modules/$KREL/source"
install -m0644 "$IMAGE" "$OUT/boot/Image"
install -m0644 "$DTB_FILE" "$OUT/dtbs/$DTB"
install -m0644 "$BUILD/.config" "$OUT/config-$KREL"
printf '%s\n' "$KREL" > "$OUT/kernel-release"
printf '%s\n' "$KERNEL_COMMIT" > "$OUT/kernel-commit"
log "Done: $OUT (kernel $KREL)"
log "EFI stub Image: $OUT/boot/Image"
