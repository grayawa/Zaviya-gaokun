#!/usr/bin/env bash
# Produce a complete flashable .img.zst, plus a SHA256SUMS file, like AOSC CI.
# This helper can be tested independently with a tiny synthetic .img.
set -euo pipefail
usage() {
  echo "Usage: $0 IMAGE.img [--remove-raw]" >&2
  echo "Environment: ZSTD_LEVEL=19 (1..19), ZSTD_THREADS=0" >&2
}
if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then usage; exit 0; fi
[[ $# -ge 1 && $# -le 2 ]] || { usage; exit 2; }
IMAGE="$1"
REMOVE_RAW=0
if [[ $# == 2 ]]; then
  [[ "$2" == --remove-raw ]] || { usage; exit 2; }
  REMOVE_RAW=1
fi
LEVEL="${ZSTD_LEVEL:-19}"
THREADS="${ZSTD_THREADS:-0}"
[[ "$LEVEL" =~ ^([1-9]|1[0-9])$ ]] || { echo 'ZSTD_LEVEL must be 1..19' >&2; exit 2; }
[[ "$THREADS" =~ ^[0-9]+$ ]] || { echo 'ZSTD_THREADS must be >= 0' >&2; exit 2; }
[[ "$IMAGE" == *.img && "$IMAGE" != /dev/* && -f "$IMAGE" && -s "$IMAGE" ]] ||
  { echo 'Input must be a nonempty regular .img file (not a device)' >&2; exit 2; }
command -v zstd >/dev/null || { echo 'Install zstd first' >&2; exit 1; }
command -v sha256sum >/dev/null || { echo 'Missing sha256sum' >&2; exit 1; }
IMAGE="$(readlink -f "$IMAGE")"
ZST="$IMAGE.zst"
PART="$ZST.part"
[[ ! -e "$ZST" && ! -e "$PART" ]] ||
  { echo "Refusing to overwrite $ZST or $PART" >&2; exit 2; }
trap 'rm -f -- "$PART"' EXIT
echo "[gaokun3-package] Compressing $(basename "$IMAGE") (level $LEVEL, threads $THREADS)" >&2
zstd -q "-$LEVEL" "-T$THREADS" -o "$PART" -- "$IMAGE"
zstd -q -t -- "$PART"
# The file does not get its final artifact name until verification succeeds.
mv -n -- "$PART" "$ZST"
SUMS="$(dirname "$ZST")/SHA256SUMS"
(cd "$(dirname "$ZST")" && sha256sum "$(basename "$ZST")" >"$SUMS")
if [[ "$REMOVE_RAW" == 1 ]]; then rm -- "$IMAGE"; fi
trap - EXIT
echo "[gaokun3-package] $ZST" >&2
echo "[gaokun3-package] $SUMS" >&2
