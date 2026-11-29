# Gaokun3 / Huawei MateBook E Go: experimental Zaviya UEFI port

**Status: first-stage source integration only. No successful hardware boot has
been confirmed. Do not flash to the internal NVMe or treat this as a release.**

This target differs from Zaviya's Qualcomm Android handheld targets:

| | Gaokun3 | Existing Zaviya SM8550/SM8650 |
|---|---|---|
| SoC | SC8280XP / 8cx Gen 3 | Snapdragon 8 Gen 2/3 |
| GPU | Adreno 690 | Adreno 740/750 |
| Firmware | Qualcomm UEFI | OpenABL/Android boot images |
| Kernel | grayawa/gaokun3-kernel-radxa-remix | ROCKNIX + device patches |
| Disk | GPT / ESP / ext4 root / ext4 home | MBR / BOOT KERNEL / ext4 |
| Boot entry | systemd-boot AA64 + Linux EFI stub + DTB | OpenABL + Android KERNEL |

The separate kernel build retains the working Gaokun3-specific display, NVMe,
touch and EC code instead of applying SM8550 patches. The source is pinned in
[`external-and-mods/kernel-gaokun3/source.env`](../external-and-mods/kernel-gaokun3/source.env).
SteamOS-specific Kconfig requirements live in `steamos.config`.

## Build on an ARM64 Linux host

A native aarch64 build host is preferred, although the kernel script accepts
`CROSS_COMPILE=aarch64-linux-gnu-` on other Linux machines. Build files must
reside on a Linux filesystem (ext4, xfs, btrfs), not exFAT or FAT32.

Install the standard kernel and disk-image dependencies, e.g. on Ubuntu:

```sh
sudo apt-get update
sudo apt-get install -y git make gcc bc bison flex libssl-dev libelf-dev \
  dwarves rsync kmod python3 cpio curl squashfs-tools \
  parted dosfstools e2fsprogs util-linux zstd
```

Stage the pinned Gaokun3 kernel + modules + DTB:

```sh
export STEAMOS_WORK=/work/gaokun3-steamos
bash external-and-mods/kernel-gaokun3/build.sh

# The current symlink points to a versioned directory containing:
# boot/Image, dtbs/qcom/sc8280xp-huawei-gaokun3.dtb,
# modules/<kernelrelease>/, config-<kernelrelease>, kernel-release.txt
```

The existing Gaokun3 firmware is obtained from the `aosc-desktop` branch of
`grayawa/gaokun-aosc-build` by the wrapper, using a sparse checkout. Nothing
from the AOSC rootfs or its package manager is imported.

Prepare the official Steam Frame ARM64 rootfs and make a **USB image file**:

```sh
export STEAMOS_WORK=/work/gaokun3-steamos
export GAOKUN3_KERNEL_OUT="$STEAMOS_WORK/gaokun3/output/current"
export GAOKUN3_IMAGE="$STEAMOS_WORK/zaviya-gaokun3-debug.img"
sudo -E bash ./make-steamos-gaokun3.sh --image-only
```

The wrapper fetches the same Steam Frame rootfs bundle used by upstream Zaviya,
reconstructs the rootfs from casync chunks, installs Gaokun3 kernel, DTB,
modules, firmware and generates a GPT image with an AA64 UEFI boot entry.
Pre-extracted rootfs can be supplied with `STEAMOS_ROOTFS`.

**EFI binary requirement:** The image builder expects ARM64
`/usr/lib/systemd/boot/efi/systemd-bootaa64.efi` inside the Frame rootfs.
If absent, provide `SYSTEMD_BOOT_AA64_EFI=/path/to/systemd-bootaa64.efi`
from a trusted **ARM64** systemd-boot package. Host-side x86 `bootctl` must
not be used to install a bootloader for this image.

## Adreno 690 / Mesa

The official Steam Frame image is built for Adreno 750. It should not be
considered GPU-ready on an Adreno 690 without a replacement Mesa stack.
Zaviya already has a `scripts/build-mesa.sh` builder for ARM64 Turnip/Zink
and FEX x86/i386 guest graphics. Build this against the extracted rootfs,
then set `MESA_STACK` to the produced `out` directory:

```sh
export STEAMOS_WORK=/work/gaokun3-steamos
sudo bash scripts/build-mesa.sh "$STEAMOS_WORK/steam-frame-rootfs" \
  prepare aarch64 x86_64 i386

export MESA_STACK=/work/mesa/out
export GAOKUN3_KERNEL_OUT="$STEAMOS_WORK/gaokun3/output/current"
export GAOKUN3_IMAGE="$STEAMOS_WORK/zaviya-gaokun3-mesa.img"
sudo -E bash make-steamos-gaokun3.sh --image-only
```

The Mesa builder's default work directory is `/work/mesa`; set
`MESA_WORK` if you use another filesystem. All of these Mesa outputs are
**build inputs**, not a guarantee of Vulkan or Gamescope compatibility.
When supplied, the image copies the native Mesa and any present x86_64/i386
guest libraries; missing guest slices are reported.

A patched Gamescope tree may also be staged using `GAMESCOPE_BUILD`.
The first stage does not transplant Zaviya's device-specific KONKR/AYN
power controls, InputPlumber fake Steam Deck controller, or OpenABL updater.

## Boot, diagnostics and limitations

The generated image has three partitions:

- p1: FAT32 ESP containing `EFI/BOOT/BOOTAA64.EFI`, Linux EFI-stub Image,
  board DTB and systemd-boot loader entries
- p2: ext4 root with Steam Frame ARM64 userspace and Gaokun3 modules/firmware
- p3: ext4 `/home`

The default selection is **Debug Console**, using
`systemd.unit=multi-user.target`, to avoid falsely assuming that Steam
Game Mode or the GPU stack works. A separate **Graphical** entry is provided
for testing. The kernel has the NVMe and ext4 drivers compiled in, so this
initial layout deliberately boots without an initramfs. If the NVMe root
cannot be mounted, that assumption must be revisited using early console logs.

Secure Boot must be disabled or the EFI files must be signed with an enrolled
key. Do **not** replace the firmware, erase the internal drive or flash
Android/OpenABL images to this UEFI device. Write the disk image to an
**external USB drive** only after checking its device path; the repository
does not automate this destructive step.

For an initial successful boot, capture:

```sh
uname -a
cat /proc/cmdline
findmnt /
ls /dev/dri/
dmesg | grep -Ei 'msm|a690|gmu|nvme|firmware|efi|drm' | tail -100
modinfo msm 2>/dev/null | head
```

Only after a stable console boot should you attempt:
`vulkaninfo --summary`, a KDE Wayland session, Gamescope, Steam ARM64,
FEX/Proton, and finally any specific game (VRChat is a separate compatibility
question; Easy Anti-Cheat is not solved by switching to Linux).

## Current validation state

- Source tree integration and scripts committed: yes.
- GitHub Actions ARM64 kernel build: defined; result may still be pending.
- Steam Frame rootfs image composition: implemented, not yet exercised end-to-end.
- AA64 systemd-boot boot: not tested on a physical MateBook E Go.
- Adreno 690 Vulkan, Gamescope and VRChat: not tested.

Please report kernel build logs and UEFI boot diagnostics before declaring
the port functional.
