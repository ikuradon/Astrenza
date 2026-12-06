# Developer and CI entry points. CI calls these targets so local and CI commands stay identical.
#
# Override the simulator destination when your machine or CI runner differs:
#   make test DESTINATION='platform=iOS Simulator,name=iPhone 17,OS=26.5'

PROJECT      ?= Astrenza.xcodeproj
SCHEME       ?= Astrenza
DESTINATION  ?= platform=iOS Simulator,name=iPhone 17,OS=26.5
DERIVED_DATA ?= DerivedData
PACKAGE_DIR  ?= Packages/AstrenzaKit
SWIFT_FORMAT ?= xcrun swift-format
SWIFTLINT    ?= swiftlint
# Optional xcresult path for `make test-app`; must not exist yet (xcodebuild refuses to overwrite it).
RESULT_BUNDLE ?=

FORMAT_PATHS := Astrenza AstrenzaTests $(PACKAGE_DIR)/Package.swift $(PACKAGE_DIR)/Sources $(PACKAGE_DIR)/Tests

XCODEBUILD = xcodebuild \
  -project $(PROJECT) \
  -scheme $(SCHEME) \
  -destination '$(DESTINATION)' \
  -derivedDataPath $(DERIVED_DATA) \
  CODE_SIGNING_ALLOWED=NO

.PHONY: format lint build test test-app test-package

format:
	$(SWIFT_FORMAT) format --in-place --recursive $(FORMAT_PATHS)
	$(SWIFTLINT) lint --fix --quiet

lint:
	$(SWIFTLINT) lint --strict --quiet
	$(SWIFT_FORMAT) lint --strict --recursive $(FORMAT_PATHS)

build:
	$(XCODEBUILD) build

test: test-package test-app

test-app:
	$(XCODEBUILD) $(if $(RESULT_BUNDLE),-resultBundlePath '$(RESULT_BUNDLE)') test

test-package:
	cd $(PACKAGE_DIR) && swift test
