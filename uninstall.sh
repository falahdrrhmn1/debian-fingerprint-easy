#!/bin/sh
# debian-fingerprint-easy uninstaller
#
#   ./uninstall.sh         remove Fingerprint Manager and the system tweaks
#   ./uninstall.sh --all   also remove the Tudor driver and restore Debian's libfprint
#
# Enrolled fingerprints (/var/lib/fprint) are kept.
set -eu
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
PROJECT=debian-fingerprint-easy
STATE=/var/lib/$PROJECT
ALL=0
[ "${1:-}" = --all ] && ALL=1

systemctl disable -q --now fpm-watchdog.service fpm-fprintd-warm.service 2>/dev/null || true
rm -f /etc/systemd/system/fpm-watchdog.service /etc/systemd/system/fpm-fprintd-warm.service \
      /etc/systemd/system/fprintd.service.d/fpm-no-timeout.conf \
      /usr/lib/systemd/system-sleep/fpm-resume \
      /usr/share/polkit-1/actions/io.github.debian-fingerprint-easy.policy \
      /usr/local/sbin/fpm-reset /usr/local/sbin/fpm-ensure /usr/local/sbin/fpm-watchdog /usr/local/sbin/fpm-repair \
      /usr/local/bin/fingerprint-manager \
      /usr/local/share/applications/fingerprint-manager.desktop \
      /usr/local/share/icons/hicolor/scalable/apps/fingerprint-manager.svg
rmdir /etc/systemd/system/fprintd.service.d 2>/dev/null || true

if dpkg-divert --list /usr/libexec/xfce4-screensaver-dialog | grep -q "$PROJECT\|\.real"; then
  rm -f /usr/libexec/xfce4-screensaver-dialog
  dpkg-divert --local --rename --remove /usr/libexec/xfce4-screensaver-dialog >/dev/null
fi
[ -f "$STATE/xfce4-screensaver.pam.orig" ] && cp "$STATE/xfce4-screensaver.pam.orig" /etc/pam.d/xfce4-screensaver

if [ "$ALL" = 1 ]; then
  systemctl disable -q --now tudor-host-launcher.service 2>/dev/null || true
  for list in "$STATE/synatudor-installed-files.txt" "$STATE/libfprint-installed-files.txt"; do
    [ -f "$list" ] || continue
    grep -v '^#' "$list" | while read -r f; do
      # never delete files that belong to a Debian package; those are restored below
      dpkg -S "$f" >/dev/null 2>&1 || rm -f "$f"
    done
  done
  apt-mark unhold libfprint-2-2 >/dev/null 2>&1 || true
  apt-get install -y --reinstall libfprint-2-2
  ldconfig
  udevadm control --reload || true
fi

systemctl daemon-reload
rm -rf /usr/local/lib/$PROJECT
[ "$ALL" = 1 ] && rm -rf "$STATE"
systemctl restart fprintd.service 2>/dev/null || true
echo "debian-fingerprint-easy removed.$( [ "$ALL" = 1 ] || echo ' (Tudor driver kept; use --all to remove it too.)')"
