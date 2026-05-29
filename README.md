# sash-pi

Minimal Raspberry Pi 4 Model B image builder.

The image is intended for one job: boot a Raspberry Pi 4 Model B into a
terminal-only Debian system with SSH. There is no GUI. The build uses Docker,
debootstrap, Raspberry Pi kernel/firmware packages, and PiShrink.

## Supported Models

Supported:

```text
Raspberry Pi 4 Model B
```

Not supported by default:

```text
Raspberry Pi 5
Raspberry Pi 3 and older
Raspberry Pi Zero / Zero 2
32-bit Raspberry Pi OS style boots
```

Not validated:

```text
Raspberry Pi 400
Raspberry Pi Compute Module 4
```

This project is intentionally tuned for Raspberry Pi 4 Model B with a 64-bit
kernel. Cleanup removes non-Pi4 kernel module trees, so supporting another
board should be treated as a deliberate port.

## Requirements

Build from a Linux host with Docker available. The build container runs with
`--privileged` because it creates loop devices, partitions, filesystems, and
mounts the image.

On macOS, Docker Desktop usually cannot provide the required Linux loop device
behavior reliably. Use a Linux machine or VM if the image build fails around
`losetup`, `kpartx`, `mkfs`, or `mount`.

## Build

Review and customize `src/consts.sh`, then run:

```bash
./run.sh
```

The final image is written to:

```text
build/sash-pi-minimal.img
```

The complete build log is written to:

```text
build/build.log
```

Each build removes the previous image and build log before starting. PiShrink
always runs after the image is created. The build uses PiShrink with `-s`, so
it shrinks the image without adding first-boot auto-expand logic.

## Login

Default SSH/user settings are controlled by:

```text
src/consts.sh
src/configs/password
src/configs/sshd.conf
```

By default:

```text
user: sash
password: value in src/configs/password
```

Root SSH login is disabled. Use the normal user over SSH, then switch to root
locally if needed.

## Customization

Most build-time settings are in:

```text
src/consts.sh
```

Common options:

```bash
IMAGE_NAME=${IMAGE_NAME:-build/sash-pi-minimal.img}
BUILD_LOG=${BUILD_LOG:-build/build.log}
IMG_SIZE=${IMG_SIZE:-500}
BOOT_SIZE_MIB=${BOOT_SIZE_MIB:-64}
IMAGE_USER=${IMAGE_USER:-sash}
WIFI_SSID=
WIFI_PASSPHRASE=
```

`IMG_SIZE` is the raw image size before PiShrink. The final image can only
shrink down to the actual filesystem contents plus filesystem overhead. If the
image build fails due to lack of space, increase `IMG_SIZE`.

`BOOT_SIZE_MIB` controls the FAT boot partition size. Keep it large enough for
the Raspberry Pi firmware, kernel, overlays, and boot files.

## Wi-Fi

Wi-Fi is optional.

To build without Wi-Fi packages or firmware, leave these blank in
`src/consts.sh`:

```bash
WIFI_SSID=
WIFI_PASSPHRASE=
```

To preconfigure Wi-Fi, set both values before building:

```bash
WIFI_SSID="your-network"
WIFI_PASSPHRASE="your-password"
```

When both values are present, the build adds:

```text
wpasupplicant
firmware-brcm80211
```

and appends `wlan0` config from:

```text
src/configs/interfaces-wlan0
```

## Config Files

Static system configuration lives in:

```text
src/configs/
```

Important files:

```text
cmdline.txt             kernel command line
config.txt              Raspberry Pi boot config
fstab                   filesystem mounts
hostname                target hostname
hosts                   target hosts file
interfaces              base ifupdown network config
interfaces-wlan0        optional Wi-Fi interface config
locale                  copied to /etc/default/locale
password                root and user password source
rc.local.bak            compatibility file for Raspberry Pi tooling
sshd.conf               SSH hardening/drop-in config
wpa_supplicant.conf     base Wi-Fi supplicant config
```

Boot choices currently made by the default configs:

- Ethernet is hotplugged so boot does not wait on an unplugged link.
- Wi-Fi is included only when `WIFI_SSID` and `WIFI_PASSPHRASE` are set.
- `/boot` is not mounted during boot. Run `mount /boot` manually if needed.
- Serial console is disabled. HDMI tty and SSH remain enabled.

## Package Lists

Runtime packages are defined in `src/consts.sh`.

Base image packages:

```text
systemd-sysv ifupdown isc-dhcp-client openssh-server parted vim-tiny
```

Raspberry Pi boot packages:

```text
raspberrypi-bootloader raspberrypi-kernel raspi-config
```

Wi-Fi packages are added only when Wi-Fi credentials are set.

## Cleanup Behavior

The cleanup step keeps apt/dpkg usable and preserves Raspberry Pi bootloader
and `/boot` payloads.

It removes rootfs-only weight such as:

```text
build-only qemu binary
documentation, man pages, info pages
locales and bash completion
apt package lists and package archives
debconf, man, fontconfig, log, tmp, and shell-history caches
Python __pycache__, .pyc, and .pyo files
static libraries and libtool .la files
non-Pi4 kernel module trees such as bcm2712, v7, and v6
```

Do not delete bootloader files or `/boot` payloads as part of normal cleanup.

## Flashing

Write the generated image to an SD card with your preferred tool. Example on
Linux:

```bash
sudo dd if=build/sash-pi-minimal.img of=/dev/sdX bs=4M status=progress conv=fsync
```

Replace `/dev/sdX` with the correct SD card device. Be careful: `dd` will
overwrite the target device.

## First Boot

Attach HDMI/keyboard or use SSH once networking is up.

If using Ethernet, connect the cable before boot or after boot. The image does
not block boot waiting for Ethernet.

To find the IP address from another machine, use your router DHCP leases, mDNS
if you add it later, or scan your LAN.

## Boot Time Debugging

After boot, run:

```bash
systemd-analyze
systemd-analyze blame
systemd-analyze critical-chain
```

These commands show total boot time and the slowest services.

## Build Stats

At the end of every build, `src/build.sh` prints a summary to the console and
to `build/build.log`:

```text
Elapsed time
Rootfs size
Image size
Builder peak RSS, when available
```

## Troubleshooting

If the Pi drops to emergency mode, check `/etc/fstab` and missing block devices.
This image intentionally marks `/boot` as `noauto,nofail` to avoid blocking boot
on the boot partition.

If SSH is unreachable, check:

```text
network cable or Wi-Fi credentials
src/configs/interfaces
src/configs/interfaces-wlan0
src/configs/sshd.conf
```

If the image is too small to build, increase `IMG_SIZE` in `src/consts.sh`.

If the image is larger than expected, inspect `build/build.log` and compare the
rootfs and final image sizes printed in the build summary.
