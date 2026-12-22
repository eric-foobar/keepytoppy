MODULE_CACHE := $(CURDIR)/.build/module-cache
SPM_FLAGS := --disable-sandbox \
	--cache-path "$(CURDIR)/.build/spm-cache" \
	--config-path "$(CURDIR)/.build/spm-config" \
	--security-path "$(CURDIR)/.build/spm-security" \
	-Xswiftc -module-cache-path -Xswiftc "$(MODULE_CACHE)" \
	-Xbuild-tools-swiftc -module-cache-path -Xbuild-tools-swiftc "$(MODULE_CACHE)"

INSTALL_DIR ?= /Applications

.PHONY: build test app install run clean

build:
	@mkdir -p "$(MODULE_CACHE)" "$(CURDIR)/.build/tmp"
	CLANG_MODULE_CACHE_PATH="$(MODULE_CACHE)" TMPDIR="$(CURDIR)/.build/tmp" swift build $(SPM_FLAGS)

test:
	@mkdir -p "$(MODULE_CACHE)" "$(CURDIR)/.build/tmp"
	CLANG_MODULE_CACHE_PATH="$(MODULE_CACHE)" TMPDIR="$(CURDIR)/.build/tmp" swift test $(SPM_FLAGS)

app:
	chmod +x Scripts/build-app.sh
	./Scripts/build-app.sh release

install: app
	@mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/KeepyToppy.app"
	cp -R "$(CURDIR)/dist/KeepyToppy.app" "$(INSTALL_DIR)/KeepyToppy.app"
	@echo "==> Installed KeepyToppy.app to $(INSTALL_DIR)/KeepyToppy.app"
	@echo "==> Launch with: /usr/bin/open -a \"$(INSTALL_DIR)/KeepyToppy.app\""

run: app
	/usr/bin/open -a "$(CURDIR)/dist/KeepyToppy.app"

clean:
	rm -rf .build dist
