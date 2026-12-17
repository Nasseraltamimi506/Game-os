#!/usr/bin/env bash
#
# GameOS ISO builder (Debian 13 "trixie" + live-build)
#
# Builds a bootable, installable gaming ISO (XFCE desktop, Steam, GameMode,
# Epic Games Launcher, GeForce NOW helper, Fortnite/EAC v2 kernel settings).
#
#   On GitHub : the workflow build-iso.yml runs this script in a debian:trixie container.
#   Locally   : run as root on Debian 13 (or inside a debian:trixie container):
#                 sudo bash build-iso.sh
#
# Environment variables:
#   BUILD_DIR      build folder            (default: /var/tmp/gameos-build)
#   GENERATE_ONLY  1 = only write the live-build config tree, do not build
#   ALLOW_ANY_HOST 1 = skip the "must be Debian 13" check (not recommended)
#
set -euo pipefail

log()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[warn] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[error] %s\033[0m\n' "$*" >&2; exit 1; }

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${BUILD_DIR:-/var/tmp/gameos-build}"
GENERATE_ONLY="${GENERATE_ONLY:-0}"
ALLOW_ANY_HOST="${ALLOW_ANY_HOST:-0}"

# Always leave a copy of the build log next to this script, even when the build fails.
trap 'cp -f "$BUILD_DIR/build.log" "$SRC_DIR/build.log" 2>/dev/null || true' EXIT

if [ "$GENERATE_ONLY" != "1" ]; then
  [ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash $0"
  # shellcheck disable=SC1091
  . /etc/os-release
  if [ "$ALLOW_ANY_HOST" != "1" ] && { [ "${ID:-}" != "debian" ] || [ "${VERSION_ID:-}" != "13" ]; }; then
    die "This must run on Debian 13 (found ${PRETTY_NAME:-unknown}). Use a debian:trixie container, or set ALLOW_ANY_HOST=1."
  fi
  log "Installing the build tools"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y live-build debootstrap xorriso squashfs-tools mtools dosfstools \
    syslinux syslinux-common isolinux grub-pc-bin grub-efi-amd64-bin cpio curl ca-certificates
fi

log "Writing the live-build configuration to $BUILD_DIR"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"
mkdir -p auto \
  config/package-lists \
  config/hooks/live \
  config/includes.installer \
  config/includes.chroot/etc/sysctl.d \
  config/includes.chroot/etc/default/grub.d \
  config/includes.chroot/usr/local/bin

# ---------------------------------------------------------------------------
# lb config options (distribution, installer, repositories)
# --debian-installer live is what Debian's own trixie live images use.
cat > auto/config <<'__AUTO_CONFIG__'
#!/bin/sh
set -e
lb config noauto \
    --distribution trixie \
    --architectures amd64 \
    --archive-areas "main contrib non-free non-free-firmware" \
    --binary-images iso-hybrid \
    --debian-installer live \
    --debian-installer-distribution trixie \
    --mirror-bootstrap "http://deb.debian.org/debian/" \
    --mirror-binary "http://deb.debian.org/debian/" \
    --iso-application "GameOS" \
    --iso-publisher "GameOS" \
    --iso-volume "GameOS" \
    --image-name "gameos" \
    --win32-loader false \
    "${@}"
__AUTO_CONFIG__

# ---------------------------------------------------------------------------
# Core packages. Only packages that certainly exist in Debian 13 go here, because a
# wrong name stops the whole build. Gaming packages are installed by the hook below,
# one by one, so a missing package is skipped and reported instead of failing the build.
cat > config/package-lists/gameos.list.chroot <<'__PACKAGES__'
# Desktop (light XFCE)
xorg
xfce4
xfce4-terminal
lightdm
lightdm-gtk-greeter
network-manager
network-manager-gnome
firefox-esr
pavucontrol
pipewire
pipewire-pulse
wireplumber

# Open graphics drivers
mesa-vulkan-drivers
libgl1-mesa-dri
mesa-utils
vulkan-tools

# Firmware (Wi-Fi, AMD/Intel graphics)
firmware-linux
firmware-iwlwifi
firmware-realtek
firmware-amd-graphics

# Tools
sudo
curl
ca-certificates
flatpak
mokutil
zram-tools
apparmor

# Secure Boot (needed for Fortnite)
shim-signed
grub-efi-amd64-signed
__PACKAGES__

# ---------------------------------------------------------------------------
# Installer preseed: keep contrib / non-free on the installed system
cat > config/includes.installer/preseed.cfg <<'__PRESEED__'
d-i apt-setup/contrib boolean true
d-i apt-setup/non-free boolean true
d-i apt-setup/non-free-firmware boolean true
__PRESEED__

# ---------------------------------------------------------------------------
# Kernel / sysctl settings
cat > config/includes.chroot/etc/sysctl.d/99-gameos.conf <<'__SYSCTL__'
# GameOS tuning
# Many modern games (and Proton) need a very high memory-map limit.
vm.max_map_count = 2147483642
# With zram swap, a high swappiness is the recommended setting.
vm.swappiness = 100
vm.page-cluster = 0
# Avoids slowdowns in some Windows games under Proton (same as SteamOS).
kernel.split_lock_mitigate = 0
__SYSCTL__

cat > config/includes.chroot/etc/sysctl.d/98-gameos-eac.conf <<'__SYSCTL_EAC__'
# GameOS: kexec must be disabled for Fortnite (Easy Anti-Cheat Linux v2)
kernel.kexec_load_disabled = 1
__SYSCTL_EAC__

cat > config/includes.chroot/etc/default/grub.d/99-gameos.cfg <<'__GRUB__'
# GameOS: kernel settings for Fortnite (Easy Anti-Cheat Linux v2)
GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT lockdown=integrity lsm=landlock,lockdown,yama,integrity,apparmor,bpf intel_iommu=on iommu.passthrough=0"
__GRUB__

# ---------------------------------------------------------------------------
# Helper commands
cat > config/includes.chroot/usr/local/bin/gameos-check <<'__CHECK__'
#!/usr/bin/env bash
# Quick health check for the gaming stack.
echo "== GPU / OpenGL =="
glxinfo -B 2>/dev/null | grep -E 'OpenGL (renderer|version)' || echo "glxinfo not available"
echo
echo "== Vulkan =="
vulkaninfo --summary 2>/dev/null | grep -E 'deviceName|apiVersion' | head -n 6 || echo "vulkaninfo not available"
echo
echo "== GameMode =="
gamemoded -t 2>&1 | tail -n 3 || echo "gamemoded not available"
echo
echo "== Memory / zram =="
free -h | head -n 2
swapon --show 2>/dev/null || true
echo
echo "== Kernel settings =="
sysctl vm.max_map_count vm.swappiness
__CHECK__

cat > config/includes.chroot/usr/local/bin/gameos-fortnite-check <<'__FCHECK__'
#!/usr/bin/env bash
# Checks the requirements of Epic's Easy Anti-Cheat Linux v2 (needed for Fortnite).
# Run after a reboot. Run as root (sudo) to also list the enrolled Secure Boot keys.
ok()   { printf '  [ OK ] %s\n' "$*"; }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=1; }
info() { printf '  [info] %s\n' "$*"; }
FAIL=0

echo "== Fortnite / EAC v2 requirements =="

if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'; then
  ok "Secure Boot is enabled"
else
  bad "Secure Boot is not enabled (turn it on in the BIOS/UEFI)"
fi

if [ -e /dev/tpmrm0 ] && [ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)" = "2" ]; then
  ok "TPM 2.0 present"
else
  bad "TPM 2.0 not found (enable fTPM / PTT in the BIOS/UEFI)"
fi

if grep -Eq '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown 2>/dev/null; then
  ok "Kernel lockdown: $(cat /sys/kernel/security/lockdown)"
else
  bad "Kernel lockdown is not in integrity mode: $(cat /sys/kernel/security/lockdown 2>/dev/null || echo unknown)"
fi

if [ "$(sysctl -n kernel.kexec_load_disabled 2>/dev/null)" = "1" ]; then
  ok "kexec is disabled"
else
  bad "kexec is not disabled"
fi

if grep -qw bpf /sys/kernel/security/lsm 2>/dev/null; then
  ok "BPF LSM is active"
else
  bad "BPF LSM is not active (LSM list: $(cat /sys/kernel/security/lsm 2>/dev/null || echo unknown))"
fi

if [ -n "$(ls -A /sys/class/iommu 2>/dev/null)" ]; then
  if grep -Eq 'iommu=pt|iommu.passthrough=1' /proc/cmdline; then
    bad "IOMMU is on but in passthrough mode"
  else
    ok "IOMMU is enabled (no passthrough on the command line)"
  fi
else
  bad "IOMMU is not enabled (turn on VT-d / AMD-Vi in the BIOS/UEFI)"
fi

if grep -q '^nvidia ' /proc/modules 2>/dev/null; then
  signer="$(modinfo -F signer nvidia 2>/dev/null)"
  if echo "$signer" | grep -Eqi 'debian|canonical'; then
    ok "NVIDIA module signed by: $signer"
  else
    bad "NVIDIA module signer is '${signer:-none}' (EAC needs a module signed by a recognized vendor; Debian's NVIDIA driver is built locally with DKMS and will fail)"
  fi
else
  info "No NVIDIA module loaded (fine for AMD/Intel graphics)"
fi

if command -v mokutil >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
  if mokutil --list-enrolled 2>/dev/null | grep -Eqi 'Module Signature key|DKMS'; then
    bad "A self-made Secure Boot key is enrolled (DKMS). EAC rejects self-enrolled keys."
  else
    ok "No self-made Secure Boot key found"
  fi
else
  info "Run with sudo to also check the enrolled Secure Boot keys"
fi

echo
if [ "$FAIL" -eq 0 ]; then
  echo "All checks passed. Open the Epic Games Launcher and install Fortnite."
else
  echo "Some checks failed. Fix them, reboot, and run this again."
fi
exit "$FAIL"
__FCHECK__

cat > config/includes.chroot/usr/local/bin/gameos-extras <<'__EXTRAS__'
#!/usr/bin/env bash
# Installs GeForce NOW (cloud gaming: Call of Duty, Fortnite) and Prism Launcher (Minecraft)
# from Flatpak. Needs an internet connection. Run: sudo gameos-extras
set -u
[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo gameos-extras"; exit 1; }
flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak remote-add --if-not-exists --system GeForceNOW https://international.download.nvidia.com/GFNLinux/flatpak/geforcenow.flatpakrepo
flatpak install --system -y --noninteractive GeForceNOW com.nvidia.geforcenow || echo "GeForce NOW install failed"
flatpak install --system -y --noninteractive flathub org.prismlauncher.PrismLauncher || echo "Prism Launcher install failed"
__EXTRAS__

# ---------------------------------------------------------------------------
# Build hook: runs inside the live system while the ISO is being built
cat > config/hooks/live/0100-gameos.hook.chroot <<'__HOOK__'
#!/bin/bash
# GameOS: gaming stack, installed one package at a time so one failure does not stop the build.
set -u
export DEBIAN_FRONTEND=noninteractive
APT="apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"

try_install() {
  local p
  for p in "$@"; do
    $APT install "$p" || echo "[gameos] COULD NOT INSTALL: $p"
  done
}

chmod 755 /usr/local/bin/gameos-check /usr/local/bin/gameos-fortnite-check /usr/local/bin/gameos-extras

dpkg --add-architecture i386
apt-get update

# Accept the Steam license non-interactively.
echo "steam steam/question select I AGREE" | debconf-set-selections
echo "steam steam/license note ''" | debconf-set-selections

try_install steam-installer steam-devices gamemode mangohud gamescope \
  mesa-vulkan-drivers:i386 libgl1-mesa-dri:i386 libglx-mesa0:i386 libvulkan1:i386

# Epic Games Launcher (Linux Preview). Fortnite itself is installed from inside the launcher.
EPIC_URL="https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncher-x86_64.deb"
if curl -fL --retry 3 -o /tmp/epic.deb "$EPIC_URL" && dpkg-deb --info /tmp/epic.deb >/dev/null 2>&1; then
  $APT install /tmp/epic.deb || echo "[gameos] COULD NOT INSTALL: Epic Games Launcher"
else
  echo "[gameos] COULD NOT DOWNLOAD: Epic Games Launcher"
fi
rm -f /tmp/epic.deb

# GeForce NOW + Prism Launcher. If this fails inside the build, run "sudo gameos-extras" after installing.
/usr/local/bin/gameos-extras || echo "[gameos] Flatpak apps skipped; run: sudo gameos-extras"

# zram: compressed swap in RAM
if [ -f /etc/default/zramswap ]; then
  sed -i -e 's/^#\?ALGO=.*/ALGO=zstd/' -e 's/^#\?PERCENT=.*/PERCENT=25/' /etc/default/zramswap
fi
systemctl enable zramswap.service 2>/dev/null || true

echo "GameOS 0.2 (Debian 13)" > /etc/gameos-release
apt-get clean
exit 0
__HOOK__

chmod +x auto/config config/hooks/live/*.hook.chroot config/includes.chroot/usr/local/bin/*

if [ "$GENERATE_ONLY" = "1" ]; then
  log "GENERATE_ONLY=1: configuration written, not building."
  exit 0
fi

# ---------------------------------------------------------------------------
log "Configuring live-build"
lb config

log "Building the ISO (this takes a while)"
lb build 2>&1 | tee "$BUILD_DIR/build.log"

ISO="$(ls -1 "$BUILD_DIR"/*.iso 2>/dev/null | head -n 1 || true)"
[ -n "$ISO" ] || die "The build finished but no .iso file was found. See build.log."
cp -f "$ISO" "$SRC_DIR/"

# Diagnostic: list Windows files inside the ISO (there should be none). Output appears in the run log.
log "Windows files inside the ISO (expected: none)"
xorriso -indev "$ISO" -find / -name '*.exe' 2>&1 | grep -v '^xorriso' | head -n 20 || true
xorriso -indev "$ISO" -find / -name 'autorun.inf' 2>&1 | grep -v '^xorriso' | head -n 20 || true

log "Done: $SRC_DIR/$(basename "$ISO")"
ls -lh "$SRC_DIR/$(basename "$ISO")"
