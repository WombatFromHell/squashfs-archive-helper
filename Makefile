PROJECT = squashfs-archive-helper
VERSION = 1.6.16
#
SRC_DIR = src
ASSET_DIR = assets
export TEST_DIR=tests
#
DIST_DIR = dist
BUILD_DIR = $(DIST_DIR)/$(PROJECT)
PKG_DIR = artifact
PKG = $(PROJECT)_$(VERSION)
# Fixed epoch for reproducible builds:
# Default to Jan 1, 1980 00:00:00 UTC (315532800) if not set
SOURCE_DATE_EPOCH ?= 315532800
export SOURCE_DATE_EPOCH

clean:
	rm -rf $(DIST_DIR) $(PKG_DIR)

build: clean
	mkdir -p $(BUILD_DIR)
	install -m 755 $(SRC_DIR)/*.sh $(BUILD_DIR)
	install -m 755 $(ASSET_DIR)/install.sh $(BUILD_DIR)
	install -d -m 755 $(BUILD_DIR)/kio
	install -m 755 $(ASSET_DIR)/kio/*.desktop $(BUILD_DIR)/kio
	# Luciole display names contain spaces, so expand them with find, not a glob.
	install -d -m 755 $(BUILD_DIR)/luciole
	find $(ASSET_DIR)/luciole -mindepth 1 -maxdepth 1 -type f -exec install -m 755 {} $(BUILD_DIR)/luciole/ \;
	install -m 755 $(ASSET_DIR)/luciole-menu.sh $(BUILD_DIR)
	install -m 644 LICENSE README.md $(BUILD_DIR)
	install -d -m 755 $(BUILD_DIR)/squish.yazi
	install -m 644 $(wildcard squish.yazi/*) $(BUILD_DIR)/squish.yazi
	# Stamp the version into the declaration, which is `declare -r VERSION="dev"`
	# in the sources: anchoring on `^VERSION=` never matched, so packages shipped "dev".
	sed -i 's/VERSION="dev"/VERSION="$(VERSION)"/' $(BUILD_DIR)/*.sh
	# Same for the yazi plugin; the grep guard fails the build on a drifted
	# placeholder instead of silently shipping "dev" like the anchoring bug above.
	grep -q 'VERSION = "dev"' $(BUILD_DIR)/squish.yazi/main.lua
	sed -i 's/VERSION = "dev"/VERSION = "$(VERSION)"/' $(BUILD_DIR)/squish.yazi/main.lua
	@echo "Built $(PROJECT) @ $(VERSION) in $(BUILD_DIR)"

install: build
	cd $(BUILD_DIR) && ./install.sh

lint:
	shellcheck ./src/*.sh ./assets/*.sh ./tests/*.bash ./tests/*.bats
	find ./assets/luciole -mindepth 1 -maxdepth 1 -type f -exec shellcheck {} +

format: lint
	shfmt -i 2 -w $(SRC_DIR)/*.sh $(ASSET_DIR)/*.sh $(TEST_DIR)/*.bash $(TEST_DIR)/*.bats
	find ./assets/luciole -mindepth 1 -maxdepth 1 -type f -exec shfmt -i 2 -w {} +
	prettier -w ./*.md ./.github/workflows/*.yml

test:
	bats -p tests/
	if command -v luajit >/dev/null 2>&1; then \
		luajit tests/test_squish_yazi.lua; \
	else \
		echo "luajit not found; skipping squish.yazi tests"; \
	fi

package: build
	rm -rf $(PKG_DIR) && mkdir -p $(PKG_DIR)
	# Normalize timestamps on all dist files for reproducibility
	find $(BUILD_DIR) -type f -exec touch -d "@$(SOURCE_DATE_EPOCH)" {} \;
	# Create reproducible tarball with deterministic timestamps and ownership
	# Archives the PROJECT directory from within DIST_DIR to ensure a top-level folder
	tar --sort=name \
		--mtime="@$(SOURCE_DATE_EPOCH)" \
		--owner=0 --group=0 --numeric-owner \
		-czf $(PKG_DIR)/$(PKG).tar.gz -C $(DIST_DIR) $(PROJECT)
	@echo "Created $(PKG_DIR)/$(PKG).tar.gz"
	cd $(PKG_DIR) && \
		sha256sum $(PKG).tar.gz > $(PKG).tar.gz.sha256 && \
		cat $(PKG).tar.gz.sha256 && \
		sha256sum -c $(PKG).tar.gz.sha256

all: clean build install

.PHONY: clean build install format test package all
.SILENT: clean build install format test package all
