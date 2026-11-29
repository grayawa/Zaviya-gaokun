# Zaviya for Huawei MateBook E Go Performance (Gaokun3)

**Experimental source port — not yet confirmed bootable on physical hardware.**
This target reuses the Zaviya ARM64 userspace with the maintained Gaokun3
SC8280XP kernel, and boots through the MateBook's native **UEFI** instead of
OpenABL. Do not flash to the internal NVMe.

## Inputs

| Component | Source |
| --- | --- |
| Kernel | [grayawa/gaokun3-kernel-radxa-remix](https://github.com/grayawa/gaokun3-kernel-radxa-remix/tree/7.2.15-bore) |
| Commit (pinned) | `5b35961926519b845cb919c94e275679d7e42f69` |
| Device files / firmware | [grayawa/gaokun-aosc-build, aosc-desktop](https://github.com/grayawa/gaokun-aosc-build/tree/aosc-desktop) |
| Kernel DTB | `sc8280xp-huawei-gaokun3.dtb` |
| Userspace | A prebuilt, uncompressed Zaviya ARM64 image, or an existing extracted Zaviya ARM64 rootfs |

The Gaokun3 kernel is built using `gaokun3_defconfig` plus Zaviya's shared
`kernel-common/steamos.config` and its Gaokun3 overrides. This is an
**EL1** boot; the experimental EL2 path is intentionally not involved.

## Build the kernel

On an ARM64 Linux host, or an x86_64 host with the ARM64 cross toolchain:

```bash
sudo apt-get update
sudo apt-get install -y git make gcc gcc-aarch64-linux-gnu \
  bc bison flex libssl-dev libelf-dev dwarves rsync kmod \
  uuid-runtime util-linux dosfstools e2fsprogs

JOBS=8 bash external-and-mods/kernel-gaokun3/build.sh
```

It writes the outputs under `gaokun3-work/kernel-output/`:

```text
boot/Image
dtbs/sc8280xp-huawei-gaokun3.dtb
modules/<kernel-release>/
config-<kernel-release>
kernel-release
kernel-commit
```

The builder checks the pinned source revision and core EFI/SteamOS options.
A configuration check or compile failure is a real blocker: do not reuse
modules from another kernel or silently switch to an unrelated SM8550 kernel.

## Prepare Zaviya rootfs and device assets

One option is an existing Zaviya microSD image (e.g. the official release for
a supported chip), decompressed from `.img.zst` to a regular `.img` file:

```bash
zstd -d zaviya-source.img.zst -o zaviya-source.img

git clone --depth=1 -b aosc-desktop \
  https://github.com/grayawa/gaokun-aosc-build.git ../gaokun-aosc-build
```

The input image must have Zaviya's expected three-partition layout, with
rootfs in p2 and home in p3. Alternatively, use a previously extracted rootfs
directory with `--rootfs-dir`. This first-stage builder **does not
automatically download the Valve Steam Frame rootfs**.

### Create a test USB image

```bash
sudo bash make-steamos-gaokun3.sh \
  --source-image ./zaviya-source.img \
  --kernel-out ./gaokun3-work/kernel-output \
  --aosc-assets ../gaokun-aosc-build \
  --output ./zaviya-gaokun3-uefi.img
```

With a pre-extracted rootfs:

```bash
sudo bash make-steamos-gaokun3.sh \
  --rootfs-dir /work/rootfs \
  --kernel-out ./gaokun3-work/kernel-output \
  --aosc-assets ../gaokun-aosc-build \
  --output ./zaviya-gaokun3-uefi.img
```

The builder writes a **new regular image file only**. It refuses an
existing output path and paths under `/dev`; it never automatically calls
`dd` or writes firmware variables. You must choose the target USB drive
separately after examining `lsblk`.

**Like AOSC, compression is now enabled by default.** Each successful image
build produces the complete `zaviya-gaokun3-uefi.img.zst` and `SHA256SUMS`
next to the raw `.img`. The complete disk is compressed, not just its rootfs.
Use `--remove-raw` to delete the `.img` **after** the `.zst` passes a zstd
integrity check; `--no-compress` is available when only the raw file is wanted.
`ZSTD_LEVEL=19` is the default, matching AOSC packaging.

```bash
sudo bash make-steamos-gaokun3.sh \
  --rootfs-dir /work/rootfs \
  --kernel-out ./gaokun3-work/kernel-output \
  --aosc-assets ../gaokun-aosc-build \
  --output ./zaviya-gaokun3-uefi.img --remove-raw

sha256sum -c SHA256SUMS
zstd -d zaviya-gaokun3-uefi.img.zst -o zaviya-gaokun3-uefi.img
```

For CI packaging tests without a kernel or rootfs, the reusable helper
`scripts/package-gaokun3-image.sh` takes any regular `.img` and verifies
and hashes its `.img.zst` output. It is covered by a small GitHub Actions
round-trip test.

## One-click GitHub Actions img.zst build

From the fork's **Actions** tab, select
**Build Gaokun3 UEFI img.zst (experimental)** and run it on the
`gaokun3-uefi-port` branch. It performs a pinned Gaokun3 kernel build,
fetches the official Steam Frame ARM64 rootfs using Zaviya's casync extractor,
stages AOSC Gaokun3 firmware, creates the GPT image and compresses it.

- The artifact `gaokun3-uefi-img-zst` contains the **complete `.img.zst`**,
  with no extra ZIP wrapping (when supported by the Actions artifact action).
- The separate `gaokun3-uefi-metadata` artifact contains `SHA256SUMS`.
- An optional `publish_release` switch publishes an **experimental prerelease**.
  GitHub Release assets over 2 GiB are split into `.part-000` etc.; reassemble
  them with `cat` before verifying the complete `.img.zst`.

**Important:** This Actions target uses the *official Steam Frame rootfs* as
its initial base; it is **not yet a complete Zaviya Game Mode distribution**.
The physical boot, A690 graphics, Steam/FEX/Proton and VRChat remain untested.
Large image builds also depend on the ARM64 runner having enough free disk space.

The default GPT layout has an ESP (FAT32, 1 GiB), ext4 root (16 GiB), and
ext4 home (4 GiB). Increase sizes with `--root-mib` and `--home-mib`.
No automatic expansion is currently implemented.

If your source rootfs lacks a usable `systemd-bootaa64.efi`, supply an ARM64
binary from a trusted package using `--efi-loader`. Do not use the
build host's x86_64 `bootctl` EFI binary.

There are two systemd-boot entries, both with the Gaokun3 DTB and
`root=PARTUUID=...`:

- `Safe console` (default), using `systemd.unit=multi-user.target`
- `Experimental desktop`, using `systemd.unit=graphical.target`

The first-stage design boots without an initramfs. It therefore requires
`CONFIG_BLK_DEV_NVME=y`, `CONFIG_EXT4_FS=y` and a working ARM64 EFI stub
built into the kernel.

## Graphics, Steam, and compatibility

**Adreno 690 is not the Steam Frame's Adreno 750.** The source Zaviya image
may contain an A740/A750-targeted Mesa stack and device-specific services.
The image builder retains those unless replacements are provided, so
hardware-accelerated Game Mode must not be assumed.

The optional `--mesa-stack` argument installs a custom ARM64 Turnip/Zink
stack and any available FEX guest Mesa libraries from Zaviya's
`scripts/build-mesa.sh` output. Even after this, Vulkan, Gamescope,
Steam ARM64, FEX/Proton, and individual games need testing.

VRChat remains a separate question: its compatibility and anti-cheat cannot
be established merely by successfully booting Zaviya.

## First boot and logging

Disable Secure Boot for unsigned test files, or sign them with an enrolled
key. Boot the external USB via the MateBook's firmware boot menu. Start with
the safe console entry and collect:

```bash
uname -a
cat /proc/cmdline
findmnt /
ls -la /dev/dri/
ls /dev/nvme* 2>/dev/null
dmesg | grep -Ei 'msm|a690|gmu|nvme|firmware|efi|drm' | tail -100
journalctl -b --no-pager | tail -200
```

After a stable console boot, test Wi-Fi, EC/battery, audio UCM, keyboard,
touchscreen and screen orientation. Then evaluate Turnip Vulkan and KDE;
Gamescope and Steam are later validation stages.

Note that some prebuilt Zaviya builds enable SSH, use default credentials
and grant passwordless sudo. Audit these settings before connecting the test
image to any untrusted network.

## Verification status

| Check | State |
| --- | --- |
| Source integration | Committed |
| Shell syntax and static CI | Configured |
| Full 7.2.15 kernel compile | Not completed by this branch |
| GPT/UEFI image creation and .img.zst compression | Implemented; package smoke test in CI |
| Physical USB boot | Not tested |
| Adreno 690 Vulkan / Gamescope / VRChat | Not tested |

All changes live on `gaokun3-uefi-port`; `main` and the AOSC build repo remain
unchanged.
