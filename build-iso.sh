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
    syslinux syslinux-common isolinux grub-pc-bin grub-efi-amd64-bin cpio curl ca-certificates \
    python3-pil fonts-dejavu-core librsvg2-bin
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
    --bootappend-live "boot=live components quiet splash hostname=gameos" \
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
GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT splash lockdown=integrity lsm=landlock,lockdown,yama,integrity,apparmor,bpf intel_iommu=on iommu.passthrough=0"

# GameOS: boot menu name and theme
GRUB_DISTRIBUTOR="GameOS"
GRUB_THEME="/usr/share/grub/themes/gameos/theme.txt"
GRUB_GFXMODE=auto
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

chmod 755 /usr/local/bin/gameos-check /usr/local/bin/gameos-fortnite-check /usr/local/bin/gameos-extras /usr/local/bin/gameos-firstrun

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

# GameOS look: themes, fonts, boot splash and branding
try_install arc-theme papirus-icon-theme fonts-inter fonts-jetbrains-mono breeze-cursor-theme plymouth
if command -v plymouth-set-default-theme >/dev/null 2>&1; then
  plymouth-set-default-theme -R gameos || echo "[gameos] could not set the Plymouth theme"
fi
OSR="$(readlink -f /etc/os-release)"
if [ -f "$OSR" ]; then
  sed -i -e 's/^NAME=.*/NAME="GameOS"/' -e 's/^PRETTY_NAME=.*/PRETTY_NAME="GameOS 0.3"/' "$OSR"
fi
echo 'GameOS \n \l' > /etc/issue
echo 'GameOS' > /etc/issue.net

# zram: compressed swap in RAM
if [ -f /etc/default/zramswap ]; then
  sed -i -e 's/^#\?ALGO=.*/ALGO=zstd/' -e 's/^#\?PERCENT=.*/PERCENT=25/' /etc/default/zramswap
fi
systemctl enable zramswap.service 2>/dev/null || true

echo "GameOS 0.3 (based on Debian 13)" > /etc/gameos-release
apt-get clean
exit 0
__HOOK__

# ---------------------------------------------------------------------------
# GameOS look: artwork, dark theme, boot splash, GRUB theme, login screen
log "Generating the GameOS artwork"
cat > "$BUILD_DIR/make-branding.py" <<'__BRANDING_PY__'
#!/usr/bin/env python3
"""GameOS artwork generator (runs at build time, needs python3-pil and fonts-dejavu-core).

  make-branding.py OUTDIR                 write wallpaper, login, logo and grub background into OUTDIR
  make-branding.py --splash FILE...       overwrite existing boot-menu splash images (.png/.svg) in place
"""
import base64
import io
import os
import random
import re
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

BG_TOP = (6, 8, 18)
BG_BOT = (14, 18, 42)
CYAN = (0, 229, 255)
VIOLET = (138, 92, 255)
WHITE = (232, 236, 255)

FONTS = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
]


def font(size):
    for path in FONTS:
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def vgradient(w, h, top, bot):
    img = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(1, h - 1)
        d.line([(0, y), (w, y)], fill=tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)))
    return img


def blur(layer, radius):
    return layer.filter(ImageFilter.GaussianBlur(radius=max(1, radius)))


def make_wordmark(height):
    """'GAME' in white + 'OS' in cyan, wide letter spacing, soft glow. Returns an RGBA image."""
    f = font(height)
    tracking = int(height * 0.16)
    parts = [("GAME", WHITE), ("OS", CYAN)]
    probe = ImageDraw.Draw(Image.new("RGBA", (10, 10)))
    glyphs = []
    total = 0
    for text, color in parts:
        for ch in text:
            w = probe.textlength(ch, font=f)
            glyphs.append((ch, color, total))
            total += w + tracking
    total -= tracking
    pad = int(height * 0.9)
    size = (int(total) + pad * 2, int(height * 1.4) + pad * 2)
    text_layer = Image.new("RGBA", size, (0, 0, 0, 0))
    mask = Image.new("L", size, 0)
    d = ImageDraw.Draw(text_layer)
    md = ImageDraw.Draw(mask)
    for ch, color, x in glyphs:
        d.text((pad + x, pad), ch, font=f, fill=color + (255,))
        md.text((pad + x, pad), ch, font=f, fill=255)

    def halo(radius, color, strength):
        # blur only the alpha mask, then colour it (blurring RGBA directly gives a grey halo)
        alpha = blur(mask, radius).point(lambda v: int(min(255, v * strength)))
        layer = Image.new("RGBA", size, color + (0,))
        layer.putalpha(alpha)
        return layer

    out = Image.new("RGBA", size, (0, 0, 0, 0))
    out = Image.alpha_composite(out, halo(height * 0.22, VIOLET, 1.6))
    out = Image.alpha_composite(out, halo(height * 0.07, CYAN, 1.3))
    out = Image.alpha_composite(out, text_layer)
    return out.crop(out.getbbox() or (0, 0, size[0], size[1]))


