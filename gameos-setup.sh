#!/usr/bin/env bash
#
# GameOS setup (lean edition) - turns Ubuntu / Xubuntu 24.04 into a light gaming system.
#
# Usage:
#   sudo bash gameos-setup.sh               # on an installed system
#   bash gameos-setup.sh --iso              # inside the Cubic chroot, when building an ISO
#
# Options:
#   --iso          ISO-build mode (run inside the Cubic chroot)
#   --full         also install Lutris, Wine, Heroic, ProtonUp-Qt and Discord (heavier)
#   --xfce         install the light XFCE desktop next to GNOME (installed Ubuntu only)
#   --no-fortnite  skip the Epic launcher and the Fortnite (EAC v2) boot settings
#   --no-flatpak   skip all Flatpak apps
#   -h, --help     show this help
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: gameos-setup.sh [--iso] [--full] [--xfce] [--no-fortnite] [--no-flatpak]

  --iso          ISO-build mode (run inside the Cubic chroot)
  --full         also install Lutris, Wine, Heroic, ProtonUp-Qt and Discord
  --xfce         install the light XFCE desktop next to GNOME (installed Ubuntu only)
  --no-fortnite  skip the Epic launcher and the Fortnite (EAC v2) boot settings
  --no-flatpak   skip all Flatpak apps
  -h, --help     show this help
EOF
}

ISO_MODE=0
FULL=0
XFCE=0
FORTNITE=1
USE_FLATPAK=1
for arg in "$@"; do
  case "$arg" in
    --iso)         ISO_MODE=1 ;;
    --full)        FULL=1 ;;
    --xfce)        XFCE=1 ;;
    --no-fortnite) FORTNITE=0 ;;
    --no-flatpak)  USE_FLATPAK=0 ;;
    -h|--help)     usage; exit 0 ;;
    *)             echo "Unknown option: $arg" >&2; usage >&2; exit 1 ;;
  esac
done

log()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[warn] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[error] %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run as root: sudo bash $0"

# shellcheck disable=SC1091
. /etc/os-release
if [ "${ID:-}" != "ubuntu" ] || [ "${VERSION_ID:-}" != "24.04" ]; then
  warn "This script is written for Ubuntu 24.04; found ${PRETTY_NAME:-unknown}. Continuing anyway."
fi
if [ "$XFCE" -eq 1 ] && [ "$ISO_MODE" -eq 1 ]; then
  warn "--xfce is ignored in ISO mode (changing the desktop can break the live installer). Start from the Xubuntu ISO instead."
  XFCE=0
fi

export DEBIAN_FRONTEND=noninteractive
APT="apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"

FAILED=()
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# Install packages one by one so a single missing package doesn't abort everything.
try_install() {
  local p
  for p in "$@"; do
    if ! $APT install "$p"; then
      warn "Could not install: $p"
      FAILED+=("$p")
    fi
  done
}

# ---------------------------------------------------------------------------
log "1/9  Enabling universe/multiverse and 32-bit support"
$APT install software-properties-common curl ca-certificates
add-apt-repository -y universe
add-apt-repository -y multiverse
dpkg --add-architecture i386
apt-get update

# ---------------------------------------------------------------------------
log "2/9  Updating the system"
$APT full-upgrade

# ---------------------------------------------------------------------------
log "3/9  Removing bloat to make the system lighter"
BLOAT=(
  libreoffice-common thunderbird transmission-gtk remmina simple-scan shotwell
  cheese rhythmbox gnome-mahjongg gnome-mines gnome-sudoku aisleriot
  popularity-contest ubuntu-report
)
PRESENT=()
for p in "${BLOAT[@]}"; do
  if dpkg -s "$p" >/dev/null 2>&1; then PRESENT+=("$p"); fi
done
if [ "${#PRESENT[@]}" -gt 0 ]; then
  # Safety check: never continue if the removal would also take out the desktop itself.
  if apt-get -s purge "${PRESENT[@]}" | grep -Eq '^Remv (ubuntu-desktop-minimal|xubuntu-desktop|ubuntu-session|gnome-shell|xfce4-session|gdm3|lightdm) '; then
    warn "Removing the bloat list would remove the desktop; skipping the cleanup."
  else
    $APT purge "${PRESENT[@]}" || warn "Bloat removal reported a problem; continuing"
  fi
else
  echo "Nothing from the bloat list is installed."
fi

