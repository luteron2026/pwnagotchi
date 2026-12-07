packer {
  required_plugins {
    arm-image = {
      version = ">= 0.2.7"
      source  = "github.com/solo-io/arm-image"
    }
    ansible = {
      version = ">= 1.1.0"
      source  = "github.com/hashicorp/ansible"
    }
  }
}

variable "pwn_hostname" {
  type    = string
  default = "pwnagotchi"
}

# git branch, tag or commit of pwn_repo to install
variable "pwn_version" {
  type    = string
  default = "master"
}

variable "pwn_repo" {
  type    = string
  default = "https://github.com/luteron2026/pwnagotchi.git"
}

# Raspberry Pi OS Lite (32-bit, armhf, so it also boots on the Pi Zero W) image to start from.
# The Makefile resolves the latest one from https://downloads.raspberrypi.com/raspios_lite_armhf_latest
variable "image_url" {
  type = string
}

# defaults to the .sha256 file Raspberry Pi publishes next to every image
variable "image_checksum" {
  type    = string
  default = ""
}

locals {
  image_checksum = var.image_checksum != "" ? var.image_checksum : "file:${var.image_url}.sha256"
}

source "arm-image" "pwnagotchi" {
  iso_url      = var.image_url
  iso_checksum = local.image_checksum
  qemu_binary  = "qemu-arm-static"
  # since bookworm the boot partition is mounted on /boot/firmware
  image_mounts = ["/boot/firmware", "/"]
  # room for the build (go toolchain, kernel headers), still fits on an 8GB sd card.
  # Raspberry Pi OS grows the root partition to the whole card on the first boot.
  target_image_size = 6 * 1024 * 1024 * 1024
  output_filename   = "output-pwnagotchi/image"
}

build {
  sources = ["source.arm-image.pwnagotchi"]

  provisioner "shell" {
    inline = [
      "sed -i 's/^\\([^#]\\)/#\\1/g' /etc/ld.so.preload || true",
      "dpkg-architecture",
      "apt-get -y update",
      "apt-get install -y ansible git",
    ]
  }

  provisioner "file" {
    source      = "data/usr/bin/"
    destination = "/usr/bin"
  }

  provisioner "file" {
    source      = "data/etc/systemd/system/"
    destination = "/etc/systemd/system"
  }

  provisioner "file" {
    source      = "data/etc/bash_completion.d/"
    destination = "/etc/bash_completion.d"
  }

  provisioner "file" {
    source      = "scripts/install-nexmon.sh"
    destination = "/usr/local/sbin/install-nexmon.sh"
  }

  provisioner "shell" {
    inline = [
      "chmod +x /usr/bin/bettercap-launcher /usr/bin/decryption-webserver /usr/bin/hdmioff /usr/bin/hdmion /usr/bin/monstart /usr/bin/monstop /usr/bin/pwnagotchi-launcher /usr/bin/pwnlib /usr/local/sbin/install-nexmon.sh",
    ]
  }

  provisioner "ansible-local" {
    playbook_file   = "pwnagotchi.yml"
    extra_arguments = ["--extra-vars", "ansible_python_interpreter=/usr/bin/python3"]
    command         = "ANSIBLE_FORCE_COLOR=1 PYTHONUNBUFFERED=1 PWN_VERSION=${var.pwn_version} PWN_HOSTNAME=${var.pwn_hostname} PWN_REPO=${var.pwn_repo} ansible-playbook"
  }

  provisioner "shell" {
    inline = [
      "rm -f /usr/local/sbin/install-nexmon.sh",
      "sed -i 's/^#\\(.\\+\\)/\\1/g' /etc/ld.so.preload || true",
    ]
  }
}
