# Huawei MateBook E Go Performance / Gaokun3 (SC8280XP)

Status: **experimental development port; not verified on physical hardware**.

This target reuses the shared Zaviya SteamOS-for-ARM userspace and **our own
Gaokun3 board kernel**, but uses the MateBook's stock **UEFI** boot path, **not**
ROCKNIX/OpenABL, Qualcomm Android boot images, or fastboot.

The first milestone is a **removable USB disk** with a conservative console
boot option. This is **not yet a game-ready release**. The Steam Frame / SM8650
GPU userspace cannot be assumed to work on the Adreno 690.

## Sources and pins

| Component | Source |
| --- | --- |
| Kernel | [grayawa/gaokun3-kernel-radxa-remix](https://github.com/grayawa/gaokun3-kernel-radxa-remix/tree/7.2.15-bore) |
| Kernel branch | `7.2.15-bore |
| Pinned commit | `5b35961926519b845cb919c94e275679d7e42f69 |
| Hardware assets | [grayawa/gaokun-aosc-build](https://github.com/grayawa/gaokun-aosc-build/tree/aosc-desktop), branch `aosc-desktop |
| Board DTB | `sc8280xp-huawei-gaokun3.dtb |
| Rootfs | Existing Zaviya ARM64 rootfs / uncompressed Zaviya .img (p2 root, p3 home) |

The gaokun3 kernel is a downstream kernel with the MateBook-specific EC,
battery, touch/display, Qualcomm GPU, NVMe, Wi-Fi and audio drivers. No
unrelated SM8550 kernel or device tree is substituted.

## 1. Build the kernel

From this repository's root:

```bash
sudo apt-get update
sudo apt-get install -y git build-essential gcc-aarch64-linux-gnu \
  bc bison flex libssl-dev libelf-dev dwarves rsync kmod \
  uuid-runtime util-linux dosfstools e2fsprogs

# An ARM64 Linux host can compile natively; x86_64 cross-compiles with aarch64-linux-gnu-.
JOBS=8 bash external-and-mods/kernel-gaokun3/build.sh
```

The build pins the exact source commit (to prevent unnoticed upstream changes)
and merges Zaviya's shared SteamOS config fragment with `gaokun3_defconfig,
then validates EFI, OverlayFS, ftrace, Binder and ntsync. On success:

```text
gaokun3-work/kernel-output/
  kernel-release
  kernel-commit
  boot/Image
  dtbs/sc8280xp-huawei-gaokun3.dtb
  config-<kernelrelease>
  modules/<kernelrelease>/
```

**Note:** This build is for EL1. There is no EL2 / KVM requirement to boot
Zaviya, and no experimental EL2 firmware is flashed.

## 2. Get Zaviya userspace and Gaokun firmware

You can reuse a *previously extracted* Zaviya ARM64 rootfs, or use a Zaviya
microSD image. For a release compressed as `.img.zst, decompress it first:

```bash
zstd -d zaviya-<chip>.img.zst -o zaviya-source.img
git clone --depth=1 -b aosc-desktop \
  https://github.com/grayawa/gaokun-aosc-build.git ../gaokun-aosc-build
```

The source image **must contain the Zaviya userland**, including KDE, Steam
client and FEX/Proton; a Fedora/AOSC rootfs is not interchangeable here.
A source image from another SoC may contain that device's services and Mesa
stack. This port masks a few handheld-only services but does **not** yet
fully de-device the Zaviya userspace.

## 3. Create a new GPT/UEFI USB image

```bash
sudo bash make-steamos-gaokun3.sh \
  --source-image ./zaviya-source.img \
  --kernel-out ./gaokun3-work/kernel-output \
  --aosc-assets ../gaokun-aosc-build \
  --output ./zaviya-gaokun3-uefi.img
```

Or use an already prepared rootfs:

```bash
sudo bash make-steamos-gaokun3.sh \
  --rootfs-dir /work/rootfs \
  --kernel-out ./gaokun3-work/kernel-output \
  --aosc-assets ../gaokun-aosc-build \
  --output ./zaviya-gaokun3-uefi.img
```

The image builder requires root to mount source filesystems and create the
image, but **only writes the specified regular output file**. It refuses to
overwrite an existing output and refuses paths under `/dev. It does not
modify the host's EFI NVRAM or internal partitions.

If the source rootfs does not include `systemd-bootaa64.efi, pass a **trusted
ARM64** systemd-boot binary with `--efi-loader /path/to/systemd-bootaa64.efi.
Do not supply an x86-64 EFI binary.

Default partitions:

| Partition | Format | Size | Purpose |
| --- | --- | --- | --- |
| p1 | FAT32 / ESP | 1 GiB | `EFI/BOOT/BOOTAA64.EFI, Image, DTB, loader entries |
| p2 | ext4 | 16 GiB | Zaviya rootfs, kernel modules, Gaokun firmware |
| p3 | ext4 + casefold | 4 GiB | `/home/steamos |

Sizes can be increased with `--root-mib and `--home-mib. They do not
automatically expand after writing to a larger USB drive.

The EFI menu provides:

- **Safe console** (default) with `systemd.unit=multi-user.target
- **Experimental desktop** with `systemd.unit=graphical.target

It boots the native ARM64 EFI-stub `Image, with
`devicetree /gaokun3/gaokun3.dtb and `root=PARTUUID=... from the GPT. No
initramfs is used for this initial port, so NVMe, ext4 and EFI support must be
compiled into the kernel.

## 4. Test on hardware

Write the image **only to a spare USB device**. Verify the target with
`lsblk before using any flashing utility. Leave the internal Windows/Linux
NVMe partitions alone.

1. In firmware settings, disable Secure Boot for this unsigned test build.
2. Use the firmware boot selection menu to select the ARM64 USB EFI image.
3. Select `Zaviya Gaokun3 (safe console) first.
4. Collect `dmesg, `journalctl -b, `lsmod, `ls /dev/dri and `ls /dev/nvme*.
5. If the console works, test hardware-accelerated KDE, then Vulkan, and only
   then Gamescope / Steam.

Be aware that prebuilt Zaviya images may carry default credentials, SSH
settings and passwordless sudo. **Do not expose the test image to untrusted
networks until these are audited.**

## Known unfinished work

- **GPU:** Validate Adreno 690 on Mesa/Turnip. A target-specific Mesa build
  may be supplied with `--mesa-stack /path/to/aarch64/DESTDIR. Validate Zink,
  Vulkan and the x86_64/i386 FEX guest Mesa slices before gaming.
- **Rootfs clean-up:** Zaviya's SM8550/SM8650-specific units, Game Mode
  panel assumptions and device-control plugins require further gating.
- **First-boot services:** Test systemd units and permissions in a real boot.
- **Input and audio:** Validate Gaokun3 display orientation, touchscreen,
  detachable keyboard, Bluetooth, ADSP, audio UCM and charging/suspend.
- **Gamescope / FEX / Proton:** The device kernel alone cannot guarantee
  Steam Game Mode or any particular Windows game works.
- **Image build:** A full end-to-end image creation and physical UEFI boot
  have **not yet been completed**.

For reference, the Gaokun3 AOSC OS CI uses the same general
systemd-boot/DTB approach, but Zaviya retains its own SteamOS userspace.

This fork's development work is intentionally kept apart from
`grayawa/gaokun-aosc-build and Zaviya upstream.
