# debian-fingerprint-easy

One-command fingerprint login for Debian, with a friendly GUI.

It installs and tunes everything needed to unlock your lock screen, log in and
switch users with your finger, including the **Synaptics "Tudor" reader
`06cb:00be`** that stock Linux does not support, and adds **Fingerprint
Manager**, a small app to enroll, test, rename and delete fingerprints and to
repair the setup when something goes wrong.

```sh
git clone https://github.com/falahdrrhmn1/debian-fingerprint-easy.git
cd debian-fingerprint-easy
./install.sh
```

Then open **Fingerprint Manager** from your app menu and click **＋ Add finger**.

---

## What you get

**Fingerprint Manager** (GTK app)

- **Fingers tab**: enroll with live on-screen guidance ("lift your finger",
  "not centred", "too quick", plus a progress bar). Rename, re-enroll or delete
  each finger, and run a 5× match test that tells you whether the fingerprint
  is reliable.
- **System tab**: a health check of the whole stack (reader, driver,
  fprintd, lock screen, login screen, auto-recovery) with **Restart driver** and
  **Repair…** buttons.
- When the driver gets stuck, the app restarts it and retries for you.

**System tweaks**

| Problem | Fix |
|---|---|
| Unlock is slow: fprintd exits after 30 s idle and the reader has to re-initialise (~3.6 s on Tudor) | fprintd runs with `--no-timeout` and starts at boot. Time to "ready to scan" drops to **~40 ms** |
| The Tudor reader stops working after switching user, a lock-screen timeout or any cancelled scan | Patched synaTudor (see below) |
| The XFCE lock screen allows 1 try in 3 s | 3 tries, 15 s |
| The XFCE lock screen shows a busy/loading cursor the whole time it waits for a finger | Small `LD_PRELOAD` shim for the lock dialog only (installed via `dpkg-divert`, so it survives package upgrades) |
| The driver is stale after suspend | Resume hook restarts it |
| Anything else crashes the driver | Watchdog restarts it within ~1 s |
| An `apt upgrade` silently replaces libfprint-tod and breaks the reader | `libfprint-2-2` is put on hold |

## Supported systems

- **Debian 13 (trixie)**: tested (XFCE + xfce4-screensaver, GDM).
- Other Debian releases and derivatives (Ubuntu, Mint, …) should work. The
  installer builds the libfprint-tod release that matches your installed
  libfprint (for example `v1.94.5+tod1` on Debian 12).
- **Readers**:
  - Synaptics Tudor `06cb:00be` (found in several Lenovo laptops): full
    support via synaTudor.
  - Any reader already supported by libfprint
    ([list](https://fprint.freedesktop.org/supported-devices.html)): the app and
    the tweaks are installed, no driver build needed.

Check your reader with `lsusb | grep -i -E 'finger|06cb|synaptics|goodix|elan'`.

## Install options

```sh
./install.sh                     # full install (detects your reader)
./install.sh --integration-only  # only the tweaks + app (no driver build)
./install.sh --rebuild           # force rebuilding the Tudor driver stack
./install.sh --build-test DIR    # build the Tudor stack in DIR without installing
```

For the Tudor reader the installer:

1. installs build dependencies,
2. builds and installs **libfprint-tod** (matching your libfprint version) and
   puts `libfprint-2-2` on hold,
3. builds and installs **synaTudor** at a pinned commit with
   [`patches/synaTudor-fix-pipe-abort.patch`](patches/synaTudor-fix-pipe-abort.patch).
   The build downloads Synaptics' Windows driver from `download.lenovo.com`.

Builds run as your user; only the install steps run as root.

## The switch-user bug (and the fix)

synaTudor runs Synaptics' Windows driver in a sandbox and emulates the Windows
driver framework (WDF) on top of libusb. When a scan is cancelled (switching
user, a lock-screen timeout, closing the dialog), the Windows driver calls
`WdfUsbTargetPipeAbortSynchronously` to cancel the interrupt transfer that waits
for a finger. In synaTudor that function was an empty stub, so the transfer
stayed pending. The next time a finger touched the sensor, the USB transfer
failed (`LIBUSB_TRANSFER_ERROR`), the host process crashed (`Tudor host process
died! Exit Code 6`) and fingerprint login was dead until fprintd restarted.

The patch tracks in-flight transfers and implements the abort properly: it
cancels the pending transfers on that pipe and waits for them to finish. After
the fix, cancel-then-scan works every time and no restart is needed.

## Uninstall

```sh
./uninstall.sh        # remove the app and the tweaks (keeps the Tudor driver)
./uninstall.sh --all  # also remove the Tudor driver and restore Debian's libfprint
```

Enrolled fingerprints in `/var/lib/fprint` are kept.

## Troubleshooting

- **Something is not green in the System tab** → click **Repair…**.
- **Fingerprint stopped working** → System tab → **Restart driver**, or
  `sudo /usr/local/sbin/fpm-reset`.
- **Still broken** → shut down completely (not restart), wait 10 s, boot again.
- **Logs**: `journalctl -u fprintd -u tudor-host-launcher -t fpm-watchdog -b`
- **Fingerprint for `sudo` and password prompts**: `sudo pam-auth-update` and
  enable "Fingerprint authentication".

## Files installed

```
/usr/local/bin/fingerprint-manager                 the app
/usr/local/sbin/fpm-reset | fpm-ensure | fpm-watchdog | fpm-repair
/etc/systemd/system/fpm-watchdog.service
/etc/systemd/system/fpm-fprintd-warm.service
/etc/systemd/system/fprintd.service.d/fpm-no-timeout.conf
/usr/lib/systemd/system-sleep/fpm-resume
/usr/share/polkit-1/actions/io.github.debian-fingerprint-easy.policy
/usr/local/lib/debian-fingerprint-easy/            installer copy, cursor shim
/usr/libexec/xfce4-screensaver-dialog              wrapper (original diverted to .real)
```

## Credits

- [synaTudor](https://github.com/Popax21/synaTudor) by Popax21: the Tudor
  driver relinking project this builds on.
- [libfprint-tod](https://gitlab.freedesktop.org/3v1n0/libfprint) by 3v1n0, and
  [libfprint / fprintd](https://fprint.freedesktop.org/).

## License

LGPL-2.1, the same as synaTudor and libfprint. See [LICENSE](LICENSE).

**No warranty.** synaTudor runs a proprietary Windows driver. Use it at your own
risk, as stated by the synaTudor project.
