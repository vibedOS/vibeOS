KERNEL_VERSION := 7.1.5
KERNEL_ARCHIVE := linux-$(KERNEL_VERSION).tar.xz
KERNEL_URL := https://cdn.kernel.org/pub/linux/kernel/v7.x/$(KERNEL_ARCHIVE)
KERNEL_SHA256 := 22a0196b3cbcdf34dc27b77561f4d040585fd3447edc9ab3531a1ac79e3041e7

BUILD := .build
KERNEL_SOURCE := $(BUILD)/linux-$(KERNEL_VERSION)
KERNEL_OUTPUT := $(BUILD)/kernel
BZIMAGE := $(KERNEL_OUTPUT)/arch/x86/boot/bzImage
INIT := packages/vibe-init/target/x86_64-unknown-linux-gnu/release/vibe-init
VIBE_SH := packages/vibe-sh/target/x86_64-unknown-linux-gnu/release/vibe-sh
COREUTILS := packages/vibe-coreutils/target/x86_64-unknown-linux-gnu/release/vibe-coreutils
HTTPD := packages/vibe-httpd/target/x86_64-unknown-linux-gnu/release/vibe-httpd
INITRAMFS := $(BUILD)/initramfs.cpio.gz
DATA_IMAGE := $(BUILD)/www.ext4
SMOKE_DATA_IMAGE := $(BUILD)/smoke-www.ext4
JOBS ?= $(shell nproc)
HTTP_PORT ?= 18080
MKFS_EXT4 ?= /usr/sbin/mkfs.ext4

.PHONY: all release fetch packages rootfs data-reset check smoke run clean

all: release

release: $(BZIMAGE) $(INITRAMFS) $(DATA_IMAGE)

fetch: $(KERNEL_ARCHIVE)
	@echo "$(KERNEL_SHA256)  $(KERNEL_ARCHIVE)" | sha256sum -c -

$(KERNEL_ARCHIVE):
	curl --fail --location --output $@ $(KERNEL_URL)

$(KERNEL_SOURCE)/.extracted: $(KERNEL_ARCHIVE)
	@echo "$(KERNEL_SHA256)  $(KERNEL_ARCHIVE)" | sha256sum -c -
	mkdir -p $(BUILD)
	tar -xf $(KERNEL_ARCHIVE) -C $(BUILD)
	touch $@

$(KERNEL_OUTPUT)/.configured: $(KERNEL_SOURCE)/.extracted kernel/x86_64.fragment
	mkdir -p $(KERNEL_OUTPUT)
	$(MAKE) -C $(KERNEL_SOURCE) O=$(CURDIR)/$(KERNEL_OUTPUT) LLVM=1 tinyconfig
	cd $(KERNEL_SOURCE) && scripts/kconfig/merge_config.sh -m \
		-O $(CURDIR)/$(KERNEL_OUTPUT) \
		$(CURDIR)/$(KERNEL_OUTPUT)/.config \
		$(CURDIR)/kernel/x86_64.fragment
	$(MAKE) -C $(KERNEL_SOURCE) O=$(CURDIR)/$(KERNEL_OUTPUT) LLVM=1 olddefconfig
	touch $@

$(BZIMAGE): $(KERNEL_OUTPUT)/.configured
	$(MAKE) -C $(KERNEL_SOURCE) O=$(CURDIR)/$(KERNEL_OUTPUT) \
		LLVM=1 -j$(JOBS) \
		KBUILD_BUILD_TIMESTAMP=1970-01-01 \
		KBUILD_BUILD_USER=vibeOS \
		KBUILD_BUILD_HOST=vibeOS \
		bzImage

packages:
	cd packages/vibe-init && cargo build --release
	cd packages/vibe-sh && cargo build --release
	cd packages/vibe-coreutils && cargo build --release
	cd packages/vibe-httpd && cargo build --release

$(INIT): packages
$(VIBE_SH): packages
$(COREUTILS): packages
$(HTTPD): packages

rootfs: $(INIT) $(VIBE_SH) $(COREUTILS) $(HTTPD)
	rm -rf $(BUILD)/rootfs
	mkdir -p $(BUILD)/rootfs
	cp -a rootfs/. $(BUILD)/rootfs/
	mkdir -p $(BUILD)/rootfs/dev $(BUILD)/rootfs/proc $(BUILD)/rootfs/sys \
		$(BUILD)/rootfs/tmp $(BUILD)/rootfs/bin $(BUILD)/rootfs/sbin
	install -m 755 $(INIT) $(BUILD)/rootfs/sbin/vibe-init
	install -m 755 $(VIBE_SH) $(BUILD)/rootfs/bin/vibe-sh
	install -m 755 $(COREUTILS) $(BUILD)/rootfs/bin/vibe-coreutils
	install -m 755 $(HTTPD) $(BUILD)/rootfs/sbin/vibe-httpd
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/true
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/false
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/uname
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/whoami
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/vibefetch
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/pwd
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/cat
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/ls
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/mkdir
	ln -s vibe-coreutils $(BUILD)/rootfs/bin/rm
	find $(BUILD)/rootfs -exec touch -h -d @0 {} +

