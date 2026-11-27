# Base — common tasks. `make check` is the one to run before committing.

PROJECT   := Base.xcodeproj
SCHEME    := Base
DERIVED   := build
APP       := $(DERIVED)/Build/Products/Debug/Base.app
RELEASE_APP := $(DERIVED)/Build/Products/Release/Base.app
XCODEBUILD := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED)
BUILD_LOG := $(DERIVED)/check.log

.PHONY: setup generate cef cef-latest build run release lint lint-fix test check clean clean-all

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

## Regenerate Base.xcodeproj from project.yml (needed after adding or removing files).
generate:
	@xcodegen generate --quiet

build: generate
	@$(XCODEBUILD) build -quiet

run: build
	@open $(APP)

## Optimised build with the hardened runtime, for everyday use: build/Build/Products/Release/Base.app
## The signature check covers the Chromium framework and helper apps inside it.
release: generate
	@$(XCODEBUILD) -configuration Release build -quiet
	@codesign --verify --deep --strict $(RELEASE_APP)
	@echo "Built $(RELEASE_APP)"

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
