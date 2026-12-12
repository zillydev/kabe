.DEFAULT_GOAL := help
.PHONY: help lint test app package install structure hardware proofs

unexport SWIFTPM_BUILD_DIR

SWIFT := taskpolicy -c utility swift
STRICT := -Xswiftc -warnings-as-errors

help:
	@echo 'Kabe · macOS 26+ · arm64'
	@echo '  make lint   Check Swift formatting and module boundaries'
	@echo '  make test   Run lint, headless Swift tests and signed bundle checks'
	@echo '  make app    Build and verify a local development bundle without installing'
	@echo '  make package  Build build/Kabe.zip without installing'
	@echo '  make install  Install and open a local copy in ~/Applications'
	@echo '  make hardware  Measure isolated 1080p playback on this Mac'
	@echo '  make proofs  Verify guest wallpaper pixels in Tart (30 GB initial download)'

lint: structure
	$(SWIFT) format lint --strict --recursive Package.swift Sources Tests scripts/GuestCover.swift

structure:
	python3 -B scripts/check_structure.py

test: lint
	python3 -B scripts/swift_tests.py $(SWIFT) test $(STRICT)
	$(MAKE) package build/loop.mp4
	python3 -B -m unittest discover -s scripts -v

app: structure
	$(SWIFT) build -c release $(STRICT)
	@bin="$$(swift build -c release --show-bin-path)" && python3 -B scripts/bundle.py "$$bin"

package: app
	python3 -B -c 'from scripts.bundle import package; package()'

install: package
	bash scripts/install.sh build/Kabe.zip

hardware: lint
	@mkdir -p build
	@rm -f build/hardware.json
	KABE_HARDWARE_REPORT="$$PWD/build/hardware.json" $(SWIFT) test -c release $(STRICT) --filter hardwarePlayback
	@cat build/hardware.json && echo

proofs: package build/loop.mp4 build/guest-cover
	uv run --no-project --python 3.13 --with vncdotool==1.3.0 --with 'cryptography<48' python -B scripts/proofs.py

build/loop.mp4: Tests/KabeWallpaperKitTests/MovieFixture.swift
	@mkdir -p build
	swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos26 -warnings-as-errors -D GENERATE_MOVIE $< -o build/generate-movie
	@rm -f build/loop.tmp.mp4
	build/generate-movie build/loop.tmp.mp4
	mv build/loop.tmp.mp4 $@

build/guest-cover: scripts/GuestCover.swift
	@mkdir -p build
	swiftc -swift-version 6 -target arm64-apple-macos26 -warnings-as-errors $< -o $@
