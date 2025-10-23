#!/usr/bin/env bash

set -euo pipefail

. ./src/consts.sh || exit 1

die() {
    echo "[ERROR] $*" >&2
    exit 1
}

log() {
    echo "[INFO]  $*"
}

cleanup() {
    log "Cleanup mounts and loop devices..."
    umount -lf "${MOUNT_DIR}/boot" 2>/dev/null || true
    umount -lf "${MOUNT_DIR}" 2>/dev/null || true
    losetup -D || true
}
trap cleanup EXIT

install_dependencies() {
    log "Installing required packages on host..."

    if ! apt-get update && apt-get upgrade -y; then
        die "Failed to update and upgrade host..."
    fi

    if ! apt-get install -y $REQUIRED_HOST_PACKAGES; then
        die "Failed to install required packages on host..."
    fi

    log "Required packages are installed on host..."
}

build_baseimage() {
    log "Creating base image..."

    mkdir "$ROOTFS_DIR"

    if ! debootstrap --arch="${ARCH}" --foreign --variant=minbase "${RELEASE}" "${ROOTFS_DIR}" "${DEBIAN_MIRROR}"; then
        die "Failed to generate rootfs..."
    fi
    
    if ! cp "/usr/bin/qemu-${ARCH_QEMU/-/}-static" "${ROOTFS_DIR}/usr/bin/"; then
        die "Failed to copy QEMU binary"
    fi

    log "Created base image..."
}

