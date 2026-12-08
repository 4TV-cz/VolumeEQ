KIT     := VolumeEQKit
APP_PKG := VolumeEQ
APP     := build/VolumeEQ.app
BUNDLE_ID := $(shell plutil -extract CFBundleIdentifier raw $(APP_PKG)/Resources/Info.plist)

# With only the Command Line Tools installed, SwiftPM does not find the Swift Testing macro plugin on its own.
CLT_TESTING_PLUGINS := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
TEST_FLAGS := $(if $(wildcard $(CLT_TESTING_PLUGINS)),-Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGINS),)

.PHONY: help build test cli app run release install signing-cert xcodeproj clean

help:
	@echo "make build      Build the engine package and the app (debug)"
	@echo "make test       Run the VolumeEQKit test suite"
	@echo "make cli        Build volumectl (release) → $(KIT)/.build/release/volumectl"
	@echo "make app        Build and sign $(APP) with the shared identity from ../_cert (SIGN_IDENTITY=- for ad-hoc)"
	@echo "make run        Build the bundle, quit a running VolumeEQ and launch the new one"
	@echo "make release    Tests + signed release → release/VolumeEQ-<version>.zip/.dmg + SHA256SUMS (VERSION=x.y.z to bump)"
	@echo "make install    Install build/VolumeEQ.app into /Applications and launch it"
	@echo "make signing-cert  Check the shared code-signing identity (../_cert)"
	@echo "make xcodeproj  Generate VolumeEQ/VolumeEQ.xcodeproj with XcodeGen (needs Xcode + xcodegen)"
	@echo "make clean      Remove build products"

build:
	swift build --package-path $(KIT)
	swift build --package-path $(APP_PKG)

test:
	swift test --package-path $(KIT) $(TEST_FLAGS)
	swift test --package-path $(APP_PKG) $(TEST_FLAGS)

cli:
	swift build --package-path $(KIT) -c release --product volumectl

app:
	./scripts/bundle-app.sh

run: app
	-@osascript -e 'tell application id "$(BUNDLE_ID)" to quit' 2>/dev/null
	open -n $(APP)  # -n: don't hand off to the instance that is still quitting; the new one waits for its lock

release:
	./scripts/release.sh

install:
	./scripts/install-app.sh

signing-cert:
	../_cert/signing-cert.sh check

xcodeproj:
	cd $(APP_PKG) && xcodegen generate

clean:
	rm -rf build release $(KIT)/.build $(APP_PKG)/.build
