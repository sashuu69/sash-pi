#!/usr/bin/env bash

ARCH=${ARCH:-arm64}
ARCH_QEMU=${ARCH_QEMU:-aarch64}
RELEASE=${RELEASE:-bookworm}
IMAGE_NAME=${IMAGE_NAME:-build/sash-pi-minimal.img}
BUILD_LOG=${BUILD_LOG:-build/build.log}
MOUNT_DIR=${MOUNT_DIR:-/tmp/rpi-rootfs}
ROOTFS_DIR=${ROOTFS_DIR:-/tmp/rootfs}
IMG_SIZE=${IMG_SIZE:-300}  # Size in MB before shrinking
BOOT_SIZE_MIB=${BOOT_SIZE_MIB:-64}
IMAGE_USER=${IMAGE_USER:-sash}
WIFI_SSID=
WIFI_PASSPHRASE=

DEBIAN_MIRROR=https://deb.debian.org/debian
FIRMWARE_URL=https://raw.githubusercontent.com/raspberrypi/firmware/master/boot

CONFIG_DIR=${CONFIG_DIR:-./src/configs}
PACKAGES_DIR=${PACKAGES_DIR:-./src/packages}

REQUIRED_HOST_PACKAGES="qemu-user-static binfmt-support debootstrap dosfstools parted kpartx lsb-release ca-certificates e2fsprogs kpartx rsync curl gnupg"
REQUIRED_CONFIG_FILES="hostname hosts fstab interfaces config.txt cmdline.txt password sshd.conf wpa_supplicant.conf"
REQUIRED_PACKAGE_FILES="sash-pi-boot-banner/sash-pi-boot-banner sash-pi-boot-banner/sash-pi-boot-banner.service"
REQUIRED_IMAGE_PACKAGES="systemd-sysv ifupdown isc-dhcp-client openssh-server"
REQUIRED_BOOTLOADER_PACKAGES="raspberrypi-bootloader raspberrypi-kernel"

if [[ -n "${WIFI_SSID}" && -n "${WIFI_PASSPHRASE}" ]]; then
    REQUIRED_CONFIG_FILES="${REQUIRED_CONFIG_FILES} interfaces-wlan0"
    REQUIRED_IMAGE_PACKAGES="${REQUIRED_IMAGE_PACKAGES} wpasupplicant"
    REQUIRED_BOOTLOADER_PACKAGES="${REQUIRED_BOOTLOADER_PACKAGES} firmware-brcm80211"
fi
