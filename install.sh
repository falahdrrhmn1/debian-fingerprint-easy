#!/bin/sh
# debian-fingerprint-easy installer
#
# Sets up fingerprint login on Debian (and derivatives) including the
# Synaptics "Tudor" reader 06cb:00be, and installs Fingerprint Manager.
#
#   ./install.sh                     full install (detects your reader)
#   ./install.sh --integration-only  only (re)apply tweaks + app, no driver build
#   ./install.sh --rebuild           force rebuilding the Tudor driver stack
#   ./install.sh --build-test DIR    build the Tudor stack in DIR without installing
#   ./install.sh --yes               do not ask for confirmation
set -eu

PROJECT=debian-fingerprint-easy
PAYLOAD=/usr/local/lib/$PROJECT
STATE=/var/lib/$PROJECT
SYNATUDOR_URL=https://github.com/Popax21/synaTudor.git
SYNATUDOR_COMMIT=31dfdb06107fd1c35c9f9ceae72617e98eccc43a
LIBFPRINT_TOD_URL=https://gitlab.freedesktop.org/3v1n0/libfprint.git
TUDOR_ID=06cb:00be

SRC=$(cd "$(dirname "$0")" && pwd)

# Everything except --build-test needs root; re-run through sudo with the same arguments.
case " $* " in
  *" --build-test "*|*" -h "*|*" --help "*) ;;
  *) [ "$(id -u)" = 0 ] || exec sudo "$0" "$@" ;;
esac

MODE=full
YES=0
REBUILD=0
BUILD_TEST_DIR=

while [ $# -gt 0 ]; do
  case "$1" in
    --integration-only) MODE=integration ;;
    --rebuild) REBUILD=1 ;;
    --build-test) MODE=build-test; BUILD_TEST_DIR=${2:?--build-test needs a directory}; shift ;;
    --yes|-y) YES=1 ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

# ---------------------------------------------------------------- helpers
c_ok() { printf '\033[1;32m✔\033[0m %s\n' "$*"; }
c_info() { printf '\033[1;34m→\033[0m %s\n' "$*"; }
c_warn() { printf '\033[1;33m!\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m✘ %s\033[0m\n' "$*" >&2; exit 1; }

confirm() {
  [ "$YES" = 1 ] && return 0
  printf '%s [Y/n] ' "$1"
  read -r ans </dev/tty || ans=n
  case "$ans" in ''|y|Y|yes) return 0 ;; *) return 1 ;; esac
}

# Run a command as the invoking (non-root) user, for downloads and builds.
BUILD_USER=${SUDO_USER:-}
as_user() {
  if [ -n "$BUILD_USER" ] && [ "$BUILD_USER" != root ]; then
    runuser -u "$BUILD_USER" -- "$@"
  else
    "$@"
  fi
}

has_tudor_reader() { lsusb 2>/dev/null | grep -qi "ID $TUDOR_ID"; }
tudor_installed() { [ -x /usr/sbin/tudor/tudor_host ] && [ -f /usr/sbin/tudor/libtudor.so ]; }
tudor_patched() { grep -aq 'Aborted %d pending transfer' /usr/sbin/tudor/libtudor.so 2>/dev/null; }
multiarch() { dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null || gcc -print-multiarch; }

apt_install() {
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
}

# ---------------------------------------------------------------- preflight
command -v apt-get >/dev/null || die "This installer needs a Debian-based system (apt-get)."
[ "$(uname -m)" = x86_64 ] || c_warn "The Tudor driver only works on x86_64; other readers may still work."