$(INITRAMFS): rootfs
	cd $(BUILD)/rootfs && \
		find . -print0 | LC_ALL=C sort -z | \
		cpio --null --create --format=newc --owner=0:0 --reproducible 2>/dev/null | \
		gzip -n -9 > $(CURDIR)/$(INITRAMFS)

$(DATA_IMAGE) $(SMOKE_DATA_IMAGE):
	mkdir -p $(BUILD)
	truncate --size 64M $@
	$(MKFS_EXT4) -q -F -L vibe-www -d rootfs/var/www $@

data-reset:
	$(MAKE) -B $(DATA_IMAGE)

check: packages
	cargo test --manifest-path packages/vibe-rt/Cargo.toml
	! readelf -l $(INIT) | grep -q INTERP
	! readelf -d $(INIT) | grep -q NEEDED
	! readelf -l $(VIBE_SH) | grep -q INTERP
	! readelf -d $(VIBE_SH) | grep -q NEEDED
	test "$$($(VIBE_SH) -c 'echo shell works')" = "shell works"
	$(VIBE_SH) -c help | grep -F "builtins: help clear echo cd uname pid reboot exit"
	$(VIBE_SH) -c help | grep -F "commands: true false whoami vibefetch pwd cat ls mkdir rm"
	test "$$($(VIBE_SH) -c clear)" = "$$(printf '\033[2J\033[H')"
	! readelf -l $(COREUTILS) | grep -q INTERP
	! readelf -d $(COREUTILS) | grep -q NEEDED
	test "$$($(COREUTILS) echo coreutils works)" = "coreutils works"
	! readelf -l $(HTTPD) | grep -q INTERP
	! readelf -d $(HTTPD) | grep -q NEEDED

