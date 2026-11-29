#!/usr/bin/env bash
# Experimental Zaviya Steam Frame ARM64 -> Gaokun3 UEFI image.
# This script writes an IMAGE FILE only; it never repartitions the host disk.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${STEAMOS_WORK:-$ROOT/.work}"
STEAMOS_ROOTFS="${STEAMOS_ROOTFS:-$WORK/steam-frame-rootfs}"
GAOKUN3_IMAGE="${GAOKUN3_IMAGE:-$WORK/zaviya-gaokun3-uefi.img}"
export STEAMOS_ROOTFS GAOKUN3_IMAGE
log() { printf '[gaokun3-zaviya] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

usage() {
  cat <<EOF
Usage: sudo -E ./make-steamos-gaokun3.sh [--kernel-only | --image-only]

Environment:
  STEAMOS_WORK             Build scratch dir (default: .work)
  STEAMOS_ROOTFS           Pre-extracted official Steam Frame ARM64 rootfs
  GAOKUN3_KERNEL_OUT       Staged Gaokun3 kernel directory (default: auto-build)
  GAOKUN_FIRMWARE_DIR      Gaokun3 firmware directory (default: sparse-checkout)
  GAOKUN_ASSETS_DIR        Existing AOSC Gaokun3 device tools (auto-provided)
  MESA_STACK              Zaviya scripts/build-mesa.sh output, e.g. /work/mesa/out
  GAMESCOPE_BUILD          Optional Zaviya patched gamescope build dir
  SYSTEMD_BOOT_AA64_EFI    Optional ARM64 EFI binary if absent from Frame rootfs
  GAOKUN3_IMAGE            Output image path (must not already exist)
  GAOKUN3_ROOT_MIB         Root partition size in MiB (default: 20480)
  GAOKUN3_HOME_MIB         Home partition size in MiB (default: 4096)

The initial image defaults to a debug console boot entry. The graphical
session, A690 Mesa Vulkan, FEX and Steam games require hardware verification.
EOF
}
KERNEL_ONLY=0
IMAGE_ONLY=0
while (( $# )); do
  case "$1" in
    --kernel-only) KERNEL_ONLY=1 ;;
    --image-only) IMAGE_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done
[[ "$KERNEL_ONLY" != 1 || "$IMAGE_ONLY" != 1 ]] || die 'conflicting options'
mkdir -p "$WORK"
if [[ "$IMAGE_ONLY" != 1 ]]; then
    if [[ -z "${GAOKUN3_KERNEL_OUT:-}" ]]; then
        log 'building pinned 7.2.15-bore Gaokun3 kernel'
        bash "$ROOT/external-and-mods/kernel-gaokun3/build.sh"
        GAOKUN3_KERNEL_OUT="${GAOKUN3_WORK:-$WORK/gaokun3}/output/current"
    fi
fi
: "${GAOKUN3_KERNEL_OUT:?GAOKUN3_KERNEL_OUT required for --image-only}"
export GAOKUN3_KERNEL_OUT

if [[ "$KERNEL_ONLY" == 1 ]]; then
    log "kernel staged: $GAOKUN3_KERNEL_OUT"
    exit 0
fi
if [[ "${EUID}" != 0 ]]; then
    die 'image assembly requires root. Run sudo -E with a Linux filesystem as the work directory'
fi
for cmd in curl unsquashfs python3 rsync mount umount sha256sum; do
    command -v "$cmd" >/dev/null || die "missing $cmd"
done

# Reuse the same pinned official Steam Frame image and casync extraction code
# as Zaviya's make-steamos-sm8650.sh. No base kernel or OpenABL is imported.
STEAMOS_BUILD="${STEAMOS_BUILD:-20261104.6131433}"
STEAMOS_VERSION="${STEAMOS_VERSION:-0.6.0}"
BUNDLE="deckard-${STEAMOS_BUILD}-${STEAMOS_VERSION}"
URL="https://steamdeck-images.steamos.cloud/vr/${STEAMOS_BUILD}"
DOWNLOAD="$WORK/steamframe-${STEAMOS_BUILD}"
if [[ ! -x "$STEAMOS_ROOTFS/usr/bin/bash" ]]; then
    log "fetching official Steam Frame ARM64 rootfs: $BUNDLE"
    mkdir -p "$DOWNLOAD" "$STEAMOS_ROOTFS"
    if [[ ! -s "$DOWNLOAD/bundle/rootfs.img.caibx" ]]; then
        curl -fL --retry 3 -o "$DOWNLOAD/$BUNDLE.raucb" "$URL/$BUNDLE.raucb"
        unsquashfs -q -d "$DOWNLOAD/bundle" "$DOWNLOAD/$BUNDLE.raucb"
    fi
    EXPECTED="$(sed -n '/^\[image.rootfs\]/,/^\[/{s/^sha256=//p}' "$DOWNLOAD/bundle/manifest.raucm")"
    [[ "$EXPECTED" =~ ^[a-fA-F0-9]{64}$ ]] || die 'rootfs SHA256 missing from RAUC manifest'
    if [[ ! -s "$DOWNLOAD/rootfs.img" || "$(sha256sum "$DOWNLOAD/rootfs.img" | awk '{print $1}')" != "$EXPECTED" ]]; then
        log 'reconstructing casync rootfs.img'
        python3 "$ROOT/scripts/extract_rootfs.py" \
          --caibx "$DOWNLOAD/bundle/rootfs.img.caibx" --output "$DOWNLOAD/rootfs.img" \
          --store "$URL/$BUNDLE.castr" \
          --store 'https://steamdeck-images.steamos.cloud/vr/chunks.castr' \
          --expected-sha256 "$EXPECTED"
    fi
    SOURCE_MNT="$WORK/.frame-rootfs-ro"
    mkdir -p "$SOURCE_MNT"
    mount -o loop,ro "$DOWNLOAD/rootfs.img" "$SOURCE_MNT"
    trap 'umount "$SOURCE_MNT" 2>/dev/null || true' EXIT
    rsync -aHAX --numeric-ids "$SOURCE_MNT/" "$STEAMOS_ROOTFS/"
    umount "$SOURCE_MNT"
    trap - EXIT
fi
[[ -x "$STEAMOS_ROOTFS/usr/bin/bash" ]] || die 'Steam Frame rootfs extraction failed'

# Reuse the firmware from this account's existing Linux image project, but
# keep it separate from this repository to avoid committing vendor binaries.
if [[ -z "${GAOKUN_FIRMWARE_DIR:-}" ]]; then
    FW_SRC="$WORK/gaokun-aosc-firmware"
    if [[ ! -d "$FW_SRC/.git" ]]; then
        git clone --depth=1 --filter=blob:none --sparse --branch aosc-desktop \
          https://github.com/grayawa/gaokun-aosc-build.git "$FW_SRC"
        git -C "$FW_SRC" sparse-checkout set firmware tools
    fi
    GAOKUN_FIRMWARE_DIR="$FW_SRC/firmware"
fi
[[ -d "$GAOKUN_FIRMWARE_DIR/qcom/sc8280xp" ]] || die 'Gaokun3 device firmware missing'
export GAOKUN_FIRMWARE_DIR
if [[ -z "${GAOKUN_ASSETS_DIR:-}" && -n "${FW_SRC:-}" && -d "$FW_SRC/tools" ]]; then
    GAOKUN_ASSETS_DIR="$FW_SRC/tools"
fi
export GAOKUN_ASSETS_DIR

if [[ -z "${MESA_STACK:-}" ]]; then
    log 'WARNING: no Mesa build given; official Frame A750 Mesa is NOT suitable for Adreno 690'
    log 'Build Mesa via scripts/build-mesa.sh and rerun with MESA_STACK=/work/mesa/out'
fi

log 'assembling experimental GPT/UEFI disk image'
bash "$ROOT/scripts/make-gaokun3-efi-image.sh"
log "done: $GAOKUN3_IMAGE"
