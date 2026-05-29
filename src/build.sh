#!/usr/bin/env bash

set -euo pipefail

. ./src/consts.sh || exit 1

BUILD_START_SECONDS=0

# Print an error and stop the build immediately.
die() {
    echo "[ERROR] $*" >&2
    exit 1
}

# Print a normal progress message.
log() {
    echo "[INFO]  $*"
}

# Mirror all build output to the configured log file.
setup_logging() {
    mkdir -p "$(dirname "${IMAGE_NAME}")" "$(dirname "${BUILD_LOG}")"
    : > "${BUILD_LOG}"
    exec > >(tee -a "${BUILD_LOG}") 2>&1
    log "Saving complete build log to ${BUILD_LOG}"
}

# Start each build from clean output artifacts.
cleanup_previous_build() {
    mkdir -p "$(dirname "${IMAGE_NAME}")" "$(dirname "${BUILD_LOG}")"
    rm -f "${IMAGE_NAME}" "${BUILD_LOG}"
}

# Mark when the build starts so the final summary can show elapsed time.
start_build_timer() {
    BUILD_START_SECONDS=$(date +%s)
}

# Format elapsed seconds as HH:MM:SS.
format_duration() {
    local total_seconds=$1
    printf '%02d:%02d:%02d' \
        $(( total_seconds / 3600 )) \
        $(( (total_seconds % 3600) / 60 )) \
        $(( total_seconds % 60 ))
}

# Print final size and resource statistics into the build log.
print_build_summary() {
    local end_seconds elapsed peak_rss

    end_seconds=$(date +%s)
    elapsed=$(( end_seconds - BUILD_START_SECONDS ))
    peak_rss=$(awk '/VmHWM:/ { print $2 " " $3 }' /proc/$$/status 2>/dev/null || true)

    log "Build summary"
    log "-------------"
    log "Elapsed time: $(format_duration "${elapsed}")"
    log "Rootfs size: $(du -sh "${ROOTFS_DIR}" 2>/dev/null | awk '{ print $1 }')"
    log "Image size: $(du -sh "${IMAGE_NAME}" 2>/dev/null | awk '{ print $1 }')"
    if [[ -n "${peak_rss}" ]]; then
        log "Builder peak RSS: ${peak_rss}"
    fi
}

# Always release mounts and loop devices created by this process.
cleanup() {
    log "Cleanup mounts and loop devices..."
    umount -lf "${MOUNT_DIR}/boot" 2>/dev/null || true
    umount -lf "${MOUNT_DIR}" 2>/dev/null || true
    if [[ -n "${loopdev:-}" ]]; then
        kpartx -d "${loopdev}" 2>/dev/null || true
        losetup -d "${loopdev}" 2>/dev/null || true
        loopdev=""
    fi
}
trap cleanup EXIT

# Install only the host tools needed to assemble the image.
install_dependencies() {
    log "Installing required packages on host..."

    if ! apt-get update; then
        die "Failed to update host package lists..."
    fi

    if ! apt-get install -y $REQUIRED_HOST_PACKAGES; then
        die "Failed to install required packages on host..."
    fi

    log "Required packages are installed on host..."
}

# Bootstrap a minimal Debian arm64 rootfs using qemu for chroot operations.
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

# Validate static files before doing expensive image work.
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

