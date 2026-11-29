#!/usr/bin/env bash
# Install Gaokun3 components into an unpacked Steam Frame / Zaviya ARM64 rootfs.
# This is deliberately separate from SM8550/SM8650's OpenABL and AYN overlays.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
R="${1:?usage: apply-gaokun3-rootfs.sh ROOTFS KERNEL_OUTPUT_DIR [MESA_OUT]}"
K="$(readlink -f "${2:?missing staged kernel directory}")"
MESA="${3:-}"
log() { echo "[gaokun3-rootfs] $*" >&2; }
die() { log "ERROR: $*"; exit 1; }
[[ -f "$R/usr/bin/bash" ]] || die "not a Steam Frame rootfs: $R"
[[ -s "$K/boot/Image" && -s "$K/dtbs/qcom/sc8280xp-huawei-gaokun3.dtb" ]] || die "missing Gaokun3 Image/DTB"
KREL="$(cat "$K/kernel-release.txt" 2>/dev/null || true)"
if [[ -z "$KREL" ]]; then
    # Older CI artifacts may dereference the 'current' symlink into a folder.
    mod_dirs=("$K"/modules/*)
    [[ "${#mod_dirs[@]}" == 1 && -d "${mod_dirs[0]}" ]] || die 'cannot determine kernel release'
    KREL="$(basename "${mod_dirs[0]}")"
fi
[[ -d "$K/modules/$KREL" ]] || die "missing modules/$KREL"
mkdir -p "$R/usr/lib/modules" "$R/usr/lib/firmware" "$R/etc/systemd/system" "$R/etc/systemd/user" "$R/usr/lib/environment.d"
rsync -a "$K/modules/$KREL/" "$R/usr/lib/modules/$KREL/"
rm -f "$R/usr/lib/modules/$KREL/build" "$R/usr/lib/modules/$KREL/source"

# Never replace an existing populated Wi-Fi hw2.1 directory with Gaokun's
# hw2.1 -> hw2.0 alias. Copy all other board firmware unchanged.
merge_fw() {
    local input="$1" alias="$R/usr/lib/firmware/ath11k/WCN6855/hw2.1"
    [[ -d "$input" ]] || return 0
    rsync -a --exclude='/ath11k/WCN6855/hw2.1' "$input/" "$R/usr/lib/firmware/"
    if [[ ! -e "$alias" && ! -L "$alias" && -L "$input/ath11k/WCN6855/hw2.1" ]]; then
        [[ "$(readlink "$input/ath11k/WCN6855/hw2.1")" == hw2.0 ]] || die "unexpected Wi-Fi firmware symlink"
        ln -s hw2.0 "$alias"
    fi
}
merge_fw "$K/firmware"
merge_fw "${GAOKUN_FIRMWARE_DIR:-}"

# Reuse the device's already-established module loading and KDE rotation
# from gaokun-aosc-build, not any of Zaviya's SM8550 power/input hacks.
if [[ -d "${GAOKUN_ASSETS_DIR:-}/image-assets/etc/modules-load.d" ]]; then
    mkdir -p "$R/etc/modules-load.d" "$R/etc/modprobe.d" "$R/etc/xdg/autostart"
    for name in display wifi audio; do
        src="$GAOKUN_ASSETS_DIR/image-assets/etc/modules-load.d/$name.conf"
        [[ ! -f "$src" ]] || install -m0644 "$src" "$R/etc/modules-load.d/gaokun3-$name.conf"
    done
    src="$GAOKUN_ASSETS_DIR/image-assets/etc/modprobe.d/audio-deps.conf"
    [[ ! -f "$src" ]] || install -m0644 "$src" "$R/etc/modprobe.d/gaokun3-audio-deps.conf"
    if [[ -f "$GAOKUN_ASSETS_DIR/kscreen/gaokun-display-setup" ]]; then
        install -D -m0755 "$GAOKUN_ASSETS_DIR/kscreen/gaokun-display-setup" "$R/usr/local/bin/gaokun-display-setup"
        install -D -m0644 "$GAOKUN_ASSETS_DIR/kscreen/gaokun-display-setup.desktop" "$R/etc/xdg/autostart/gaokun-display-setup.desktop"
    fi
    # AOSC's downstream UCM forces an uncalibrated high speaker gain (29).
    # Deliberately do not import it into a gaming image by default.
    log 'installed Gaokun3 module rules and KDE display rotation; audio UCM needs separate validation'
fi

if [[ -n "$MESA" ]]; then
    [[ -f "$MESA/aarch64/usr/lib/libvulkan_freedreno.so" ]] || die "MESA_OUT needs aarch64 Turnip (Adreno 690)"
    log "installing Turnip + zink Mesa from $MESA"
    cp -a "$MESA/aarch64/usr/lib/." "$R/usr/lib/"
    [[ ! -d "$MESA/aarch64/usr/share" ]] || cp -a "$MESA/aarch64/usr/share/." "$R/usr/share/"
    for arch in x86_64 i386; do
        if [[ "$arch" == i386 ]]; then libdir=lib32; else libdir=lib; fi
        if [[ -d "$MESA/$arch/usr/$libdir" ]]; then
            guest="$R/usr/share/guestos/fex-mesa"
            mkdir -p "$guest/usr/$libdir" "$guest/usr/share"
            cp -a "$MESA/$arch/usr/$libdir/." "$guest/usr/$libdir/"
            [[ ! -d "$MESA/$arch/usr/share" ]] || cp -a "$MESA/$arch/usr/share/." "$guest/usr/share/"
        else
            log "WARNING: no $arch guest Mesa; FEX/Proton graphics untested"
        fi
    done
    printf '%s\n' 'MESA_LOADER_DRIVER_OVERRIDE=zink' >"$R/usr/lib/environment.d/60-gaokun3-zink.conf"
else
    log "WARNING: no Gaokun Mesa supplied; Frame's Adreno 750 userspace is unsuitable for A690"
fi

# Shared SteamOS non-VR launch helpers. Do NOT copy the SM8550 device overlays,
# power daemons, fake gamepad, device-specific audio or OpenABL utilities.
for p in \
    usr/lib/steamos/gamescope-session \
    usr/lib/steamos/gamescope-onready \
    usr/lib/steamos/sm8550-prepare-plasma \
    usr/lib/steamos/sm8550-startplasma \
    usr/lib/steamos/desktop-steam \
    usr/bin/start-gamescope-session \
    usr/bin/steamos-session-select \
    usr/share/deckard/RUNSTEAM.sh \
    usr/share/wayland-sessions/plasma.desktop; do
    [[ -f "$ROOT/steamos-overlay/$p" ]] || continue
    install -D -m0755 "$ROOT/steamos-overlay/$p" "$R/$p"
done

# Optionally install Zaviya's patched ARM64 Gamescope.
if [[ -n "${GAMESCOPE_BUILD:-}" ]]; then
    [[ -x "$GAMESCOPE_BUILD/src/gamescope" ]] || die "GAMESCOPE_BUILD missing src/gamescope"
    for prog in gamescope gamescopectl gamescopereaper gamescopestream; do
        [[ ! -x "$GAMESCOPE_BUILD/src/$prog" ]] || install -m0755 "$GAMESCOPE_BUILD/src/$prog" "$R/usr/bin/$prog"
    done
fi

# The source image is a VR headset. Disable services that directly control
# Steam Frame hardware and/or try to repartition the USB image on first boot.
for svc in \
    steamos-boot.service efi.mount esp.mount systemd-repart.service \
    deckard-boot-images.service deckard-audio-setup.service \
    deckard-fan-control.service deckard-fpga.service deckard-fpga-resume.service \
    deckard-led-control.service deckard-typec-logger.service \
    deckard-charger.service deckard-power-monitor.service \
    adbd.service adbd-post.service usb-gadget.service usb-gadget.target \
    usb-ncm-gadget@.service usb-ncm-dnsmasq@.service \
    home-swapfile.swap swapfile.service; do
    ln -sfn /dev/null "$R/etc/systemd/system/$svc"
done
for svc in steamvr.service steamvr-logs.service steamvr-v4l2cam.service steamvr-proxmicmute.service; do
    ln -sfn /dev/null "$R/etc/systemd/user/$svc"
done
printf '%s\n' gaokun3-zaviya > "$R/etc/hostname"
log "staged $KREL; first boot should use Debug Console, not Game Mode"
