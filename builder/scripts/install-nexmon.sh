#!/bin/bash
#
# Installs nexmon (monitor mode for the built-in Broadcom/Cypress WiFi of the Raspberry Pi)
# on Raspberry Pi OS. Runs inside the image chroot during the packer build.
#
#   - firmware: Kali's prebuilt firmware-nexmon package (patched firmware for the
#     bcm43430a1 = Pi Zero W / 3B, bcm43436b0 = Pi Zero 2 W and bcm43455c0 = Pi 3B+ / 4).
#   - driver: the nexmon patched brcmfmac kernel module, built by DKMS for every installed
#     32-bit kernel from jayofelony/brcmfmac-nexmon-dkms (kernel 6.18.y driver sources).
#
# The approach (and the CLM blob fix below) comes from the pwnagotchi fork by jayofelony
# (https://github.com/jayofelony/pwnagotchi, stage3/03-nexmon, GPL-3.0), where it was
# verified on hardware.
#
# When Raspberry Pi OS moves to a new kernel series, NEXMON_DKMS_VERSION must be bumped to
# a release of brcmfmac-nexmon-dkms supporting it, otherwise the build fails below.
set -euo pipefail

NEXMON_DKMS_REPO="${NEXMON_DKMS_REPO:-https://github.com/jayofelony/brcmfmac-nexmon-dkms.git}"
NEXMON_DKMS_VERSION="${NEXMON_DKMS_VERSION:-v6.18.39.3}"
FIRMWARE_NEXMON_URL="${FIRMWARE_NEXMON_URL:-https://kali.download/kali/pool/non-free-firmware/f/firmware-nexmon/firmware-nexmon_0.2_all.deb}"

export DEBIAN_FRONTEND=noninteractive

log() {
  echo -e "\e[32m=== $* ===\e[0m"
}

# brcmfmac derives the CLM blob name from the firmware name it requested, so every name a
# board can ask for needs a matching .clm_blob beside it. firmware-nexmon ships the blob only
# as cypress/cyfmac<chip>-sdio.clm_blob, without it the firmware comes up with every channel
# disabled and monitor mode receives nothing.
ensure_clm_blob_aliases() {
  local chip="$1" src="" cand bin stem

  for cand in "/lib/firmware/cypress/cyfmac${chip}-sdio.clm_blob" \
              "/lib/firmware/brcm/brcmfmac${chip}-sdio.clm_blob"; do
    if [ -e "${cand}" ] && [ ! -L "${cand}" ]; then
      src="${cand}"
      break
    fi
  done

  if [ -z "${src}" ]; then
    echo "no CLM blob available for chip ${chip}, channels may be restricted" >&2
    return 0
  fi

  for bin in "/lib/firmware/brcm/brcmfmac${chip}-sdio.bin" \
             /lib/firmware/brcm/brcmfmac${chip}-sdio.raspberrypi,*.bin; do
    [ -e "${bin}" ] || continue
    stem="${bin%.bin}"
    if [ ! -e "${stem}.clm_blob" ]; then
      ln -sfv "$(realpath --relative-to="$(dirname "${stem}")" "${src}")" "${stem}.clm_blob"
    fi
  done
}

install_firmware() {
  log "Installing nexmon firmware"
  # dpkg owns the stock firmware paths, it must go before the nexmon images are installed
  apt-mark unhold firmware-brcm80211 || true
  apt-get remove -y firmware-brcm80211 || true

  local deb=/tmp/firmware-nexmon.deb
  wget -q -O "${deb}" "${FIRMWARE_NEXMON_URL}"
  apt-get install -y "${deb}"
  rm -f "${deb}"

  for chip in 43430 43436 43455; do
    ensure_clm_blob_aliases "${chip}"
  done
}

install_kernel_headers() {
  log "Installing kernel headers for the 32-bit kernels"
  local pkgs="" pkg
  # e.g. linux-image-rpi-v6, linux-image-rpi-v7, linux-image-rpi-v7l (armhf kernels only,
  # dpkg-query without an architecture qualifier only lists packages of the native arch)
  for pkg in $(dpkg-query -W -f='${binary:Package} ${Status}\n' 'linux-image-rpi-*' 2>/dev/null |
               awk '/install ok installed/ {print $1}' | grep -v ':'); do
    pkgs="${pkgs} ${pkg/linux-image-/linux-headers-}"
  done

  if [ -z "${pkgs}" ]; then
    echo "no armhf raspberry pi kernel found" >&2
    exit 1
  fi
  apt-get install -y ${pkgs}
}

install_driver() {
  log "Building the nexmon brcmfmac DKMS package (${NEXMON_DKMS_VERSION})"
  apt-get install -y --no-install-recommends dkms debhelper dh-sequence-dkms dpkg-dev git

  local src=/usr/local/src/brcmfmac-nexmon-dkms
  rm -rf "${src}"
  git clone --depth 1 --branch "${NEXMON_DKMS_VERSION}" "${NEXMON_DKMS_REPO}" "${src}"
  (cd "${src}" && dpkg-buildpackage -us -uc -b)

  log "Installing the nexmon brcmfmac driver"
  apt-get install -y /usr/local/src/brcmfmac-nexmon-dkms_*_all.deb
  rm -rf "${src}" /usr/local/src/brcmfmac-nexmon-dkms_*

  # inside the chroot `uname -r` is the build host's kernel, so build explicitly for
  # every kernel of the image that has headers
  local moddir kver
  for moddir in /lib/modules/*/; do
    kver="$(basename "${moddir}")"
    if [ -e "${moddir}build" ]; then
      dkms autoinstall -k "${kver}"
    fi
  done
}

# a kernel without the nexmon module boots with the stock driver: wifi works, monitor mode
# does not. Fail the build for the 32-bit kernels, the 64-bit ones (Pi 4 / Pi 5 default
# kernel) can't be built from the 32-bit userland.
verify_driver_coverage() {
  log "Verifying nexmon driver coverage"
  local moddir kver missing=""
  for moddir in /lib/modules/*/; do
    kver="$(basename "${moddir}")"
    if ls "${moddir}"updates/dkms/brcmfmac.ko* >/dev/null 2>&1; then
      echo "  ${kver}: ok"
    else
      case "${kver}" in
        *v8*|*2712*|*16k*)
          echo "  ${kver}: no nexmon driver (64-bit kernel), built-in wifi will lack monitor mode on boards booting it"
          ;;
        *)
          echo "  ${kver}: FAILED"
          missing="${missing} ${kver}"
          ;;
      esac
    fi
  done

  if [ -n "${missing}" ]; then
    echo "no nexmon brcmfmac.ko was built for:${missing}" >&2
    exit 1
  fi
}

install_firmware
install_kernel_headers
install_driver
verify_driver_coverage

# keep apt from replacing the patched firmware
apt-mark hold firmware-nexmon