# Validate package-owned files before installing optional features.
check_required_package_files() {
    log "Verifying if required package files are present..."

    if [[ ! -d "${PACKAGES_DIR}" ]]; then
        die "Missing packages directory..."
    fi

    local missing_files=()
    for package_file in ${REQUIRED_PACKAGE_FILES}; do
        if [[ ! -f "${PACKAGES_DIR}/${package_file}" ]]; then
            missing_files+=("${package_file}")
        fi
    done

    if (( ${#missing_files[@]} )); then
        die "Missing required package files: ${missing_files[*]}"
    fi

    log "Package files verification complete..."
}

# Copy base OS config and finish debootstrap's second stage.
configure_baseimage() {
    log "Configuring base image..."

    if ! chroot "${ROOTFS_DIR}" /debootstrap/debootstrap --second-stage; then
        die "Failed to complete debootstrap second stage..."
    fi

    check_required_config_files
    check_required_package_files

    cp "${CONFIG_DIR}/hostname" "${ROOTFS_DIR}/etc/hostname"
    cp "${CONFIG_DIR}/hosts" "${ROOTFS_DIR}/etc/hosts"
    cp "${CONFIG_DIR}/fstab" "${ROOTFS_DIR}/etc/fstab"
    mkdir -p "${ROOTFS_DIR}/etc/network/"
    cp "${CONFIG_DIR}/interfaces" "${ROOTFS_DIR}/etc/network/interfaces"

    if ! chroot "${ROOTFS_DIR}" chpasswd < <(printf 'root:%s\n' "$(cat "${CONFIG_DIR}/password")"); then
        die "Failed to set root password..."
    fi

    log "Base image configuration complete..."
}

# Install the runtime packages needed for terminal, networking, and SSH.
install_packages_baseimage() {
    log "Installing packages on base image..."

    if ! chroot "${ROOTFS_DIR}" bash -c "apt-get update && apt-get --with-new-pkgs upgrade -y"; then
        die "Failed to update and upgrade base image..."
    fi

    if ! chroot "${ROOTFS_DIR}" apt-get install -y --no-install-recommends ${REQUIRED_IMAGE_PACKAGES}; then
        die "Failed to install packages..."
    fi

    log "Package installation complete..."
}

# Create the login user and make SSH available on first boot.
configure_ssh_access() {
    log "Configuring SSH access..."

    if ! chroot "${ROOTFS_DIR}" id -u "${IMAGE_USER}" >/dev/null 2>&1; then
        if ! chroot "${ROOTFS_DIR}" useradd --create-home --shell /bin/bash "${IMAGE_USER}"; then
            die "Failed to create SSH user..."
        fi
    fi

    if ! chroot "${ROOTFS_DIR}" chpasswd < <(printf '%s:%s\n' "${IMAGE_USER}" "$(cat "${CONFIG_DIR}/password")"); then
        die "Failed to set SSH user password..."
    fi

    mkdir -p "${ROOTFS_DIR}/etc/ssh/sshd_config.d"
    install -m 0644 "${CONFIG_DIR}/sshd.conf" "${ROOTFS_DIR}/etc/ssh/sshd_config.d/10-sash-pi.conf"

    if ! chroot "${ROOTFS_DIR}" systemctl enable ssh; then
        die "Failed to enable SSH service..."
    fi

    log "SSH access configured for user '${IMAGE_USER}'..."
}

# Add Wi-Fi only when credentials are present in consts.sh.
configure_wifi() {
    log "Configuring Wi-Fi..."

    if [[ -z "${WIFI_SSID}" || -z "${WIFI_PASSPHRASE}" ]]; then
        log "Wi-Fi details are not set in src/consts.sh; skipping Wi-Fi packages and interface config."
        return
    fi

    mkdir -p "${ROOTFS_DIR}/etc/wpa_supplicant"
    cp "${CONFIG_DIR}/wpa_supplicant.conf" "${ROOTFS_DIR}/etc/wpa_supplicant/wpa_supplicant.conf"

    printf '\n' >> "${ROOTFS_DIR}/etc/wpa_supplicant/wpa_supplicant.conf"
    if ! chroot "${ROOTFS_DIR}" wpa_passphrase "${WIFI_SSID}" "${WIFI_PASSPHRASE}" >> "${ROOTFS_DIR}/etc/wpa_supplicant/wpa_supplicant.conf"; then
        die "Failed to generate Wi-Fi configuration..."
    fi
    sed -i '/^[[:space:]]*#psk=/d' "${ROOTFS_DIR}/etc/wpa_supplicant/wpa_supplicant.conf"

    chmod 600 "${ROOTFS_DIR}/etc/wpa_supplicant/wpa_supplicant.conf"
    printf '\n' >> "${ROOTFS_DIR}/etc/network/interfaces"
    sed -n '1,$p' "${CONFIG_DIR}/interfaces-wlan0" >> "${ROOTFS_DIR}/etc/network/interfaces"

    log "Wi-Fi network configured from src/consts.sh..."
}

# Disable services that are not useful for this tiny SSH appliance.
optimize_boot() {
    log "Optimizing boot path..."

    chroot "${ROOTFS_DIR}" systemctl disable \
        apt-daily.timer \
        apt-daily-upgrade.timer \
        e2scrub_all.timer \
        man-db.timer \
        2>/dev/null || true

    chroot "${ROOTFS_DIR}" systemctl mask \
        systemd-networkd-wait-online.service \
        NetworkManager-wait-online.service \
        2>/dev/null || true

    log "Boot path optimization complete..."
}

# Install a small console banner shown during boot.
configure_boot_banner() {
    log "Configuring boot banner..."

    mkdir -p "${ROOTFS_DIR}/usr/local/sbin" "${ROOTFS_DIR}/etc/systemd/system"
    install -m 0755 "${PACKAGES_DIR}/sash-pi-boot-banner/sash-pi-boot-banner" "${ROOTFS_DIR}/usr/local/sbin/sash-pi-boot-banner"
    install -m 0644 "${PACKAGES_DIR}/sash-pi-boot-banner/sash-pi-boot-banner.service" "${ROOTFS_DIR}/etc/systemd/system/sash-pi-boot-banner.service"

    if ! chroot "${ROOTFS_DIR}" systemctl enable sash-pi-boot-banner.service; then
        die "Failed to enable boot banner service..."
    fi

    log "Boot banner configured..."
}

# Add Raspberry Pi firmware/kernel packages and boot partition files.
install_rpi_firmware() {
    log "Installing raspberry pi specific firmware..."

    if ! curl -fsSL https://archive.raspberrypi.com/debian/raspberrypi.gpg.key -o /tmp/raspberrypi.gpg.key; then
        die "Failed to download Raspberry Pi GPG key..."
    fi

    mkdir -p "${ROOTFS_DIR}/etc/apt/trusted.gpg.d"

    if ! gpg --dearmor < /tmp/raspberrypi.gpg.key > "${ROOTFS_DIR}/etc/apt/trusted.gpg.d/raspberrypi.gpg"; then
        die "Failed to inport Raspberry Pi key..."
    fi

    printf 'deb http://deb.debian.org/debian %s main contrib non-free-firmware\n' "${RELEASE}" > "${ROOTFS_DIR}/etc/apt/sources.list"
    printf 'deb http://archive.raspberrypi.com/debian %s main\n' "${RELEASE}" >> "${ROOTFS_DIR}/etc/apt/sources.list"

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

# Remove build-only files and bulky metadata from the target rootfs.
cleanup_image() {
    log "Cleaning up raspberry pi image"
    
    rm -f "${ROOTFS_DIR}/usr/bin/qemu-${ARCH_QEMU/-/}-static"

    rm -rf "${ROOTFS_DIR}/usr/share/doc" \
           "${ROOTFS_DIR}/usr/share/man" \
           "${ROOTFS_DIR}/usr/share/info" \
           "${ROOTFS_DIR}/usr/share/locale" \
           "${ROOTFS_DIR}/usr/share/bash-completion" \
           "${ROOTFS_DIR}/usr/share/doc-base" \
           "${ROOTFS_DIR}/usr/share/lintian" \
           "${ROOTFS_DIR}/usr/share/bug" \
           "${ROOTFS_DIR}/var/lib/apt/lists"/* \
           "${ROOTFS_DIR}/var/cache/apt/archives"/* \
           "${ROOTFS_DIR}/var/cache/apt"/*.bin \
           "${ROOTFS_DIR}/var/cache/debconf"/* \
           "${ROOTFS_DIR}/var/log"/*

    log "Image cleanup complete"
}

# Create, partition, format, mount, and populate the disk image.
create_image() {
    log "Creating disk image - ${IMAGE_NAME}"
    log "Image size: ${IMG_SIZE}MiB, boot partition: ${BOOT_SIZE_MIB}MiB"

    if (( IMG_SIZE <= BOOT_SIZE_MIB + 128 )); then
        die "IMG_SIZE must be at least BOOT_SIZE_MIB + 128MiB."
    fi

    if ! dd if=/dev/zero of="${IMAGE_NAME}" bs=1M count="${IMG_SIZE}" status=progress; then
        die "Failed to create image..."
    fi

    if ! parted "${IMAGE_NAME}" --script mklabel msdos; then
        die "Failed to create partition table..."
    fi

    if ! parted "${IMAGE_NAME}" --script mkpart primary fat32 1MiB "${BOOT_SIZE_MIB}MiB"; then
        die "Failed to generate boot partition..."
    fi

    if ! parted --script "${IMAGE_NAME}" set 1 boot on; then
        die "Failed to set boot flag"
    fi

    if ! parted "${IMAGE_NAME}" --script mkpart primary ext4 "${BOOT_SIZE_MIB}MiB" 100%; then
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

# Run PiShrink so the output image is as small as the filesystem allows.
shrink_image() {
    log "Shrinking image..."

    if ! curl -fsSL https://raw.githubusercontent.com/Drewsif/PiShrink/master/pishrink.sh -o /tmp/pishrink.sh; then
        die "Failed to download pishrink..."
    fi
    chmod +x /tmp/pishrink.sh

    log "Before shrink $(du -sh ${IMAGE_NAME})"
    if ! /tmp/pishrink.sh "${IMAGE_NAME}"; then
        die "Failed to shrink image"
    fi
    log "After shrink $(du -sh ${IMAGE_NAME})"

    log "Image shrink complete..."
}

# Run the full image build pipeline in dependency order.
main() {
    cleanup_previous_build
    setup_logging
    start_build_timer

    log "Sash Pi Image Builder"
    log "====================="
    
    install_dependencies
    build_baseimage
    configure_baseimage
    install_packages_baseimage
    configure_ssh_access
    configure_wifi
    optimize_boot
    configure_boot_banner
    install_rpi_firmware
    cleanup_image
    create_image
    shrink_image
    print_build_summary

    log "Image created successfully: ${IMAGE_NAME}"
    log "========================================="
}

main "$@"
