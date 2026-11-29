#!/usr/bin/env bash
# Assemble a Gaokun3 UEFI/GPT test image from Zaviya's existing ARM64 rootfs.
# SAFE: writes a regular output .img only. Never flashes a physical disk.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SOURCE_IMAGE=""
ROOTFS_DIR=""
KERNEL_OUT="${GAOKUN3_KERNEL_OUT:-$ROOT/gaokun3-work/kernel-output}"
AOSC_ASSETS="${GAOKUN3_AOSC_ASSETS:-}"
EFI_LOADER=""
MESA_STACK=""
IMAGE="${GAOKUN3_IMAGE:-$PWD/zaviya-gaokun3-uefi.img}"
BOOT_MIB="${BOOT_MIB:-1024}"
ROOT_MIB="${ROOT_MIB:-16384}"
HOME_MIB="${HOME_MIB:-4096}"
DTB="sc8280xp-huawei-gaokun3.dtb"
COMPRESS=1
REMOVE_RAW=0
ZSTD_LEVEL="${ZSTD_LEVEL:-19}"

usage() {
  cat <<'USAGE'
Usage: sudo bash make-steamos-gaokun3.sh [options]
  --source-image PATH  Zaviya .img (uncompressed; imports p2 root, p3 home)
  --rootfs-dir PATH    Existing extracted Zaviya ARM64 rootfs directory
  --kernel-out PATH    Output of kernel-gaokun3/build.sh
  --aosc-assets PATH   Local grayawa/gaokun-aosc-build checkout (aosc-desktop)
  --efi-loader PATH    ARM64 systemd-bootaa64.efi binary if rootfs lacks it
  --mesa-stack PATH    A690-capable Mesa DESTDIR (aarch64, built by Zaviya)
  --output PATH        Output regular .img file (never a device)
  --root-mib N         Root partition size (default 16384)
  --home-mib N         Home partition size (default 4096)
  --compress           Generate IMAGE.img.zst (default)
  --no-compress        Output only the raw .img
  --remove-raw         Delete raw .img after successful compression
Environment: ZSTD_LEVEL=19 (range 1..19), ZSTD_THREADS=0.
Environment: BOOT_MIB=1024 GAOKUN3_KERNEL_OUT GAOKUN3_AOSC_ASSETS.
This is an experimental text-mode-first bring-up image, not a validated release.
USAGE
}

die() { printf '[gaokun3-image] ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '[gaokun3-image] %s\n' "$*" >&2; }

while (($#)); do
  case "$1" in
    --source-image) SOURCE_IMAGE="$2"; shift 2 ;;
    --rootfs-dir) ROOTFS_DIR="$2"; shift 2 ;;
    --kernel-out) KERNEL_OUT="$2"; shift 2 ;;
    --aosc-assets) AOSC_ASSETS="$2"; shift 2 ;;
    --efi-loader) EFI_LOADER="$2"; shift 2 ;;
    --mesa-stack) MESA_STACK="$2"; shift 2 ;;
    --output) IMAGE="$2"; shift 2 ;;
    --root-mib) ROOT_MIB="$2"; shift 2 ;;
    --home-mib) HOME_MIB="$2"; shift 2 ;;
    --compress) COMPRESS=1; shift ;;
    --no-compress) COMPRESS=0; shift ;;
    --remove-raw) REMOVE_RAW=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[[ "$EUID" -eq 0 ]] || die "Run as root (mount, loop, mkfs require privileges)"
[[ "$ZSTD_LEVEL" =~ ^([1-9]|1[0-9])$ ]] || die "ZSTD_LEVEL must be 1..19"
[[ "$COMPRESS" == 1 || "$REMOVE_RAW" == 0 ]] ||
  die "--remove-raw requires compression"
if [[ "$COMPRESS" == 1 ]]; then
  command -v zstd >/dev/null || die "Missing zstd (apt install zstd)"
  command -v sha256sum >/dev/null || die "Missing sha256sum"
fi
[[ -n "$SOURCE_IMAGE" && -z "$ROOTFS_DIR" || -z "$SOURCE_IMAGE" && -n "$ROOTFS_DIR" ]] ||
  die "Provide exactly one of --source-image or --rootfs-dir"