# ---------------------------------------------------------------------------
log "4/9  Trimming background services and crash reporting"
for svc in avahi-daemon cups-browsed ModemManager whoopsie kerneloops; do
  systemctl disable "$svc" >/dev/null 2>&1 || true
  if [ "$ISO_MODE" -eq 0 ]; then
    systemctl stop "$svc" >/dev/null 2>&1 || true
  fi
done
if [ -f /etc/default/apport ]; then
  sed -i 's/^enabled=1/enabled=0/' /etc/default/apport
fi

# zram: compressed swap in RAM, helps a lot on machines with little memory.
try_install zram-tools
if [ -f /etc/default/zramswap ]; then
  sed -i -e 's/^#\?ALGO=.*/ALGO=zstd/' -e 's/^#\?PERCENT=.*/PERCENT=25/' /etc/default/zramswap
fi

if [ "$XFCE" -eq 1 ]; then
  echo "Installing the light XFCE desktop (pick 'Xfce Session' from the gear icon on the login screen)."
  try_install xfce4 xfce4-terminal
fi

# ---------------------------------------------------------------------------
log "5/9  Installing the gaming packages (lean set)"
# Accepting the Steam license non-interactively (the package asks during install).
printf '%s\n' \
  "steam steam/question select I AGREE" \
  "steam steam/license note ''" | debconf-set-selections

try_install \
  steam-installer steam-devices \
  gamemode mangohud gamescope \
  mesa-vulkan-drivers libvulkan1 vulkan-tools mesa-utils \
  mesa-vulkan-drivers:i386 libvulkan1:i386 libgl1-mesa-dri:i386 libglx-mesa0:i386 \
  mokutil flatpak

if [ "$FULL" -eq 1 ]; then
  echo "--full: adding Lutris, Wine and Winetricks."
  try_install lutris wine winetricks
fi

# ---------------------------------------------------------------------------
log "6/9  Flatpak apps"
install_flatpaks() {
  if ! command -v flatpak >/dev/null 2>&1; then
    warn "flatpak is not installed; skipping Flatpak apps"
    return 0
  fi
  if ! flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo; then
    warn "Could not add the Flathub repository; skipping Flatpak apps"
    return 0
  fi
  # Lean set: only the Minecraft launcher. --full adds the rest.
  local apps=(org.prismlauncher.PrismLauncher)
  if [ "$FULL" -eq 1 ]; then
    apps+=(com.heroicgameslauncher.hgl net.davidotek.pupgui2 com.discordapp.Discord)
  fi
  local app
  for app in "${apps[@]}"; do
    if ! flatpak install --system -y --noninteractive flathub "$app"; then
      warn "Flatpak install failed: $app"
      FAILED+=("$app")
    fi
  done

  # GeForce NOW (official NVIDIA Flatpak). This is the way to play Call of Duty,
  # because its anti-cheat (Ricochet) does not work on Linux. The game runs on NVIDIA's servers.
  if flatpak remote-add --if-not-exists --system GeForceNOW https://international.download.nvidia.com/GFNLinux/flatpak/geforcenow.flatpakrepo; then
    if ! flatpak install --system -y --noninteractive GeForceNOW com.nvidia.geforcenow; then
      warn "Flatpak install failed: GeForce NOW"
      FAILED+=("geforcenow")
    fi
  else
    warn "Could not add the NVIDIA GeForce NOW repository"
    FAILED+=("geforcenow")
  fi
}
if [ "$USE_FLATPAK" -eq 1 ]; then
  install_flatpaks
else
  echo "Skipped (--no-flatpak)."
fi

# ---------------------------------------------------------------------------
log "7/9  Graphics driver"
if [ "$ISO_MODE" -eq 1 ]; then
  echo "ISO mode: skipping GPU detection."
  echo "On the installed system, tick 'Install third-party software' in the Ubuntu installer to get NVIDIA drivers."
elif lspci 2>/dev/null | grep -qi 'nvidia'; then
  echo "NVIDIA GPU detected - installing the recommended proprietary driver."
  if command -v ubuntu-drivers >/dev/null 2>&1; then
    ubuntu-drivers install || warn "ubuntu-drivers failed; install the driver manually from 'Additional Drivers'"
  else
    warn "ubuntu-drivers not found; install the NVIDIA driver manually"
  fi
else
  echo "No NVIDIA GPU detected - AMD/Intel use the open Mesa drivers installed above."
fi

