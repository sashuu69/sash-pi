#!/usr/bin/env bash

ARCH=${ARCH:-arm64}
ARCH_QEMU=${ARCH_QEMU:-aarch64}
RELEASE=${RELEASE:-bookworm}
IMAGE_NAME=${IMAGE_NAME:-build/sash-pi-minimal.img}
MOUNT_DIR=${MOUNT_DIR:-/tmp/rpi-rootfs}
ROOTFS_DIR=${ROOTFS_DIR:-/tmp/rootfs}
IMG_SIZE=${IMG_SIZE:-400}  # Size in MB

DEBIAN_MIRROR=https://deb.debian.org/debian
FIRMWARE_URL=https://raw.githubusercontent.com/raspberrypi/firmware/master/boot

CONFIG_DIR=${CONFIG_DIR:-./src/configs}

REQUIRED_HOST_PACKAGES="qemu-user-static binfmt-support debootstrap dosfstools parted kpartx lsb-release ca-certificates e2fsprogs kpartx rsync curl gnupg"
REQUIRED_CONFIG_FILES="hostname hosts fstab interfaces config.txt cmdline.txt password"
REQUIRED_IMAGE_PACKAGES="systemd-sysv ifupdown net-tools iproute2 iputils-ping curl ca-certificates gnupg"
REQUIRED_BOOTLOADER_PACKAGES="raspberrypi-bootloader raspberrypi-kernel firmware-brcm80211"