[[ "$BOOT_MIB" =~ ^[1-9][0-9]*$ && "$ROOT_MIB" =~ ^[1-9][0-9]*$ && "$HOME_MIB" =~ ^[1-9][0-9]*$ ]] ||
  die "Partition sizes must be positive integer MiB"
(( BOOT_MIB >= 256 && ROOT_MIB >= 4096 && HOME_MIB >= 1024 )) ||
  die "Partition sizes too small"
[[ -n "$AOSC_ASSETS" && -d "$AOSC_ASSETS/firmware/qcom/sc8280xp" ]] ||
  die "Provide --aosc-assets checkout of grayawa/gaokun-aosc-build (aosc-desktop branch)"
[[ -s "$KERNEL_OUT/boot/Image" && -s "$KERNEL_OUT/dtbs/$DTB" && -s "$KERNEL_OUT/kernel-release" ]] ||
  die "Missing staged Gaokun3 kernel. Build external-and-mods/kernel-gaokun3/build.sh"
KREL="$(cat "$KERNEL_OUT/kernel-release")"
[[ "$KREL" != */* && -d "$KERNEL_OUT/modules/$KREL" ]] || die "Kernel modules missing for $KREL"
for f in qcadsp8280.mbn qccdsp8280.mbn qcslpi8280.mbn; do
  [[ -s "$AOSC_ASSETS/firmware/qcom/sc8280xp/HUAWEI/gaokun3/$f" ]] ||
    die "Missing Gaokun3 firmware: $f"
done
for exe in rsync sfdisk losetup mkfs.vfat mkfs.ext4 blkid mount umount install; do
  command -v "$exe" >/dev/null || die "Missing tool: $exe"
done

IMAGE="$(readlink -m "$IMAGE")"
[[ "$IMAGE" != /dev/* ]] || die "Output must be a regular image file, not a /dev node"
[[ "$IMAGE" == *.img ]] || die "Output path must end in .img (compressed output will be .img.zst)"
[[ ! -e "$IMAGE" ]] || die "Output exists, refusing overwrite: $IMAGE"
if [[ "$COMPRESS" == 1 ]]; then
  [[ ! -e "$IMAGE.zst" && ! -e "$IMAGE.zst.part" ]] ||
    die "Compressed output exists, refusing overwrite: $IMAGE.zst"
fi
if [[ -n "$SOURCE_IMAGE" ]]; then
  SOURCE_IMAGE="$(readlink -f "$SOURCE_IMAGE")"
  [[ -f "$SOURCE_IMAGE" ]] || die "Source image not found"
  [[ "$SOURCE_IMAGE" != "$IMAGE" ]] || die "Cannot overwrite source image"
else
  ROOTFS_DIR="$(readlink -f "$ROOTFS_DIR")"
  [[ -d "$ROOTFS_DIR" ]] || die "Rootfs directory missing"
fi

TMP="$(mktemp -d)"
SOURCE_LOOP=""
TARGET_LOOP=""
cleanup() {
  set +e
  for m in "$TMP/dst/efi" "$TMP/dst/home" "$TMP/dst/root" "$TMP/src/home" "$TMP/src/root"; do
    mountpoint -q "$m" && umount "$m"
  done
  [[ -n "$TARGET_LOOP" ]] && losetup -d "$TARGET_LOOP"
  [[ -n "$SOURCE_LOOP" ]] && losetup -d "$SOURCE_LOOP"
  rm -rf "$TMP"
}
trap cleanup EXIT

if [[ -n "$SOURCE_IMAGE" ]]; then
  SOURCE_LOOP="$(losetup -Prf --show "$SOURCE_IMAGE")"
  mkdir -p "$TMP/src/root" "$TMP/src/home"
  mount -o ro "${SOURCE_LOOP}p2" "$TMP/src/root"
  mount -o ro "${SOURCE_LOOP}p3" "$TMP/src/home"
  SOURCE_ROOT="$TMP/src/root"
  SOURCE_HOME="$TMP/src/home"
else
  SOURCE_ROOT="$ROOTFS_DIR"
  SOURCE_HOME="$ROOTFS_DIR/home"
fi
[[ -x "$SOURCE_ROOT/usr/bin/bash" && -f "$SOURCE_ROOT/usr/lib/systemd/systemd" ]] ||
  die "Source does not look like an extracted ARM64 SteamOS/Zaviya rootfs"

mkdir -p "$(dirname "$IMAGE")"
total_mib=$((1 + BOOT_MIB + ROOT_MIB + HOME_MIB + 2))
log "Creating GPT image $IMAGE ($total_mib MiB, sparse)"
truncate -s "${total_mib}M" "$IMAGE"
sfdisk "$IMAGE" <<EOF
label: gpt
unit: sectors

start=2048, size=${BOOT_MIB}M, type=U, name="Zaviya EFI"
size=${ROOT_MIB}M, type=L, name="Zaviya root"
size=${HOME_MIB}M, type=L, name="Zaviya home"
EOF
TARGET_LOOP="$(losetup -Pf --show "$IMAGE")"
ESP_DEV="${TARGET_LOOP}p1"
ROOT_DEV="${TARGET_LOOP}p2"
HOME_DEV="${TARGET_LOOP}p3"
[[ -b "$ESP_DEV" && -b "$ROOT_DEV" && -b "$HOME_DEV" ]] ||
  die "Loop partition devices not created"
mkfs.vfat -F32 -n ZAVIYA_EFI "$ESP_DEV" >/dev/null
mkfs.ext4 -F -q -L zaviya-root "$ROOT_DEV"
mkfs.ext4 -F -q -L zaviya-home -O casefold "$HOME_DEV"

ROOT_PARTUUID="$(blkid -s PARTUUID -o value "$ROOT_DEV")"
EFI_UUID="$(blkid -s UUID -o value "$ESP_DEV")"
HOME_UUID="$(blkid -s UUID -o value "$HOME_DEV")"
[[ -n "$ROOT_PARTUUID" && -n "$EFI_UUID" && -n "$HOME_UUID" ]] ||
  die "Could not read partition UUIDs"

mkdir -p "$TMP/dst/root" "$TMP/dst/home" "$TMP/dst/efi"
mount "$ROOT_DEV" "$TMP/dst/root"
mount "$HOME_DEV" "$TMP/dst/home"
mount "$ESP_DEV" "$TMP/dst/efi"
DEST="$TMP/dst/root"
ESP="$TMP/dst/efi"

log "Copying Zaviya rootfs (without old handheld boot partitions)"
rsync -aHAX --numeric-ids --exclude='/boot/*' --exclude='/home/*' \
  --exclude='/dev/*' --exclude='/proc/*' --exclude='/sys/*' --exclude='/run/*' \
  "$SOURCE_ROOT/" "$DEST/"
[[ -d "$SOURCE_HOME" ]] && rsync -aHAX --numeric-ids "$SOURCE_HOME/" "$TMP/dst/home/"
mkdir -p "$DEST/usr/lib/modules" "$DEST/usr/lib/firmware" "$DEST/etc"
rsync -a "$KERNEL_OUT/modules/$KREL/" "$DEST/usr/lib/modules/$KREL/"
install -Dm0644 "$KERNEL_OUT/config-$KREL" "$DEST/boot/config-$KREL"

# Reuse the board's firmware and udev/UCM/EC assets from the proven AOSC port.
# Never clobber a real WCN6855/hw2.1 directory with the AOSC relative symlink.
rsync -a --exclude='/ath11k/WCN6855/hw2.1' \
  "$AOSC_ASSETS/firmware/" "$DEST/usr/lib/firmware/"
wifi_alias="$DEST/usr/lib/firmware/ath11k/WCN6855/hw2.1"
if [[ ! -e "$wifi_alias" && ! -L "$wifi_alias" ]]; then
  ln -s hw2.0 "$wifi_alias"
fi

install_asset() {
  local src="$1" dst="$2" mode="$3"
  [[ -f "$AOSC_ASSETS/$src" ]] || die "Missing AOSC Gaokun3 asset: $src"
  install -Dm"$mode" "$AOSC_ASSETS/$src" "$DEST/$dst"
}
install_asset tools/bluetooth/patch-nvm-bdaddr.py usr/local/bin/patch-nvm-bdaddr.py 755
install_asset tools/bluetooth/patch-nvm-bdaddr.service etc/systemd/system/patch-nvm-bdaddr.service 644
install_asset tools/audio/sc8280xp.conf usr/share/alsa/ucm2/Qualcomm/sc8280xp/sc8280xp.conf 644
install_asset tools/audio/HUAWEI-Gaokun3.conf usr/share/alsa/ucm2/Qualcomm/sc8280xp/HUAWEI-Gaokun3.conf 644
install_asset tools/audio/51-gaokun-audio.conf etc/wireplumber/wireplumber.conf.d/51-gaokun-audio.conf 644
install_asset tools/kscreen/gaokun-display-setup usr/local/bin/gaokun-display-setup 755
install_asset tools/kscreen/gaokun-display-setup.desktop etc/xdg/autostart/gaokun-display-setup.desktop 644
for dir in modules-load.d modprobe.d; do
  mkdir -p "$DEST/etc/$dir"
  rsync -a "$AOSC_ASSETS/tools/image-assets/etc/$dir/" "$DEST/etc/$dir/"
done

# Zaviya's handheld-only services must not rewrite the PC's partitions or
# assume that an AYN/AYANEO controller exists.
for unit in steamos-sm8550-expand-home.service sm8550-audio-setup.service \
            konkrd.service sm8550-fixpad.service; do
  find "$DEST/etc/systemd" "$DEST/usr/lib/systemd" -type l -name "$unit" \
    -delete 2>/dev/null || true
  ln -sfn /dev/null "$DEST/etc/systemd/system/$unit"
done
# This GPT layout already includes home, and is not a Steam Frame A/B device.
ln -sfn /dev/null "$DEST/etc/systemd/system/systemd-repart.service"
mkdir -p "$DEST/etc/systemd/system/multi-user.target.wants"
ln -sfn /etc/systemd/system/patch-nvm-bdaddr.service \
  "$DEST/etc/systemd/system/multi-user.target.wants/patch-nvm-bdaddr.service"

if [[ -n "$MESA_STACK" ]]; then
  # Accept either a single aarch64 DESTDIR or the top-level out/ from
  # Zaviya scripts/build-mesa.sh (aarch64, x86_64 and i386 subdirectories).
  NATIVE_MESA="$MESA_STACK"
  if [[ -d "$MESA_STACK/aarch64/usr/lib" ]]; then
    NATIVE_MESA="$MESA_STACK/aarch64"
  fi
  [[ -f "$NATIVE_MESA/usr/lib/libvulkan_freedreno.so" ]] ||
    die "--mesa-stack lacks native aarch64 libvulkan_freedreno.so"
  log "Installing supplied ARM64 Turnip/Zink Mesa stack"
  rsync -a "$NATIVE_MESA/usr/" "$DEST/usr/"
  for arch in x86_64 i386; do
    libdir=lib
    [[ "$arch" != i386 ]] || libdir=lib32
    guest_from="$MESA_STACK/$arch/usr/$libdir"
    guest_to="$DEST/usr/share/guestos/fex-mesa/usr/$libdir"
    if [[ -d "$guest_from" ]]; then
      mkdir -p "$guest_to"
      rsync -a "$guest_from/" "$guest_to/"
      [[ ! -d "$MESA_STACK/$arch/usr/share" ]] ||
        rsync -a "$MESA_STACK/$arch/usr/share/" "$DEST/usr/share/guestos/fex-mesa/usr/share/"
      log "Installed FEX $arch Mesa guest libraries"
    else
      log "WARNING: missing FEX $arch guest Mesa; Proton graphics remain unverified"
    fi
  done
else
  log "WARNING: no A690 Mesa override; stock Zaviya userspace may not accelerate Adreno 690"
fi

cat >"$DEST/etc/fstab" <<EOF
PARTUUID=$ROOT_PARTUUID  /          ext4  defaults,noatime,errors=remount-ro  0 1
UUID=$EFI_UUID           /boot/efi  vfat  umask=0077,nofail                   0 2
UUID=$HOME_UUID          /home      ext4  defaults,noatime                    0 2
EOF
mkdir -p "$DEST/boot/efi" "$ESP/EFI/BOOT" "$ESP/EFI/systemd" \
  "$ESP/loader/entries" "$ESP/gaokun3"
loader="$EFI_LOADER"
if [[ -z "$loader" ]]; then
  for candidate in "$DEST/usr/lib/systemd/boot/efi/systemd-bootaa64.efi" \
                   "$DEST/usr/lib/systemd/boot/efi/systemd-bootaa64.efi.signed"; do
    if [[ -s "$candidate" ]]; then loader="$candidate"; break; fi
  done
fi
[[ -n "$loader" && -s "$loader" ]] ||
  die "Missing ARM64 systemd-bootaa64.efi; pass --efi-loader /path/to/systemd-bootaa64.efi"
if command -v file >/dev/null; then
  file -b "$loader" | grep -Eiq 'PE32[+].*(Aarch64|ARM64)' ||
    die "EFI loader is not an ARM64 PE/COFF EFI application: $loader"
fi
install -m0644 "$loader" "$ESP/EFI/BOOT/BOOTAA64.EFI"
install -m0644 "$loader" "$ESP/EFI/systemd/systemd-bootaa64.efi"
install -m0644 "$KERNEL_OUT/boot/Image" "$ESP/gaokun3/Image"
install -m0644 "$KERNEL_OUT/dtbs/$DTB" "$ESP/gaokun3/gaokun3.dtb"

# No initramfs: the Gaokun3 defconfig builds NVMe, ext4 and EFI support in.
# root=PARTUUID is understood by the kernel before userspace starts.
base_cmdline="root=PARTUUID=$ROOT_PARTUUID rootfstype=ext4 rw rootwait mem_sleep_default=s2idle fbcon=rotate:1 usbhid.quirks=0x12d1:0x10b8:0x20000000"
cat >"$ESP/loader/entries/gaokun3-console.conf" <<EOF
title Zaviya Gaokun3 (safe console)
linux /gaokun3/Image
devicetree /gaokun3/gaokun3.dtb
options $base_cmdline console=tty0 loglevel=5 systemd.unit=multi-user.target
EOF
cat >"$ESP/loader/entries/gaokun3-desktop.conf" <<EOF
title Zaviya Gaokun3 (experimental desktop)
linux /gaokun3/Image
devicetree /gaokun3/gaokun3.dtb
options $base_cmdline quiet loglevel=3 systemd.unit=graphical.target
EOF
cat >"$ESP/loader/loader.conf" <<'EOF'
default gaokun3-console.conf
timeout 8
console-mode keep
editor yes
EOF

# Do not keep a cloned device's machine identity / SSH host keys.
rm -f "$DEST/etc/machine-id"
printf 'uninitialized\n' >"$DEST/etc/machine-id"
rm -f "$DEST/etc/ssh/ssh_host_"*"_key"*
sync
# Image must be unmounted before zstd reads it. Do not compress a live ext4 fs.
cleanup
trap - EXIT
log "Raw GPT/UEFI USB image ready: $IMAGE"
if [[ "$COMPRESS" == 1 ]]; then
  zst="$IMAGE.zst"
  threads="${ZSTD_THREADS:-0}"
  [[ "$threads" =~ ^[0-9]+$ ]] || die "ZSTD_THREADS must be a nonnegative integer"
  log "Compressing complete raw disk image to $zst (zstd -$ZSTD_LEVEL)"
  # Atomic output: a failed or interrupted compression never leaves a
  # partial file with the final downloadable name.
  trap 'rm -f "$zst.part"' EXIT
  zstd -q "-$ZSTD_LEVEL" "-T$threads" -- "$IMAGE" -o "$zst.part"
  zstd -q -t "$zst.part" || die "Compressed image verification failed"
  mv -n "$zst.part" "$zst"
  trap - EXIT
  sums="$(dirname "$zst")/SHA256SUMS"
  ( cd "$(dirname "$zst")" && sha256sum "$(basename "$zst")" >"$sums" )
  log "Compressed flashable image: $zst"
  log "Checksum: $sums"
  if [[ "$REMOVE_RAW" == 1 ]]; then
    rm -f -- "$IMAGE"
    log "Removed uncompressed image after successful verification"
  fi
fi
log "Default boots safe console; choose experimental desktop in the EFI menu"
log "DO NOT flash this image onto the internal NVMe without backing it up"
