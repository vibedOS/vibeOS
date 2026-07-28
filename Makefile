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
PKG := packages/vibe-pkg/target/x86_64-unknown-linux-gnu/release/vibe-pkg
PKG_BUILDER := packages/vibe-pkg/target/release/vibe-pkg-build
HELLO := packages/vibe-hello/target/x86_64-unknown-linux-gnu/release/vibe-hello
HELLO_PACKAGE := rootfs/var/cache/vibe-pkg/vibe-hello.vpkg
PACKAGE_KEY := keys/vibe-packages.pub
SYSTEM_BASE_IMAGE := $(BUILD)/system-base.ext4
SYSTEM_IMAGE := $(BUILD)/system.ext4
SMOKE_SYSTEM_IMAGE := $(BUILD)/smoke-system.ext4
DATA_IMAGE := $(BUILD)/www.ext4
SMOKE_DATA_IMAGE := $(BUILD)/smoke-www.ext4
SYSTEM_SIZE ?= 128M
JOBS ?= $(shell nproc)
HTTP_PORT ?= 18080
PACKAGE_REPO_PORT ?= 18081
MKFS_EXT4 ?= /usr/sbin/mkfs.ext4

.PHONY: all release fetch packages rootfs system-reset data-reset check smoke run clean

all: release

release: $(BZIMAGE) $(SYSTEM_BASE_IMAGE) $(SYSTEM_IMAGE) $(DATA_IMAGE)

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
	$(MAKE) -C packages/vibe-pkg guest builder
	cd packages/vibe-hello && cargo build --release
	$(PKG_BUILDER) verify $(PACKAGE_KEY) $(HELLO_PACKAGE)

$(INIT): packages
$(VIBE_SH): packages
$(COREUTILS): packages
$(HTTPD): packages
$(PKG): packages
$(PKG_BUILDER): packages
$(HELLO): packages

rootfs: $(INIT) $(VIBE_SH) $(COREUTILS) $(HTTPD) $(PKG)
	rm -rf $(BUILD)/rootfs
	mkdir -p $(BUILD)/rootfs
	cp -a rootfs/. $(BUILD)/rootfs/
	mkdir -p $(BUILD)/rootfs/dev $(BUILD)/rootfs/proc $(BUILD)/rootfs/sys \
		$(BUILD)/rootfs/tmp $(BUILD)/rootfs/bin $(BUILD)/rootfs/sbin \
		$(BUILD)/rootfs/var/lib/vibe-pkg $(BUILD)/rootfs/etc/vibe-pkg
	printf 'http://repo.vibeos:%s\n' '$(PACKAGE_REPO_PORT)' \
		> $(BUILD)/rootfs/etc/vibe-pkg/repository
	install -m 755 $(INIT) $(BUILD)/rootfs/sbin/vibe-init
	install -m 755 $(VIBE_SH) $(BUILD)/rootfs/bin/vibe-sh
	install -m 755 $(COREUTILS) $(BUILD)/rootfs/bin/vibe-coreutils
	install -m 755 $(HTTPD) $(BUILD)/rootfs/sbin/vibe-httpd
	install -m 755 $(PKG) $(BUILD)/rootfs/bin/vibe-pkg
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

$(SYSTEM_BASE_IMAGE): rootfs
	rm -f $@.tmp
	truncate --size $(SYSTEM_SIZE) $@.tmp
	$(MKFS_EXT4) -q -F -L vibe-root -d $(BUILD)/rootfs $@.tmp
	mv $@.tmp $@

$(SYSTEM_IMAGE): | $(SYSTEM_BASE_IMAGE)
	cp $(SYSTEM_BASE_IMAGE) $@

system-reset: $(SYSTEM_BASE_IMAGE)
	cp $(SYSTEM_BASE_IMAGE) $(SYSTEM_IMAGE).tmp
	mv $(SYSTEM_IMAGE).tmp $(SYSTEM_IMAGE)

$(DATA_IMAGE) $(SMOKE_DATA_IMAGE):
	mkdir -p $(BUILD)
	truncate --size 64M $@
	$(MKFS_EXT4) -q -F -L vibe-www -d rootfs/var/www $@

data-reset:
	$(MAKE) -B $(DATA_IMAGE)

check: packages
	cargo test --manifest-path packages/vibe-rt/Cargo.toml
	cargo test --manifest-path packages/vibe-net/Cargo.toml
	! readelf -l $(INIT) | grep -q INTERP
	! readelf -d $(INIT) | grep -q NEEDED
	! readelf -l $(VIBE_SH) | grep -q INTERP
	! readelf -d $(VIBE_SH) | grep -q NEEDED
	test "$$($(VIBE_SH) -c 'echo shell works')" = "shell works"
	$(VIBE_SH) -c help | grep -F "builtins: help clear echo cd uname pid reboot exit"
	$(VIBE_SH) -c help | grep -F "commands: true false whoami vibefetch pwd cat ls mkdir rm vibe-pkg"
	$(VIBE_SH) -c help | grep -F "packages: run vibe-pkg list"
	test "$$($(VIBE_SH) -c clear)" = "$$(printf '\033[2J\033[H')"
	! readelf -l $(COREUTILS) | grep -q INTERP
	! readelf -d $(COREUTILS) | grep -q NEEDED
	test "$$($(COREUTILS) echo coreutils works)" = "coreutils works"
	! readelf -l $(HTTPD) | grep -q INTERP
	! readelf -d $(HTTPD) | grep -q NEEDED
	$(MAKE) -C packages/vibe-pkg check
	! readelf -l $(HELLO) | grep -q INTERP
	! readelf -d $(HELLO) | grep -q NEEDED
	$(PKG_BUILDER) verify $(PACKAGE_KEY) $(HELLO_PACKAGE)