# ---------------------------------------------------------------------------
log "8/9  Fortnite: Epic Games Launcher + Easy Anti-Cheat v2 settings"
if [ "$FORTNITE" -eq 1 ]; then
  # Epic's native Linux launcher (Preview). Fortnite itself is installed from inside the launcher.
  EPIC_URL="https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncher-x86_64.deb"
  EPIC_DEB="$WORKDIR/EpicGamesLauncher.deb"
  if curl -fL --retry 3 -o "$EPIC_DEB" "$EPIC_URL" && dpkg-deb --info "$EPIC_DEB" >/dev/null 2>&1; then
    $APT install "$EPIC_DEB" || { warn "Epic launcher install failed"; FAILED+=("epic-games-launcher"); }
  else
    warn "Could not download the Epic launcher. Get the Linux .deb from Epic's website and install it with: sudo apt install ./EpicGamesLauncher-x86_64.deb"
    FAILED+=("epic-games-launcher")
  fi

  # Kernel settings that Epic's EAC Linux v2 asks for. Each line is described in README-AR.md.
  # Sources: press summaries of Epic's requirements (Secure Boot, TPM 2.0, lockdown=integrity,
  # kexec disabled, BPF LSM, IOMMU without passthrough). Check Epic's own guide at easy.ac too.
  mkdir -p /etc/default/grub.d
  cat > /etc/default/grub.d/99-gameos.cfg <<'EOF'
# GameOS: kernel settings for Fortnite (Easy Anti-Cheat Linux v2)
GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT lockdown=integrity lsm=landlock,lockdown,yama,integrity,apparmor,bpf intel_iommu=on iommu.passthrough=0"
EOF
  cat > /etc/sysctl.d/98-gameos-eac.conf <<'EOF'
# GameOS: kexec must be disabled for Fortnite (Easy Anti-Cheat Linux v2)
kernel.kexec_load_disabled = 1
EOF
  if [ "$ISO_MODE" -eq 0 ]; then
    update-grub || warn "update-grub failed; run it manually"
    sysctl --system >/dev/null || warn "sysctl reload reported a problem"
  fi
else
  echo "Skipped (--no-fortnite)."
fi

# ---------------------------------------------------------------------------
log "9/9  Performance tuning, helper commands and branding"
cat > /etc/sysctl.d/99-gameos.conf <<'EOF'
# GameOS tuning
# Many modern games (and Proton) need a very high memory-map limit.
vm.max_map_count = 2147483642
# With zram swap, a high swappiness is the recommended setting.
vm.swappiness = 100
vm.page-cluster = 0
# Avoids slowdowns in some Windows games under Proton (same as SteamOS).
kernel.split_lock_mitigate = 0
EOF
if [ "$ISO_MODE" -eq 0 ]; then
  sysctl --system >/dev/null || warn "sysctl reload reported a problem"
fi

cat > /usr/local/bin/gameos-check <<'EOF'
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
EOF
chmod 755 /usr/local/bin/gameos-check

cat > /usr/local/bin/gameos-fortnite-check <<'EOF'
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
  if echo "$signer" | grep -qi 'canonical'; then
    ok "NVIDIA module signed by: $signer"
  else
    bad "NVIDIA module signer is '${signer:-none}' (it must come from a recognized vendor such as Canonical)"
  fi
else
  info "No NVIDIA module loaded (fine for AMD/Intel graphics)"
fi

if command -v mokutil >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
  if mokutil --list-enrolled 2>/dev/null | grep -qi 'Module Signature key'; then
    bad "A self-made Secure Boot key is enrolled (DKMS). EAC rejects self-enrolled keys. Use Canonical's signed NVIDIA packages instead."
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
EOF
chmod 755 /usr/local/bin/gameos-fortnite-check

echo "GameOS 0.2 lean (based on ${PRETTY_NAME:-Ubuntu})" > /etc/gameos-release

apt-get -y autoremove
apt-get clean

# ---------------------------------------------------------------------------
log "Done."
if [ "${#FAILED[@]}" -gt 0 ]; then
  warn "These items failed and were skipped: ${FAILED[*]}"
fi
if [ "$ISO_MODE" -eq 0 ]; then
  echo "Reboot, then run:  gameos-check   and   sudo gameos-fortnite-check"
  echo "Call of Duty: open 'GeForce NOW' from the apps menu and sign in."
else
  echo "Exit the chroot terminal and continue in Cubic."
fi