smoke: release check
	@$(MAKE) -B $(SMOKE_DATA_IMAGE); \
	rm -f $(BUILD)/http-response $(BUILD)/http-reboot-response \
		$(BUILD)/http-head $(BUILD)/http-trace $(BUILD)/serial-input; \
	mkfifo $(BUILD)/serial-input; \
	exec 3<>$(BUILD)/serial-input; \
	set +e; \
	timeout 15s qemu-system-x86_64 \
		-m 256M \
		-kernel $(BZIMAGE) \
		-initrd $(INITRAMFS) \
		-append "console=ttyS0 rdinit=/sbin/vibe-init panic=1 ip=dhcp quiet" \
		-drive file=$(SMOKE_DATA_IMAGE),format=raw,if=virtio \
		-netdev user,id=net0,hostfwd=tcp:127.0.0.1:$(HTTP_PORT)-:8080 \
		-device virtio-net-pci,netdev=net0 \
		-display none -serial stdio -monitor none -no-reboot \
		<&3 \
		> $(BUILD)/serial.log 2>&1 & \
	smoke_pid=$$!; \
	set -e; \
	shell_ready=; \
	for attempt in 1 2 3 4 5 6 7 8 9 10; do \
		if grep -Fq "vibe$$ " $(BUILD)/serial.log; then shell_ready=yes; break; fi; \
		sleep 1; \
	done; \
	test "$$shell_ready" = yes; \
	for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do \
		if curl --fail --silent --output $(BUILD)/http-response \
			http://127.0.0.1:$(HTTP_PORT)/; then break; fi; \
		sleep 1; \
	done; \
	curl --fail --silent --trace-ascii $(BUILD)/http-trace \
		http://127.0.0.1:$(HTTP_PORT)/health \
		http://127.0.0.1:$(HTTP_PORT)/health >/dev/null; \
	curl --fail --silent --head --output $(BUILD)/http-head \
		http://127.0.0.1:$(HTTP_PORT)/health; \
	printf 'help\nclear\nvibe-coreutils echo external works\nuname\nwhoami\nvibefetch\ncd /var/www\npwd\nls\ncat index.html\nmkdir assets\necho persistent works > persisted.txt\necho asset works > assets/status.txt\necho remove me > disposable.txt\nrm disposable.txt\nls\necho first boot complete\nreboot\n' >&3; \
	set +e; \
	wait $$smoke_pid; \
	smoke_status=$$?; \
	set -e; \
	exec 3>&-; \
	rm -f $(BUILD)/serial-input; \
	test $$smoke_status -eq 0
	grep -F "vibeOS ready" $(BUILD)/serial.log
	grep -F "vibe$$ " $(BUILD)/serial.log
	grep -F "builtins: help clear echo cd uname pid reboot exit" $(BUILD)/serial.log
	grep -F "commands: true false whoami vibefetch pwd cat ls mkdir rm" $(BUILD)/serial.log
	test $$(grep -F -c "external works" $(BUILD)/serial.log) -ge 2
	grep -F "vibeOS Linux 7.1.5 x86_64" $(BUILD)/serial.log
	tr -d '\r' < $(BUILD)/serial.log | grep -E "(^| )root$$"
	grep -F "Kernel: Linux 7.1.5" $(BUILD)/serial.log
	grep -F "User: root" $(BUILD)/serial.log
	grep -F "vibe$$ /var/www" $(BUILD)/serial.log
	test $$(grep -F -c "index.html" $(BUILD)/serial.log) -ge 2
	grep -F "<h1>vibeOS is serving HTTP</h1>" $(BUILD)/serial.log
	grep -F "<h1>vibeOS is serving HTTP</h1>" $(BUILD)/http-response
	test $$(grep -c "Trying 127.0.0.1" $(BUILD)/http-trace) -eq 1
	tr -d '\r' < $(BUILD)/http-head | grep -F "Content-Length: 3"
	grep -F "first boot complete" $(BUILD)/serial.log
	@mkfifo $(BUILD)/serial-input; \
	exec 3<>$(BUILD)/serial-input; \
	set +e; \
	timeout 15s qemu-system-x86_64 \
		-m 256M \
		-kernel $(BZIMAGE) \
		-initrd $(INITRAMFS) \
		-append "console=ttyS0 rdinit=/sbin/vibe-init panic=1 ip=dhcp quiet" \
		-drive file=$(SMOKE_DATA_IMAGE),format=raw,if=virtio \
		-netdev user,id=net0,hostfwd=tcp:127.0.0.1:$(HTTP_PORT)-:8080 \
		-device virtio-net-pci,netdev=net0 \
		-display none -serial stdio -monitor none -no-reboot \
		<&3 \
		> $(BUILD)/serial-reboot.log 2>&1 & \
	smoke_pid=$$!; \
	set -e; \
	shell_ready=; \
	for attempt in 1 2 3 4 5 6 7 8 9 10; do \
		if grep -Fq "vibe$$ " $(BUILD)/serial-reboot.log; then shell_ready=yes; break; fi; \
		sleep 1; \
	done; \
	test "$$shell_ready" = yes; \
	for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do \
		if curl --fail --silent --output $(BUILD)/http-reboot-response \
			http://127.0.0.1:$(HTTP_PORT)/; then break; fi; \
		sleep 1; \
	done; \
	printf 'cat /var/www/persisted.txt\ncat /var/www/assets/status.txt\nls /var/www\n' >&3; \
	set +e; \
	wait $$smoke_pid; \
	smoke_status=$$?; \
	set -e; \
	exec 3>&-; \
	rm -f $(BUILD)/serial-input; \
	test $$smoke_status -eq 124
	grep -F "persistent works" $(BUILD)/serial-reboot.log
	grep -F "asset works" $(BUILD)/serial-reboot.log
	grep -F "persisted.txt" $(BUILD)/serial-reboot.log
	! grep -F "disposable.txt" $(BUILD)/serial-reboot.log
	grep -F "<h1>vibeOS is serving HTTP</h1>" $(BUILD)/http-reboot-response

run: release
	qemu-system-x86_64 \
		-m 256M \
		-kernel $(BZIMAGE) \
		-initrd $(INITRAMFS) \
		-append "console=ttyS0 rdinit=/sbin/vibe-init panic=1 ip=dhcp" \
		-drive file=$(DATA_IMAGE),format=raw,if=virtio \
		-netdev user,id=net0,hostfwd=tcp:127.0.0.1:$(HTTP_PORT)-:8080 \
		-device virtio-net-pci,netdev=net0 \
		-nographic -no-reboot

clean:
	rm -rf .build
	cargo clean --manifest-path packages/vibe-init/Cargo.toml
	cargo clean --manifest-path packages/vibe-rt/Cargo.toml
	cargo clean --manifest-path packages/vibe-sh/Cargo.toml
	cargo clean --manifest-path packages/vibe-coreutils/Cargo.toml
	cargo clean --manifest-path packages/vibe-httpd/Cargo.toml