smoke: release check
	@cp $(SYSTEM_BASE_IMAGE) $(SMOKE_SYSTEM_IMAGE); \
	$(MAKE) -B $(SMOKE_DATA_IMAGE); \
	rm -f $(BUILD)/http-response $(BUILD)/http-reboot-response \
		$(BUILD)/http-head $(BUILD)/http-trace $(BUILD)/package-repo.log \
		$(BUILD)/serial-input; \
	python3 -m http.server $(PACKAGE_REPO_PORT) --bind 127.0.0.1 \
		--directory rootfs/var/cache/vibe-pkg > $(BUILD)/package-repo.log 2>&1 & \
	repo_pid=$$!; \
	trap 'kill "$$repo_pid" 2>/dev/null || true' EXIT INT TERM; \
	mkfifo $(BUILD)/serial-input; \
	exec 3<>$(BUILD)/serial-input; \
	set +e; \
	timeout 15s qemu-system-x86_64 \
		-m 256M \
		-kernel $(BZIMAGE) \
		-append "console=ttyS0 root=/dev/vda rootfstype=ext4 rootwait rw init=/sbin/vibe-init panic=1 ip=dhcp quiet" \
		-drive file=$(SMOKE_SYSTEM_IMAGE),format=raw,if=virtio \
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
	printf 'help\nclear\nvibe-pkg install vibe-hello\nvibe-hello\nvibe-pkg list\nvibe-pkg remove vibe-hello\nvibe-pkg upgrade vibe-hello\nvibe-hello\necho root survives > /etc/persisted.txt\nvibe-coreutils echo external works\nuname\nwhoami\nvibefetch\ncd /var/www\npwd\nls\ncat index.html\nmkdir assets\necho persistent works > persisted.txt\necho asset works > assets/status.txt\necho remove me > disposable.txt\nrm disposable.txt\nls\necho first boot complete\nreboot\n' >&3; \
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
	grep -F "commands: true false whoami vibefetch pwd cat ls mkdir rm vibe-pkg" $(BUILD)/serial.log
	grep -F "packages: run vibe-pkg list" $(BUILD)/serial.log
	test $$(grep -F -c "fetching vibe-hello" $(BUILD)/serial.log) -eq 2
	test $$(grep -F -c '"GET /vibe-hello.vpkg HTTP/1.0" 200 -' \
		$(BUILD)/package-repo.log) -eq 2
	test $$(grep -F -c "installed vibe-hello 0.1.0" $(BUILD)/serial.log) -eq 2
	grep -F "removed vibe-hello" $(BUILD)/serial.log
	test $$(grep -F -c "hello from a signed vibeOS package" $(BUILD)/serial.log) -eq 2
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
		-append "console=ttyS0 root=/dev/vda rootfstype=ext4 rootwait rw init=/sbin/vibe-init panic=1 ip=dhcp quiet" \
		-drive file=$(SMOKE_SYSTEM_IMAGE),format=raw,if=virtio \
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
	printf 'cat /etc/persisted.txt\nvibe-pkg list\nvibe-hello\ncat /var/www/persisted.txt\ncat /var/www/assets/status.txt\nls /var/www\n' >&3; \
	set +e; \
	wait $$smoke_pid; \
	smoke_status=$$?; \
	set -e; \
	exec 3>&-; \
	rm -f $(BUILD)/serial-input; \
	test $$smoke_status -eq 124
	grep -F "root survives" $(BUILD)/serial-reboot.log
	grep -F "vibe-hello" $(BUILD)/serial-reboot.log
	grep -F "hello from a signed vibeOS package" $(BUILD)/serial-reboot.log
	grep -F "persistent works" $(BUILD)/serial-reboot.log
	grep -F "asset works" $(BUILD)/serial-reboot.log
	grep -F "persisted.txt" $(BUILD)/serial-reboot.log
	! grep -F "disposable.txt" $(BUILD)/serial-reboot.log
	grep -F "<h1>vibeOS is serving HTTP</h1>" $(BUILD)/http-reboot-response

run: release
	@python3 -m http.server $(PACKAGE_REPO_PORT) --bind 127.0.0.1 \
		--directory rootfs/var/cache/vibe-pkg > $(BUILD)/package-repo.log 2>&1 & \
	repo_pid=$$!; \
	trap 'kill "$$repo_pid" 2>/dev/null || true' EXIT INT TERM; \
	qemu-system-x86_64 \
		-m 256M \
		-kernel $(BZIMAGE) \
		-append "console=ttyS0 root=/dev/vda rootfstype=ext4 rootwait rw init=/sbin/vibe-init panic=1 ip=dhcp" \
		-drive file=$(SYSTEM_IMAGE),format=raw,if=virtio \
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
	cargo clean --manifest-path packages/vibe-net/Cargo.toml
	$(MAKE) -C packages/vibe-pkg clean
	cargo clean --manifest-path packages/vibe-hello/Cargo.toml