# ---------------------------------------------------------------- tudor build
build_tudor_stack() {
  dir=$1
  install_after=$2   # 1 = install, 0 = build only

  c_info "Installing build dependencies…"
  if [ "$(id -u)" = 0 ]; then
    apt-get update -qq
    apt_install build-essential git meson ninja-build pkg-config cmake wget innoextract \
      libglib2.0-dev libgusb-dev libgudev-1.0-dev libpixman-1-dev libcairo2-dev libssl-dev \
      libnss3-dev libudev-dev libusb-1.0-0-dev libjson-glib-dev libcap-dev libseccomp-dev \
      libdbus-1-dev libgtk-3-dev systemd-dev 2>/dev/null || \
    apt_install build-essential git meson ninja-build pkg-config cmake wget innoextract \
      libglib2.0-dev libgusb-dev libgudev-1.0-dev libpixman-1-dev libcairo2-dev libssl-dev \
      libnss3-dev libudev-dev libusb-1.0-0-dev libjson-glib-dev libcap-dev libseccomp-dev \
      libdbus-1-dev libgtk-3-dev
  fi

  # libfprint-tod must match the libfprint version fprintd was built against.
  ver=$(dpkg-query -W -f='${Version}' libfprint-2-2 2>/dev/null | sed 's/^[0-9]*://; s/-.*//; s/+.*//')
  [ -n "$ver" ] || die "libfprint-2-2 is not installed."
  tag="v${ver}+tod1"
  git ls-remote --exit-code --tags "$LIBFPRINT_TOD_URL" "refs/tags/$tag" >/dev/null 2>&1 \
    || die "No libfprint-tod release $tag found for your libfprint $ver."
  c_info "Building libfprint-tod $tag…"
  as_user mkdir -p "$dir"
  if [ "$install_after" = 1 ]; then
    # Anything installed as root must come from a fresh, private build directory.
    [ ! -e "$dir/libfprint" ] && [ ! -e "$dir/synaTudor" ] || die "Build directory $dir is not empty."
    [ "$(stat -c %u "$dir")" = "$(as_user id -u)" ] && [ "$(stat -c %a "$dir")" = 700 ] \
      || die "Build directory $dir has unsafe ownership/permissions."
  fi
  [ -d "$dir/libfprint" ] || as_user git -c advice.detachedHead=false clone -q --depth 1 --branch "$tag" "$LIBFPRINT_TOD_URL" "$dir/libfprint"
  ma=$(multiarch)
  if [ ! -f "$dir/libfprint/build/build.ninja" ]; then
    as_user meson setup "$dir/libfprint/build" "$dir/libfprint" --prefix=/usr --libdir="lib/$ma" \
      --buildtype=release -Dtod=true -Ddoc=false -Dgtk-examples=false -Dintrospection=false \
      -Dinstalled-tests=false >/dev/null
  fi
  as_user ninja -C "$dir/libfprint/build" >/dev/null
  c_ok "libfprint-tod built"

  if [ "$install_after" = 1 ]; then
    want=$(git ls-remote --tags "$LIBFPRINT_TOD_URL" "refs/tags/$tag^{}" | cut -f1)
    [ -n "$want" ] || want=$(git ls-remote --tags "$LIBFPRINT_TOD_URL" "refs/tags/$tag" | cut -f1)
    [ "$(as_user git -C "$dir/libfprint" rev-parse HEAD)" = "$want" ] \
      || die "libfprint-tod source does not match release $tag; refusing to install."
    meson install -C "$dir/libfprint/build" --no-rebuild >/dev/null
    mkdir -p "$STATE"
    cp "$dir/libfprint/build/meson-logs/install-log.txt" "$STATE/libfprint-installed-files.txt"
    apt-mark hold libfprint-2-2 >/dev/null
    ldconfig
    c_ok "libfprint-tod installed (libfprint-2-2 put on hold so apt will not overwrite it)"
  fi

  c_info "Building synaTudor (downloads the Synaptics driver from Lenovo)…"
  if [ ! -d "$dir/synaTudor" ]; then
    as_user git clone -q "$SYNATUDOR_URL" "$dir/synaTudor"
    as_user git -C "$dir/synaTudor" -c advice.detachedHead=false checkout -q "$SYNATUDOR_COMMIT"
    as_user git -C "$dir/synaTudor" apply "$SRC/patches/synaTudor-fix-pipe-abort.patch"
  fi
  if [ ! -f "$dir/synaTudor/build/build.ninja" ]; then
    # Normally libfprint-tod is installed by now. In --build-test mode without an
    # installed copy, fall back to its uninstalled .pc file.
    pcp=${PKG_CONFIG_PATH:-}
    pkg-config --exists libfprint-2-tod-1 || pcp="$dir/libfprint/build/meson-uninstalled${pcp:+:$pcp}"
    as_user env PKG_CONFIG_PATH="$pcp" \
      meson setup "$dir/synaTudor/build" "$dir/synaTudor" --buildtype=release >/dev/null
  fi
  as_user ninja -C "$dir/synaTudor/build" >/dev/null
  c_ok "synaTudor built (with the cancel/abort fix)"

  if [ "$install_after" = 1 ]; then
    [ "$(as_user git -C "$dir/synaTudor" rev-parse HEAD)" = "$SYNATUDOR_COMMIT" ] \
      || die "synaTudor source is not at the pinned commit; refusing to install."
    as_user git -C "$dir/synaTudor" diff | cmp -s - "$SRC/patches/synaTudor-fix-pipe-abort.patch" \
      || die "synaTudor source has unexpected changes; refusing to install."
    meson install -C "$dir/synaTudor/build" --no-rebuild >/dev/null
    cp "$dir/synaTudor/build/meson-logs/install-log.txt" "$STATE/synatudor-installed-files.txt"
    udevadm control --reload
    udevadm trigger --subsystem-match=usb --attr-match=idVendor=06cb || true
    systemctl daemon-reload
    systemctl restart tudor-host-launcher.service 2>/dev/null || true
    c_ok "Tudor driver installed"
  fi
}

