# MultiCast — build helpers.
#   make core-test   C core unit tests + 20-minute two-clock simulation (any OS, no Xcode)
#   make project     generate MultiCast.xcodeproj with XcodeGen
#   make build       Release build via xcodebuild (universal arm64 + x86_64)
#   make test        XCTest suite via xcodebuild
#   make run         build Debug and launch

SCHEME  := MultiCast
DERIVED := build
CONFIG  ?= Release
# Optional: a stable signing identity so macOS privacy permissions survive rebuilds.
SIGNING := $(if $(DEVELOPMENT_TEAM),DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) CODE_SIGN_IDENTITY="Apple Development" CODE_SIGN_STYLE=Automatic,)

.PHONY: all core-test core-sanitize project build test run clean

all: core-test build

core-test:
	$(MAKE) -C Tests/Core test sim

core-sanitize:
	$(MAKE) -C Tests/Core sanitize

project: MultiCast.xcodeproj

MultiCast.xcodeproj: project.yml
	@command -v xcodegen >/dev/null || { echo "Installing XcodeGen with Homebrew…"; brew install xcodegen; }
	xcodegen generate

build: project
	xcodebuild -project MultiCast.xcodeproj -scheme $(SCHEME) -configuration $(CONFIG) \
	  -derivedDataPath $(DERIVED) -destination 'platform=macOS' $(SIGNING) build
	@echo "Built: $(DERIVED)/Build/Products/$(CONFIG)/MultiCast.app"

test: project
	xcodebuild -project MultiCast.xcodeproj -scheme $(SCHEME) -configuration Debug \
	  -derivedDataPath $(DERIVED) -destination 'platform=macOS' $(SIGNING) test

run:
	$(MAKE) build CONFIG=Debug
	open $(DERIVED)/Build/Products/Debug/MultiCast.app

clean:
	rm -rf $(DERIVED) MultiCast.xcodeproj
	$(MAKE) -C Tests/Core clean
