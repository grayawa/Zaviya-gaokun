#!/usr/bin/env bash
# Prepare the same pinned Steam Frame ARM64 rootfs consumed by upstream Zaviya.
# No OpenABL kernel, Android boot.img, or handheld overlays are installed here.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${STEAMOS_WORK:-$ROOT/.work}"
ROOTFS="${STEAMOS_ROOTFS:-$WORK/steam-frame-rootfs}"
BUILD="${STEAMOS_BUILD:-20261104.6131433}"
VERSION="${STEAMOS_VERSION:-0.6.0}"
BUNDLE="deckard-$BUILD-$VERSION"
URL="https://steamdeck-images.steamos.cloud/vr/$BUILD"
DL="$WORK/steamframe-$BUILD"
ROOT_IMAGE="$DL/rootfs.img"
MOUNT="$WORK/.frame-rootfs-ro"

log() { echo "[gaokun3-frame-rootfs] $*" >&2; }
die() { echo "[gaokun3-frame-rootfs] ERROR: $*" >&2; exit 1; }
[[ "$EUID" == 0 ]] || die 'Root required for loop mount and ownership-preserving copy'
for tool in curl unsquashfs python3 sha256sum rsync mount umount; do
  command -v "$tool" >/dev/null || die "Missing $tool"
done
if [[ -x "$ROOTFS/usr/bin/bash" ]]; then
  log "Existing ARM64 rootfs found: $ROOTFS"
  exit 0
fi
mkdir -p "$DL" "$ROOTFS" "$MOUNT"
if [[ ! -s "$DL/bundle/rootfs.img.caibx" ]]; then
  log "Fetching pinned Steam Frame RAUC image ($BUNDLE)"
  curl -fL --retry 3 --output "$DL/$BUNDLE.raucb" "$URL/$BUNDLE.raucb"
  rm -rf "$DL/bundle"
  unsquashfs -q -d "$DL/bundle" "$DL/$BUNDLE.raucb"
fi
manifest="$DL/bundle/manifest.raucm"
[[ -s "$manifest" && -s "$DL/bundle/rootfs.img.caibx" ]] ||
  die 'Steam Frame RAUC manifest/casync index missing'
expected="$(sed -n '/^\[image.rootfs\]/,/^\[/{s/^sha256=//p}' "$manifest")"
[[ "$expected" =~ ^[0-9a-fA-F]{64}$ ]] || die 'Invalid rootfs SHA256 in RAUC manifest'
if [[ ! -s "$ROOT_IMAGE" || "$(sha256sum "$ROOT_IMAGE" | cut -d' ' -f1)" != "$expected" ]]; then
  log 'Reconstructing rootfs image from official casync chunks'
  python3 "$ROOT/scripts/extract_rootfs.py" \
    --caibx "$DL/bundle/rootfs.img.caibx" \
    --output "$ROOT_IMAGE" \
    --store "$URL/$BUNDLE.castr" \
    --store "https://steamdeck-images.steamos.cloud/vr/chunks.castr" \
    --expected-sha256 "$expected"
fi
log "Extracting ARM64 rootfs to $ROOTFS"
mounted=0
cleanup() {
  if [[ "$mounted" == 1 ]]; then umount "$MOUNT" || true; fi
}
trap cleanup EXIT
mount -o loop,ro "$ROOT_IMAGE" "$MOUNT"
mounted=1
rsync -aHAX --numeric-ids --filter='-x btrfs.*' "$MOUNT/" "$ROOTFS/"
umount "$MOUNT"
mounted=0
trap - EXIT
[[ -x "$ROOTFS/usr/bin/bash" && -s "$ROOTFS/usr/lib/systemd/systemd" ]] ||
  die 'Steam Frame rootfs extraction incomplete'
log "Steam Frame ARM64 rootfs prepared: $ROOTFS"