check_required_config_files() {
    log "Verifying if required config files are present..."

    if [[ ! -d "${CONFIG_DIR}" ]]; then
        die "Missing config directory..."
    fi

    local missing_files=()
    for config_file in ${REQUIRED_CONFIG_FILES}; do
        if [[ ! -f "${CONFIG_DIR}/${config_file}" ]]; then
            missing_files+=("${config_file}")
        fi
    done

    if (( ${#missing_files[@]} )); then
        die "Missing required config files: ${missing_files[*]}"
    fi

    log "Config files verification complete..."
}

configure_baseimage() {
    log "Configuring base image..."

    if ! chroot "${ROOTFS_DIR}" /debootstrap/debootstrap --second-stage; then
        die "Failed to complete debootstrap second stage..."
    fi

    check_required_config_files

    cp "${CONFIG_DIR}/hostname" "${ROOTFS_DIR}/etc/hostname"
    cp "${CONFIG_DIR}/hosts" "${ROOTFS_DIR}/etc/hosts"
    cp "${CONFIG_DIR}/fstab" "${ROOTFS_DIR}/etc/fstab"
    mkdir -p "${ROOTFS_DIR}/etc/network/"
    cp "${CONFIG_DIR}/interfaces" "${ROOTFS_DIR}/etc/network/interfaces"

    root_pass=$(cat "${CONFIG_DIR}/password")

    if ! chroot "${ROOTFS_DIR}" bash -c "echo 'root:${root_pass}' | chpasswd"; then
        die "Failed to set root password..."
    fi

    log "Base image configuration complete..."
}

install_packages_baseimage() {
    log "Installing packages on base image..."

    if ! chroot "${ROOTFS_DIR}" apt-get update && apt-get --with-new-pkgs upgrade -y; then
        die "Failed to update and upgrade base image..."
    fi

    if ! chroot "${ROOTFS_DIR}" apt-get install -y --no-install-recommends ${REQUIRED_IMAGE_PACKAGES}; then
        die "Failed to install packages..."
    fi

    log "Package installation complete..."
}

install_rpi_firmware() {
    log "Installing raspberry pi specific firmware..."

    if ! curl -fsSL https://archive.raspberrypi.com/debian/raspberrypi.gpg.key -o /tmp/raspberrypi.gpg.key; then
        die "Failed to download Raspberry Pi GPG key..."
    fi

    mkdir -p "${ROOTFS_DIR}/etc/apt/trusted.gpg.d"

    if ! gpg --dearmor < /tmp/raspberrypi.gpg.key > "${ROOTFS_DIR}/etc/apt/trusted.gpg.d/raspberrypi.gpg"; then
        die "Failed to inport Raspberry Pi key..."
    fi

    cat > "${ROOTFS_DIR}/etc/apt/sources.list" <<EOF
deb http://deb.debian.org/debian ${RELEASE} main contrib non-free-firmware
deb http://archive.raspberrypi.com/debian ${RELEASE} main
EOF

    if ! chroot "${ROOTFS_DIR}" apt-get update -y; then
        die "Failed to update package manager..."
    fi

    if ! chroot "${ROOTFS_DIR}" apt-get install -y --no-install-recommends ${REQUIRED_BOOTLOADER_PACKAGES}; then
        die "Failed to install Rapberry Pi bootloader packages..."
    fi

    mkdir -p "${ROOTFS_DIR}/boot"

    cp "${CONFIG_DIR}/config.txt" "${ROOTFS_DIR}/boot/config.txt"
    cp "${CONFIG_DIR}/cmdline.txt" "${ROOTFS_DIR}/boot/cmdline.txt"

    log "Rasperry Pi specific firmware installation complete..."
}

cleanup_image() {
    log "Cleaning up raspberry pi image"
    
    rm -rf "${ROOTFS_DIR}/usr/share/doc" \
           "${ROOTFS_DIR}/usr/share/man" \
           "${ROOTFS_DIR}/usr/share/info" \
           "${ROOTFS_DIR}/usr/share/locale" \
           "${ROOTFS_DIR}/var/lib/apt/lists"/* \
           "${ROOTFS_DIR}/var/cache/apt"/* \
           "${ROOTFS_DIR}/var/log"/*

    log "Image cleanup complete"
}

create_image() {
    log "Creating disk image - ${IMAGE_NAME}"

    if ! dd if=/dev/zero of="${IMAGE_NAME}" bs=1M count="${IMG_SIZE}" status=progress; then
        die "Failed to create image..."
    fi

    if ! parted "${IMAGE_NAME}" --script mklabel msdos; then
        die "Failed to create partition table..."
    fi

    if ! parted "${IMAGE_NAME}" --script mkpart primary fat32 1MiB 128MiB; then
        die "Failed to generate boot partition..."
    fi

    if ! parted --script "${IMAGE_NAME}" set 1 boot on; then
        die "Failed to set boot flag"
    fi

    if ! parted "${IMAGE_NAME}" --script mkpart primary ext4 128MiB 100%; then
        die "Failed to generate root partition..."
    fi

    sync

    if ! loopdev=$(losetup -f --show -P "${IMAGE_NAME}"); then
        die "Failed to setup loop device..."
    fi

    if ! kpartx -av "$loopdev"; then
        die "Failed to create block devices"
    fi

    sleep 2

    rpi_boot_part="/dev/mapper/$(basename ${loopdev})p1"
    rpi_root_part="/dev/mapper/$(basename ${loopdev})p2"

    log "Formating partitions..."

    if ! mkfs.vfat "${rpi_boot_part}"; then
        die "mkfs.vfat failed..."
    fi

    if ! mkfs.ext4 -F "${rpi_root_part}"; then
        die "mkfs.ext4 failed..."
    fi
    
    log "Mounting and copying files..."

    mkdir -p "${MOUNT_DIR}"
    if ! mount "${rpi_root_part}" "${MOUNT_DIR}"; then
        die "Failed to mount root partition..."
    fi

    mkdir -p "${MOUNT_DIR}/boot"
    if ! mount "${rpi_boot_part}" "${MOUNT_DIR}/boot"; then
        die "Failed to mount boot partition..."
    fi

    if ! rsync -a "${ROOTFS_DIR}/" "${MOUNT_DIR}/"; then
        die "Failed to copy file system..."
    fi

    cleanup

    log "Image built successfully..."
}

shrink_image() {
    log "Shrinking image..."

    if ! wget -q https://raw.githubusercontent.com/Drewsif/PiShrink/master/pishrink.sh -O /tmp/pishrink.sh; then
        log "Failed to download pishrink..."
    fi
    chmod +x /tmp/pishrink.sh

    log "Before shrink $(du -sh ${IMAGE_NAME})"
    if ! /tmp/pishrink.sh "${IMAGE_NAME}"; then
        die "Failed to shrink image"
    fi
    log "After shrink $(du -sh ${IMAGE_NAME})"

    log "Image shrink complete..."
}

main() {
    log "Sash Pi Image Builder"
    log "====================="
    
    install_dependencies
    build_baseimage
    configure_baseimage
    install_packages_baseimage
    install_rpi_firmware
    cleanup_image
    create_image
    shrink_image

    log "Image created successfully: ${IMAGE_NAME}"
    log "========================================="
}

main "$@"