if [ "$MODE" = build-test ]; then
  build_tudor_stack "$BUILD_TEST_DIR" 0
  c_ok "Build test finished in $BUILD_TEST_DIR (nothing installed)."
  exit 0
fi

# ---------------------------------------------------------------- full mode
if [ "$MODE" = full ]; then
  c_info "Installing fprintd and app dependencies…"
  apt-get update -qq
  apt_install fprintd libpam-fprintd usbutils policykit-1 python3-gi python3-dbus gir1.2-gtk-3.0 \
    gcc libgtk-3-dev 2>/dev/null || \
  apt_install fprintd libpam-fprintd usbutils polkitd pkexec python3-gi python3-dbus gir1.2-gtk-3.0 \
    gcc libgtk-3-dev

  if has_tudor_reader; then
    c_ok "Synaptics Tudor reader ($TUDOR_ID) detected"
    if tudor_installed && tudor_patched && [ "$REBUILD" = 0 ]; then
      c_ok "Tudor driver already installed and patched — skipping build (use --rebuild to force)"
    else
      echo
      echo "The Tudor reader needs the synaTudor driver, which runs Synaptics' Windows"
      echo "driver in a sandbox. This will build libfprint-tod and synaTudor from source"
      echo "(a few minutes) and download the driver from download.lenovo.com."
      confirm "Continue?" || die "Aborted."
      # Fresh private (0700) build directory owned by the invoking user, never a
      # predictable shared path: everything in it gets installed as root.
      if [ -n "$BUILD_USER" ] && [ "$BUILD_USER" != root ]; then
        cache=$(getent passwd "$BUILD_USER" | cut -d: -f6)/.cache
        as_user mkdir -p "$cache"
        builddir=$(as_user mktemp -d "$cache/$PROJECT-build.XXXXXX")
      else
        builddir=$(mktemp -d "/root/$PROJECT-build.XXXXXX")
      fi
      build_tudor_stack "$builddir" 1
      rm -rf "$builddir"
    fi
  else
    c_info "No Tudor reader found; using the readers supported by stock libfprint."
    if ! busctl call net.reactivated.Fprint /net/reactivated/Fprint/Manager \
         net.reactivated.Fprint.Manager GetDevices 2>/dev/null | grep -q '/Device/'; then
      c_warn "fprintd does not see any fingerprint reader. Your reader may be unsupported:"
      c_warn "check https://fprint.freedesktop.org/supported-devices.html"
      confirm "Install Fingerprint Manager and the tweaks anyway?" || exit 1
    fi
  fi
fi

# ---------------------------------------------------------------- integration
c_info "Installing system integration…"
install -d "$PAYLOAD" "$STATE"
# Keep a copy of the installer so Fingerprint Manager can run "Repair".
# "Repair" runs that very copy: nothing to copy then, and it must not delete itself.
if [ "$SRC" != "$PAYLOAD" ]; then
  for f in install.sh uninstall.sh; do install -m755 "$SRC/$f" "$PAYLOAD/$f"; done
  rm -rf "$PAYLOAD/system" "$PAYLOAD/app" "$PAYLOAD/shim" "$PAYLOAD/patches"
  cp -r "$SRC/system" "$SRC/app" "$SRC/shim" "$SRC/patches" "$PAYLOAD/"
fi

