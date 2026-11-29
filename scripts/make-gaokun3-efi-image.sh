#!/usr/bin/env bash
# Assemble an experimental UEFI/GPT USB image; NEVER flashes the host disk.
# Needs a pre-extracted Steam Frame ARM64 rootfs and a built Gaokun3 kernel.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${STEAMOS_ROOTFS:?set STEAMOS_ROOTFS to the extracted ARM64 Frame rootfs}"
: "${GAOKUN3_KERNEL_OUT:?set GAOKUN3_KERNEL_OUT to the staged kernel directory}"
: "${GAOKUN3_IMAGE:?set GAOKUN3_IMAGE to a NEW .img output path}"
[[ "$GAOKUN3_IMAGE" != /dev/* ]] || { echo 'Refusing a device path' >&2; exit 2; }
[[ ! -e "$GAOKUN3_IMAGE" ]] || { echo 'Output exists; refusing to overwrite it' >&2; exit 2; }
[[ "${EUID}" == 0 ]] || { echo 'Run this script as root (sudo -E)' >&2; exit 2; }
for bin in parted losetup mkfs.vfat mkfs.ext4 rsync blkid mount umount; do
    command -v "$bin" >/dev/null || { echo "missing $bin" >&2; exit 1; }
done
ESP_MIB="${GAOKUN3_ESP_MIB:-512}"
ROOT_MIB="${GAOKUN3_ROOT_MIB:-20480}"
HOME_MIB="${GAOKUN3_HOME_MIB:-4096}"
for v in ESP_MIB ROOT_MIB HOME_MIB; do
    [[ "${!v}" =~ ^[1-9][0-9]*$ ]] || { echo "$v must be positive integer MiB" >&2; exit 2; }
done
K="$(readlink -f "$GAOKUN3_KERNEL_OUT")"
KREL="$(cat "$K/kernel-release.txt" 2>/dev/null || true)"
if [[ -z "$KREL" ]]; then
    mod_dirs=("$K"/modules/*)
    [[ "${#mod_dirs[@]}" == 1 && -d "${mod_dirs[0]}" ]] || { echo 'cannot determine kernel release' >&2; exit 1; }
    KREL="$(basename "${mod_dirs[0]}")"
fi
[[ -s "$K/boot/Image" && -s "$K/dtbs/qcom/sc8280xp-huawei-gaokun3.dtb" ]] || { echo 'kernel staging incomplete' >&2; exit 1; }
[[ -x "$STEAMOS_ROOTFS/usr/bin/bash" ]] || { echo 'not a valid Steam Frame rootfs' >&2; exit 1; }
MNT="${GAOKUN3_MOUNT:-$(dirname "$GAOKUN3_IMAGE")/.gaokun3-image-mount}"
LOOP=""
cleanup() {
    set +e
    sync
    for path in "$MNT/boot" "$MNT/home" "$MNT"; do
        mountpoint -q "$path" && umount "$path"
    done
    [[ -z "$LOOP" ]] || losetup -d "$LOOP"
}
trap cleanup EXIT
mkdir -p "$(dirname "$GAOKUN3_IMAGE")" "$MNT"
truncate -s "$((ESP_MIB + ROOT_MIB + HOME_MIB + 8))M" "$GAOKUN3_IMAGE"
ESP_END="$((ESP_MIB + 1))"
ROOT_END="$((ESP_END + ROOT_MIB))"
parted -s "$GAOKUN3_IMAGE" mklabel gpt
parted -s "$GAOKUN3_IMAGE" mkpart ESP fat32 1MiB "${ESP_END}MiB"
parted -s "$GAOKUN3_IMAGE" set 1 esp on
parted -s "$GAOKUN3_IMAGE" mkpart rootfs ext4 "${ESP_END}MiB" "${ROOT_END}MiB"
parted -s "$GAOKUN3_IMAGE" mkpart home ext4 "${ROOT_END}MiB" 100%
LOOP="$(losetup --find --partscan --show "$GAOKUN3_IMAGE")"
udevadm settle || true
for i in {1..15}; do
    [[ -b "${LOOP}p3" ]] && break
    sleep 1
done
[[ -b "${LOOP}p3" ]] || { echo 'loop partition scan failed' >&2; exit 1; }
mkfs.vfat -F32 -n ZAVIYAESP "${LOOP}p1"
mkfs.ext4 -q -F -L zaviya-root "${LOOP}p2"
mkfs.ext4 -q -F -L zaviya-home "${LOOP}p3"
ROOT_ID="$(blkid -s PARTUUID -o value "${LOOP}p2")"
ESP_ID="$(blkid -s PARTUUID -o value "${LOOP}p1")"
HOME_ID="$(blkid -s PARTUUID -o value "${LOOP}p3")"
[[ -n "$ROOT_ID" && -n "$ESP_ID" && -n "$HOME_ID" ]] || { echo 'missing PARTUUID' >&2; exit 1; }
mount "${LOOP}p2" "$MNT"
mkdir -p "$MNT/boot" "$MNT/home"
mount "${LOOP}p1" "$MNT/boot"
mount "${LOOP}p3" "$MNT/home"

echo '[gaokun3-image] Copying Steam Frame rootfs'
rsync -aHAX --numeric-ids --exclude='/boot/***' --exclude='/home/***' \
    --exclude='/dev/***' --exclude='/proc/***' --exclude='/sys/***' \
    --exclude='/run/***' --exclude='/tmp/***' \
    "$STEAMOS_ROOTFS/" "$MNT/"
[[ ! -d "$STEAMOS_ROOTFS/home" ]] || rsync -aHAX --numeric-ids "$STEAMOS_ROOTFS/home/" "$MNT/home/"
GAOKUN_FIRMWARE_DIR="${GAOKUN_FIRMWARE_DIR:-}" GAOKUN_ASSETS_DIR="${GAOKUN_ASSETS_DIR:-}" GAMESCOPE_BUILD="${GAMESCOPE_BUILD:-}" \
    bash "$ROOT/scripts/apply-gaokun3-rootfs.sh" "$MNT" "$K" "${MESA_STACK:-}"

# ARM64 systemd-boot from the ARM64 rootfs. A host-side x86 bootctl would
# install the wrong EFI binary; do not run bootctl on the build host.
EFI_BOOT="${SYSTEMD_BOOT_AA64_EFI:-$MNT/usr/lib/systemd/boot/efi/systemd-bootaa64.efi}"
[[ -s "$EFI_BOOT" ]] || { echo "Missing ARM64 systemd-boot: $EFI_BOOT" >&2; exit 1; }
install -Dm0644 "$EFI_BOOT" "$MNT/boot/EFI/BOOT/BOOTAA64.EFI"
install -Dm0644 "$K/boot/Image" "$MNT/boot/zaviya-gaokun3/Image"
install -Dm0644 "$K/dtbs/qcom/sc8280xp-huawei-gaokun3.dtb" "$MNT/boot/zaviya-gaokun3/gaokun3.dtb"
install -d "$MNT/boot/loader/entries" "$MNT/etc"
cat >"$MNT/etc/fstab" <<EOF
PARTUUID=$ROOT_ID / ext4 defaults,noatime 0 1
PARTUUID=$ESP_ID /boot vfat umask=0077,nofail 0 2
PARTUUID=$HOME_ID /home ext4 defaults,noatime 0 2
EOF
# The Gaokun3 kernel includes NVMe, ext4 and Qualcomm PCIe at boot time.
# Start without an initramfs; early hardware/firmware dependencies must be
# validated on device before switching the default to graphical Game Mode.
COMMON="root=PARTUUID=$ROOT_ID rw rootwait rootfstype=ext4 efi=noruntime fbcon=rotate:1"
cat >"$MNT/boot/loader/entries/zaviya-gaokun3-debug.conf" <<EOF
title Zaviya Gaokun3 - Debug Console (experimental)
linux /zaviya-gaokun3/Image
devicetree /zaviya-gaokun3/gaokun3.dtb
options $COMMON console=tty0 loglevel=7 systemd.unit=multi-user.target plymouth.enable=0
EOF
cat >"$MNT/boot/loader/entries/zaviya-gaokun3-desktop.conf" <<EOF
title Zaviya Gaokun3 - Graphical (experimental)
linux /zaviya-gaokun3/Image
devicetree /zaviya-gaokun3/gaokun3.dtb
options $COMMON quiet loglevel=3 systemd.unit=graphical.target
EOF
cat >"$MNT/boot/loader/loader.conf" <<EOF
default zaviya-gaokun3-debug.conf
timeout 5
editor yes
console-mode auto
EOF
# Detected by systemd-boot at the standard removable media fallback path.
test -s "$MNT/boot/EFI/BOOT/BOOTAA64.EFI"
test -s "$MNT/boot/loader/entries/zaviya-gaokun3-debug.conf"
echo "[gaokun3-image] Wrote $GAOKUN3_IMAGE, kernel=$KREL, root PARTUUID=$ROOT_ID"
echo '[gaokun3-image] Experimental USB disk image; do NOT overwrite Windows NVMe'