def scene(w, h, mark=True, mark_y=0.30, mark_w=0.34, dim=1.0):
    """Dark neon gaming background: horizon glow, perspective grid, stars, optional wordmark."""
    base = vgradient(w, h, BG_TOP, BG_BOT).convert("RGBA")
    horizon = int(h * 0.62)
    unit = max(1, int(h / 720))

    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse([w * 0.12, horizon - h * 0.20, w * 0.88, horizon + h * 0.20], fill=VIOLET + (150,))
    gd.ellipse([w * 0.30, horizon - h * 0.10, w * 0.70, horizon + h * 0.10], fill=CYAN + (120,))
    base = Image.alpha_composite(base, blur(glow, w * 0.04))

    # stars above the horizon
    rnd = random.Random(7)
    stars = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    sd = ImageDraw.Draw(stars)
    for _ in range(int(w * h / 14000)):
        x, y = rnd.randrange(w), rnd.randrange(int(horizon * 0.95))
        a = rnd.randrange(60, 200)
        r = rnd.choice([0, 0, 1])
        sd.ellipse([x - r, y - r, x + r, y + r], fill=(200, 215, 255, a))
    base = Image.alpha_composite(base, stars)

    # darker floor under the horizon
    floor = Image.new("RGBA", (w, h - horizon), (4, 5, 12, 225))
    base.alpha_composite(floor, (0, horizon))

    # perspective grid
    grid = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(grid)
    rows = 16
    for k in range(1, rows + 1):
        y = horizon + (h - horizon) * (k / rows) ** 2.1
        d.line([(0, y), (w, y)], fill=VIOLET + (170,), width=unit)
    cols = 26
    for i in range(-cols, cols + 1):
        xb = w / 2 + i * (w / (cols * 1.05))
        d.line([(w / 2, horizon), (xb, h)], fill=VIOLET + (150,), width=unit)
    base = Image.alpha_composite(base, blur(grid, unit * 4))
    base = Image.alpha_composite(base, grid)

    # bright horizon line
    hl = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(hl).line([(0, horizon), (w, horizon)], fill=CYAN + (255,), width=unit * 2)
    base = Image.alpha_composite(base, blur(hl, unit * 6))
    base = Image.alpha_composite(base, hl)

    # vignette
    vig = Image.new("RGBA", (w, h), (0, 0, 0, 170))
    ImageDraw.Draw(vig).ellipse([-w * 0.1, -h * 0.15, w * 1.1, h * 1.15], fill=(0, 0, 0, 0))
    base = Image.alpha_composite(base, blur(vig, w * 0.06))

    if mark:
        wm = make_wordmark(int(h * 0.12))
        scale = (w * mark_w) / wm.width
        wm = wm.resize((int(wm.width * scale), int(wm.height * scale)), Image.LANCZOS)
        base.alpha_composite(wm, ((w - wm.width) // 2, int(h * mark_y) - wm.height // 2))

    if dim < 1.0:
        shade = Image.new("RGBA", (w, h), (0, 0, 0, int(255 * (1 - dim))))
        base = Image.alpha_composite(base, shade)
    return base.convert("RGB")


def write_png(img, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path, optimize=True)


def png_bytes(img):
    buf = io.BytesIO()
    img.save(buf, "PNG", optimize=True)
    return buf.getvalue()


def make_all(outdir):
    write_png(scene(2560, 1440, mark_y=0.33, mark_w=0.30), os.path.join(outdir, "wallpaper.png"))
    write_png(scene(1920, 1080, mark_y=0.33, mark_w=0.30, dim=0.75), os.path.join(outdir, "login.png"))
    write_png(scene(1920, 1080, mark_y=0.20, mark_w=0.30), os.path.join(outdir, "grub-bg.png"))
    logo = make_wordmark(150)
    write_png(logo, os.path.join(outdir, "logo.png"))


def replace_splash(paths):
    for path in paths:
        low = path.lower()
        try:
            if low.endswith(".png"):
                w, h = Image.open(path).size
                scene(w, h, mark_y=0.18, mark_w=0.34).save(path, optimize=True)
            elif low.endswith(".svg"):
                text = open(path, encoding="utf-8", errors="ignore").read()
                mw = re.search(r'<svg[^>]*\swidth="([\d.]+)', text)
                mh = re.search(r'<svg[^>]*\sheight="([\d.]+)', text)
                w = int(float(mw.group(1))) if mw else 640
                h = int(float(mh.group(1))) if mh else 480
                data = base64.b64encode(png_bytes(scene(w, h, mark_y=0.18, mark_w=0.34))).decode()
                svg = (
                    '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '
                    'width="%d" height="%d" viewBox="0 0 %d %d">'
                    '<image width="%d" height="%d" xlink:href="data:image/png;base64,%s"/></svg>'
                ) % (w, h, w, h, w, h, data)
                open(path, "w", encoding="utf-8").write(svg)
            print("splash replaced:", path)
        except Exception as exc:  # never break the build for artwork
            print("splash skipped:", path, exc)


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "--splash":
        replace_splash(sys.argv[2:])
    elif len(sys.argv) == 2:
        make_all(sys.argv[1])
    else:
        sys.exit(__doc__)
__BRANDING_PY__

ART="$BUILD_DIR/art"
mkdir -p "$ART"
python3 -I "$BUILD_DIR/make-branding.py" "$ART" || die "Could not generate the artwork (is python3-pil installed?)"

mkdir -p config/includes.chroot/usr/share/backgrounds/gameos \
  config/includes.chroot/usr/share/plymouth/themes/gameos \
  config/includes.chroot/usr/share/grub/themes/gameos \
  config/includes.chroot/etc/lightdm \
  config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml \
  config/includes.chroot/etc/skel/.config/xfce4/terminal \
  config/includes.chroot/etc/skel/.config/autostart
cp "$ART/wallpaper.png" "$ART/login.png" config/includes.chroot/usr/share/backgrounds/gameos/
cp "$ART/logo.png" config/includes.chroot/usr/share/plymouth/themes/gameos/logo.png
cp "$ART/grub-bg.png" config/includes.chroot/usr/share/grub/themes/gameos/background.png

# Boot splash (Plymouth): dark background with the logo in the middle
cat > config/includes.chroot/usr/share/plymouth/themes/gameos/gameos.plymouth <<'__PLY__'
[Plymouth Theme]
Name=GameOS
Description=GameOS boot splash
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/gameos
ScriptFile=/usr/share/plymouth/themes/gameos/gameos.script
__PLY__

cat > config/includes.chroot/usr/share/plymouth/themes/gameos/gameos.script <<'__PLYS__'
Window.SetBackgroundTopColor(0.027, 0.035, 0.071);
Window.SetBackgroundBottomColor(0.055, 0.071, 0.165);

logo.image = Image("logo.png");
logo.sprite = Sprite(logo.image);
logo.sprite.SetX(Window.GetX() + (Window.GetWidth() - logo.image.GetWidth()) / 2);
logo.sprite.SetY(Window.GetY() + (Window.GetHeight() - logo.image.GetHeight()) / 2);
__PLYS__

# GRUB theme (the boot menu of the installed system)
cat > config/includes.chroot/usr/share/grub/themes/gameos/theme.txt <<'__GRUBTHEME__'
desktop-image: "background.png"
desktop-color: "#0b0d17"
title-text: ""
terminal-font: "Unifont Regular 16"

+ boot_menu {
  left = 28%
  top = 42%
  width = 44%
  height = 40%
  item_font = "Unifont Regular 16"
  selected_item_font = "Unifont Regular 16"
  item_color = "#9aa3c7"
  selected_item_color = "#00e5ff"
  item_height = 34
  item_padding = 10
  item_spacing = 8
  scrollbar = false
}
__GRUBTHEME__

# Login screen
cat > config/includes.chroot/etc/lightdm/lightdm-gtk-greeter.conf <<'__GREETER__'
[greeter]
background=/usr/share/backgrounds/gameos/login.png
user-background=false
theme-name=Arc-Dark
icon-theme-name=Papirus-Dark
font-name=Inter 11
clock-format=%H:%M  %a %d %b
indicators=~host;~spacer;~clock;~spacer;~session;~a11y;~power
__GREETER__

# Desktop: dark theme, icons, fonts, cursor (applied to every new user through /etc/skel)
cat > config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml <<'__XSETTINGS__'
<?xml version="1.0" encoding="UTF-8"?>

<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="ThemeName" type="string" value="Arc-Dark"/>
    <property name="IconThemeName" type="string" value="Papirus-Dark"/>
    <property name="EnableEventSounds" type="bool" value="false"/>
  </property>
  <property name="Gtk" type="empty">
    <property name="FontName" type="string" value="Inter 10"/>
    <property name="MonospaceFontName" type="string" value="JetBrains Mono 10"/>
    <property name="CursorThemeName" type="string" value="Breeze_Snow"/>
    <property name="CursorThemeSize" type="int" value="24"/>
  </property>
  <property name="Xft" type="empty">
    <property name="Antialias" type="int" value="1"/>
    <property name="Hinting" type="int" value="1"/>
    <property name="HintStyle" type="string" value="hintslight"/>
    <property name="RGBA" type="string" value="rgb"/>
  </property>
</channel>
__XSETTINGS__

cat > config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml <<'__XFWM4__'
<?xml version="1.0" encoding="UTF-8"?>

<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="theme" type="string" value="Arc-Dark"/>
    <property name="title_alignment" type="string" value="center"/>
    <property name="use_compositing" type="bool" value="true"/>
  </property>
</channel>
__XFWM4__

cat > config/includes.chroot/etc/skel/.config/xfce4/terminal/terminalrc <<'__TERMRC__'
[Configuration]
FontUseSystem=FALSE
FontName=JetBrains Mono 11
ColorForeground=#d6dcf5
ColorBackground=#0b0d17
ColorCursor=#00e5ff
BackgroundMode=TERMINAL_BACKGROUND_TRANSPARENT
BackgroundDarkness=0.920000
MiscMenubarDefault=FALSE
ScrollingBar=TERMINAL_SCROLLBAR_NONE
__TERMRC__

# Wallpaper: set once at the first login (monitor names are only known then)
cat > config/includes.chroot/etc/skel/.config/autostart/gameos-firstrun.desktop <<'__AUTOSTART__'
[Desktop Entry]
Type=Application
Name=GameOS first run
Exec=/usr/local/bin/gameos-firstrun
OnlyShowIn=XFCE;
NoDisplay=true
__AUTOSTART__

cat > config/includes.chroot/usr/local/bin/gameos-firstrun <<'__FIRSTRUN__'
#!/bin/bash
# GameOS: set the wallpaper on every monitor, once per user.
FLAG="$HOME/.config/gameos-firstrun-done"
[ -e "$FLAG" ] && exit 0
WALL=/usr/share/backgrounds/gameos/wallpaper.png
[ -f "$WALL" ] || exit 0
sleep 4
for m in $(xrandr --listmonitors 2>/dev/null | awk 'NR>1 {print $NF}'); do
  for ws in 0 1 2 3; do
    P="/backdrop/screen0/monitor${m}/workspace${ws}"
    xfconf-query -c xfce4-desktop -p "$P/last-image" -n -t string -s "$WALL"
    xfconf-query -c xfce4-desktop -p "$P/image-style" -n -t int -s 5
  done
done
xfdesktop --reload >/dev/null 2>&1 || true
mkdir -p "$(dirname "$FLAG")"
touch "$FLAG"
__FIRSTRUN__

chmod +x auto/config config/hooks/live/*.hook.chroot config/includes.chroot/usr/local/bin/*

if [ "$GENERATE_ONLY" = "1" ]; then
  log "GENERATE_ONLY=1: configuration written, not building."
  exit 0
fi

# ---------------------------------------------------------------------------
log "Configuring live-build"
lb config

log "Branding the live boot menu"
BL_SRC=/usr/share/live/build/bootloaders
if [ -d "$BL_SRC" ]; then
  cp -a "$BL_SRC" config/bootloaders
  # human-visible text only
  find config/bootloaders -type f \( -name '*.cfg' -o -name '*.in' -o -name '*.txt' -o -name '*.tmpl' \) \
    -exec sed -i -e 's/Debian GNU\/Linux/GameOS/g' -e 's/Debian/GameOS/g' {} + || true
  SPLASHES="$(find config/bootloaders -type f \( -name 'splash.png' -o -name 'splash.svg' \) || true)"
  if [ -n "$SPLASHES" ]; then
    # shellcheck disable=SC2086
    python3 -I "$BUILD_DIR/make-branding.py" --splash $SPLASHES || true
  fi
else
  warn "live-build bootloader templates not found; the live boot menu keeps the default look"
fi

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
