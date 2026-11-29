# Base — common tasks. `make check` is the one to run before committing.

PROJECT   := Base.xcodeproj
SCHEME    := Base
DERIVED   := build
APP       := $(DERIVED)/Build/Products/Debug/Base.app
RELEASE_APP := $(DERIVED)/Build/Products/Release/Base.app
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED)
BUILD_LOG := $(DERIVED)/check.log
# The version people see (Base → About Base). `make dmg VERSION=0.2.0` builds another without editing project.yml;
# the release workflow passes the one it was given.
VERSION   ?= $(shell awk '/MARKETING_VERSION/ { print $$2 }' project.yml)
# What Release builds are signed with: ad hoc by default. The release workflow names its certificate here, so
# every published version has the same identity and macOS keeps the keychain access and permissions across updates.
SIGN_IDENTITY ?= -
# The build number goes up with every commit, so each build people run can be told apart (Base → About Base).
BUILD_NUMBER := $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
INSTALL_DIR := /Applications
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

.PHONY: setup generate cef cef-latest cef-update build run release install dmg icon bench lint lint-fix test check clean clean-all

## Install tools, fetch Chromium, generate the Xcode project and turn on the git hooks.
setup:
	@command -v xcodegen >/dev/null || brew install xcodegen
	@command -v swiftlint >/dev/null || brew install swiftlint
	@command -v cmake >/dev/null || brew install cmake
	@git config core.hooksPath .githooks
	@$(MAKE) --no-print-directory cef
	@$(MAKE) --no-print-directory generate
	@echo "Ready. Hooks: pre-commit runs lint, commit-msg checks messages (AGENTS.md), pre-push runs the tests."

## Fetch the pinned Chromium (CEF) into Vendor/cef: a 140 MB download the first time, nothing after
## that. Every build runs this too; the target is for doing it ahead of time or after a version change.
cef:
	@scripts/fetch-cef.sh

## Print the newest stable Chromium build, to compare with the one pinned in scripts/fetch-cef.sh.
cef-latest:
	@scripts/fetch-cef.sh --latest

## Move Base to the newest stable Chromium: pins it in scripts/fetch-cef.sh and fetches it. Then
## `make check`, `make release`, browse for a minute, and commit scripts/fetch-cef.sh.
cef-update:
	@scripts/fetch-cef.sh --update
	@echo "Next: make check, then make release and browse for a minute before committing scripts/fetch-cef.sh."

## Regenerate Base.xcodeproj from project.yml (needed after adding or removing files). Chromium is fetched first:
## Base links against the framework in Vendor/cef, and Xcode wants it in place before any build step runs, so on a
## fresh checkout its own "Fetch Chromium" step comes too late. When it is there already this takes no time.
generate: cef
	@xcodegen generate --quiet

build: generate
	@$(XCODEBUILD) build -quiet

run: build
	@open $(APP)

## Optimised build with the hardened runtime, for everyday use: build/Build/Products/Release/Base.app
## The signature check covers the Chromium framework and helper apps inside it.
release: generate
	@$(XCODEBUILD) -configuration Release build -quiet CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) MARKETING_VERSION=$(VERSION) \
		CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)"
	@codesign --verify --deep --strict $(RELEASE_APP)
	@echo "Built $(RELEASE_APP) ($(VERSION), build $(BUILD_NUMBER))"
	@scripts/fetch-cef.sh --age

## Build and put Base in /Applications (INSTALL_DIR=~/Applications for just you). An earlier Base
## there goes to the Trash; another app of the same name is left alone, and so is a Base that's running.
install: release
	@if [ -d "$(INSTALL_DIR)/Base.app" ] && \
		[ "$$(defaults read "$(INSTALL_DIR)/Base.app/Contents/Info" CFBundleIdentifier 2>/dev/null)" != "com.abedshaaban.base" ]; then \
		echo "$(INSTALL_DIR)/Base.app is another app; not replacing it."; exit 1; fi
	@if pgrep -qf "$(INSTALL_DIR)/Base.app/Contents/MacOS/Base"; then \
		echo "Base is running from $(INSTALL_DIR). Quit it, then run 'make install' again."; exit 1; fi
	@mkdir -p "$(INSTALL_DIR)"
	@if [ -d "$(INSTALL_DIR)/Base.app" ]; then \
		mv "$(INSTALL_DIR)/Base.app" "$$HOME/.Trash/Base $$(date +%Y-%m-%d\ %H.%M.%S).app"; fi
	@ditto $(RELEASE_APP) "$(INSTALL_DIR)/Base.app"
	@$(LSREGISTER) -f "$(INSTALL_DIR)/Base.app"
	@echo "Installed $(INSTALL_DIR)/Base.app. Tabs, spaces and settings are kept: they live in ~/Library/Application Support/Base."

## A disk image to install from, with Base and a link to Applications: build/Base-<version>.dmg
dmg: release
	@scripts/make-dmg.sh $(RELEASE_APP) $(DERIVED)/Base-$(VERSION).dmg

## Redraw the app icon (Base/Resources/Assets.xcassets) after changing scripts/app-icon.swift.
icon:
	@swift scripts/app-icon.swift

## Compare the Release build with Google Chrome on this Mac: launch time, and memory and idle cost with
## the same pages open (about 12 minutes; both browsers run behind your windows, on empty profiles of
## their own). Options go in ARGS: make bench ARGS="--quick", ARGS="--speedometer", ARGS="--help".
## Build what you want measured first, with `make release`.
bench:
	@scripts/bench/bench.sh $(ARGS)

## Style and safety rules from .swiftlint.yml; any violation fails.
lint:
	@swiftlint lint --strict --quiet

## Apply the automatic fixes SwiftLint knows how to make.
lint-fix:
	@swiftlint lint --fix --quiet

test: generate
	@mkdir -p $(DERIVED)
	@scripts/run-tests.sh $(BUILD_LOG) $(XCODEBUILD) test

## Everything: lint, tests, and no compiler warnings in our own sources.
check: lint test
	@if grep -E "^$(CURDIR)/(Base|BaseTests)/.*warning:" $(BUILD_LOG) | grep -v -i "deprecated" | sort -u | grep . ; then \
		echo "Compiler warnings found (listed above). Fix them before committing."; exit 1; fi
	@echo "All checks passed."

## Remove what was built. Chromium in Vendor/ stays, so the next build doesn't download it again.
clean:
	@rm -rf $(DERIVED) $(PROJECT)

## Also remove the fetched Chromium; the next build downloads it again.
clean-all: clean
	@rm -rf Vendor
