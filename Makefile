PACKER_VERSION=1.16.3
PWN_HOSTNAME=pwnagotchi
PWN_VERSION=master
PWN_REPO=https://github.com/luteron2026/pwnagotchi.git
# newest Raspberry Pi OS Lite (32-bit) image, pass PI_OS_IMAGE_URL=... to build from a specific one
PI_OS_LATEST_URL=https://downloads.raspberrypi.com/raspios_lite_armhf_latest
PI_OS_IMAGE_URL ?= $(shell curl -fsSLI -o /dev/null -w '%{url_effective}' $(PI_OS_LATEST_URL))
IMAGE_NAME=pwnagotchi-raspios-lite-$(PWN_VERSION)

all: clean install image

langs:
	@for lang in pwnagotchi/locale/*/; do\
		echo "compiling language: $$lang ..."; \
		./scripts/language.sh compile $$(basename $$lang); \
    done

# the image is built in an emulated (qemu) chroot, the host needs qemu-user-static and binfmt support:
#   sudo apt-get install -y curl unzip zip qemu-user-static binfmt-support
install:
	curl https://releases.hashicorp.com/packer/$(PACKER_VERSION)/packer_$(PACKER_VERSION)_linux_amd64.zip -o /tmp/packer.zip
	unzip -o /tmp/packer.zip packer -d /tmp
	sudo mv /tmp/packer /usr/bin/packer
	# installs the arm-image and ansible packer plugins (for root, which runs the build)
	cd builder && sudo /usr/bin/packer init pwnagotchi.pkr.hcl

image:
	@test -n "$(PI_OS_IMAGE_URL)" || { echo "could not resolve the latest Raspberry Pi OS image from $(PI_OS_LATEST_URL)"; exit 1; }
	@echo "building from $(PI_OS_IMAGE_URL)"
	cd builder && sudo /usr/bin/packer build \
		-var "pwn_hostname=$(PWN_HOSTNAME)" \
		-var "pwn_version=$(PWN_VERSION)" \
		-var "pwn_repo=$(PWN_REPO)" \
		-var "image_url=$(PI_OS_IMAGE_URL)" \
		pwnagotchi.pkr.hcl
	sudo mv builder/output-pwnagotchi/image $(IMAGE_NAME).img
	sudo sha256sum $(IMAGE_NAME).img > $(IMAGE_NAME).sha256
	sudo zip $(IMAGE_NAME).zip $(IMAGE_NAME).sha256 $(IMAGE_NAME).img

clean:
	rm -f pwnagotchi-raspios-lite-*.zip pwnagotchi-raspios-lite-*.img pwnagotchi-raspios-lite-*.sha256
	rm -rf builder/output-pwnagotchi  builder/packer_cache
