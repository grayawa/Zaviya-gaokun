#!/usr/bin/env bash
set -euo pipefail
work="$1"
mkdir -p "$work"
cd "$work"
base=https://github.com/hashtagbasit/Zaviya/releases/download/v1.4
name=steamos-arm-port-sm8550-v1.4.7z
curl -fL --retry 5 -o SHA256SUMS "$base/SHA256SUMS"
for part in 001 002 003; do
  curl -fL --retry 5 -o "$name.$part" "$base/$name.$part"
  grep -F "$name.$part" SHA256SUMS | sha256sum -c - >&2
done
7z x -y "$name.001" >&2
rm -f "$name".00{1,2,3}
mapfile -t images < <(find "$PWD" -type f -name '*.img')
[[ ${#images[@]} == 1 ]] || { echo "Expected exactly one raw image" >&2; exit 1; }
sfdisk -l "${images[0]}" >&2
printf '%s\n' "${images[0]}"