install -m755 "$SRC/system/fpm-reset" /usr/local/sbin/fpm-reset
install -m755 "$SRC/system/fpm-ensure" /usr/local/sbin/fpm-ensure
install -m755 "$SRC/system/fpm-watchdog" /usr/local/sbin/fpm-watchdog
install -m755 "$SRC/system/fpm-repair" /usr/local/sbin/fpm-repair
install -m644 "$SRC/system/fpm-watchdog.service" /etc/systemd/system/fpm-watchdog.service
install -m644 "$SRC/system/fpm-fprintd-warm.service" /etc/systemd/system/fpm-fprintd-warm.service
install -d /etc/systemd/system/fprintd.service.d
install -m644 "$SRC/system/fprintd-no-timeout.conf" /etc/systemd/system/fprintd.service.d/fpm-no-timeout.conf
install -d /usr/lib/systemd/system-sleep
install -m755 "$SRC/system/fpm-resume" /usr/lib/systemd/system-sleep/fpm-resume
install -d /usr/share/polkit-1/actions
install -m644 "$SRC/system/io.github.debian-fingerprint-easy.policy" /usr/share/polkit-1/actions/
systemctl daemon-reload
systemctl enable -q fpm-watchdog.service fpm-fprintd-warm.service
systemctl restart fpm-watchdog.service
c_ok "fprintd kept warm, auto-recovery watchdog and resume hook installed"

# XFCE lock screen: allow 3 tries / 15 s, and hide the busy cursor while waiting.
if [ -x /usr/libexec/xfce4-screensaver-dialog ] || [ -x /usr/libexec/xfce4-screensaver-dialog.real ]; then
  pam=/etc/pam.d/xfce4-screensaver
  if [ -f "$pam" ]; then
    [ -f "$STATE/xfce4-screensaver.pam.orig" ] || cp "$pam" "$STATE/xfce4-screensaver.pam.orig"
    if [ -x /usr/local/bin/fpunlock ]; then
      # fpunlock waits for a finger in parallel with the password. pam_fprintd would
      # claim the reader too and swallow the password typed meanwhile.
      sed -i '/pam_fprintd\.so/d' "$pam"
    elif grep -q pam_fprintd "$pam"; then
      sed -i 's/^\(auth[[:space:]]\+sufficient[[:space:]]\+pam_fprintd\.so\).*/\1 max-tries=3 timeout=15/' "$pam"
    else
      sed -i '1i auth\tsufficient\tpam_fprintd.so max-tries=3 timeout=15' "$pam"
    fi
    if [ -x /usr/local/bin/fpunlock ]; then
      c_ok "XFCE lock screen: fingerprint handled by fpunlock (password works at the same time)"
    else
      c_ok "XFCE lock screen: fingerprint enabled (3 tries, 15 s)"
    fi
  fi
  if command -v gcc >/dev/null && pkg-config --exists gdk-3.0; then
    # shellcheck disable=SC2046
    gcc -shared -fPIC -O2 -o "$PAYLOAD/libnobusycursor.so" "$SRC/shim/nobusycursor.c" \
      $(pkg-config --cflags gdk-3.0) -ldl
    if ! dpkg-divert --list /usr/libexec/xfce4-screensaver-dialog | grep -q .; then
      dpkg-divert --local --rename --add --divert /usr/libexec/xfce4-screensaver-dialog.real \
        /usr/libexec/xfce4-screensaver-dialog >/dev/null
    fi
    install -m755 "$SRC/shim/xfce4-screensaver-dialog.wrapper" /usr/libexec/xfce4-screensaver-dialog
    c_ok "XFCE lock screen: busy cursor fixed"
  else
    c_warn "gcc/libgtk-3-dev missing — skipped the lock-screen cursor fix"
  fi
fi

# GDM: fingerprint is on by default; just report if it was turned off.
if [ -f /etc/gdm3/greeter.dconf-defaults ] && \
   grep -q '^[[:space:]]*enable-fingerprint-authentication[[:space:]]*=[[:space:]]*false' /etc/gdm3/greeter.dconf-defaults; then
  c_warn "GDM login screen has fingerprint disabled in /etc/gdm3/greeter.dconf-defaults"
fi

# ---------------------------------------------------------------- app
install -m755 "$SRC/app/fingerprint-manager" /usr/local/bin/fingerprint-manager
install -Dm644 "$SRC/app/fingerprint-manager.desktop" /usr/local/share/applications/fingerprint-manager.desktop
install -Dm644 "$SRC/app/fingerprint-manager.svg" /usr/local/share/icons/hicolor/scalable/apps/fingerprint-manager.svg
gtk-update-icon-cache -q -t /usr/local/share/icons/hicolor 2>/dev/null || true
update-desktop-database -q /usr/local/share/applications 2>/dev/null || true
c_ok "Fingerprint Manager installed"

/usr/local/sbin/fpm-reset >/dev/null 2>&1 || true

echo
c_ok "All done. Open \"Fingerprint Manager\" from your app menu to enroll a finger."
