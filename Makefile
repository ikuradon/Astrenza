# Developer and CI entry points. CI calls these targets so local and CI commands stay identical.
#
# Override the simulator destination when your machine or CI runner differs:
#   make test DESTINATION='platform=iOS Simulator,name=iPhone 17,OS=27.3'

PROJECT      ?= Astrenza.xcodeproj
SCHEME       ?= Astrenza
DESTINATION  ?= platform=iOS Simulator,name=iPhone 17,OS=27.3
DERIVED_DATA ?= DerivedData
PACKAGE_DIR  ?= Packages/AstrenzaKit
SWIFT_FORMAT ?= xcrun swift-format
SWIFTLINT    ?= swiftlint
# Optional xcresult path for `make test-app`; must not exist yet (xcodebuild refuses to overwrite it).
RESULT_BUNDLE ?=
# The xcodebuild action of `make test-app`: `test`, or `build-for-testing` once and then `test-without-building`
# (the local gate on two simulators).
TEST_ACTION ?= test
# Optional test filter for `make test-app`: one test identifier or a space-separated list, each passed as its own
# -only-testing, e.g. TEST_ONLY=AstrenzaUITests/TimelineProbeUITests.
TEST_ONLY ?=
# Optional test exclusion for `make test-app`, one identifier or a space-separated list, each passed as its own
# -skip-testing, e.g. TEST_SKIP=AstrenzaUITests/TimelineCandidateUITests.
TEST_SKIP ?=

# Timeline row-stability spike (plan 4.5 d). `make spike-probe` runs the anchor probe in the app on a
# simulator without XCTest (real drags and flings are skipped); the UI tests read the TIMELINE_*
# variables below (passed to the test runner with the TEST_RUNNER_ prefix).
IMPL       ?= naive
SEEDS      ?= 1-20
SCENARIO   ?= full
TIME_SCALE ?= 1
FAULT      ?=
EXPECT     ?= pass
TIMELINE_ENV := $(foreach var,TIMELINE_IMPL TIMELINE_SEEDS TIMELINE_SCENARIO TIMELINE_TIME_SCALE \
  TIMELINE_NEGATIVE_SEEDS TIMELINE_STATIC_SEEDS TIMELINE_RESTORE_SEEDS TIMELINE_FAULT_SEEDS TIMELINE_FAULTS \
  TIMELINE_HITCH_RETRIES TIMELINE_COLLECTION_MUTANT TIMELINE_GROWTH_DURING_MOMENTUM TIMELINE_WRONG_PICK_SEEDS \
  PROBE_REPORT_DIR,\
  $(if $($(var)),TEST_RUNNER_$(var)='$($(var))'))

FORMAT_PATHS := Astrenza AstrenzaTests AstrenzaUITests NotificationService $(PACKAGE_DIR)/Package.swift \
  $(PACKAGE_DIR)/Sources $(PACKAGE_DIR)/Tests

# Simulator builds are signed ad hoc: without it the app has no identity and the Keychain answers it
# errSecMissingEntitlement. It takes no certificate, no account and no team; the empty DEVELOPMENT_TEAM leaves out the
# one a Config/Local.xcconfig may name. Device builds made here stay unsigned: Xcode signs those.
SIGNING = $(if $(findstring Simulator,$(DESTINATION)),CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=,CODE_SIGNING_ALLOWED=NO)

XCODEBUILD = xcodebuild \
  -project $(PROJECT) \
  -scheme $(SCHEME) \
  -destination '$(DESTINATION)' \
  -derivedDataPath $(DERIVED_DATA) \
  $(SIGNING)

.PHONY: format lint build strings test test-app test-ui test-package test-scripts spike-probe gate-local probe-relays probe-sync \
  check-release-symbols

format:
	$(SWIFT_FORMAT) format --in-place --recursive $(FORMAT_PATHS)
	$(SWIFTLINT) lint --fix --quiet

lint:
	$(SWIFTLINT) lint --strict --quiet
	$(SWIFT_FORMAT) lint --strict --recursive $(FORMAT_PATHS)

build:
	$(XCODEBUILD) build

# The texts the last build found in the app go into its String Catalog (docs/localisation.md), as Xcode does after a
# build of its own. The package's texts are written there by hand.
strings:
	find '$(DERIVED_DATA)/Build/Intermediates.noindex/Astrenza.build/Debug-iphonesimulator/Astrenza.build' \
	  -name '*.stringsdata' -exec printf '%s\0' --stringsdata {} \; | \
	  xargs -0 xcrun xcstringstool sync Astrenza/Localizable.xcstrings

test: test-package test-app

# The debug timeline harness (the world loop, the fake relays, the throwaway-key test signer; decision 0002, M2b-6b) is
# linked by the test bundles only (AstrenzaTests, AstrenzaUITests), never the app target, and the app's spike harness,
# probe and home replay are compiled into Debug builds only. This builds Release, then searches the Release app bundle
# and its link file lists for the four module names and the harness names and fails closed when it cannot inspect
# them in full; a pass means it finds no artifact that names them. The platform follows
# DESTINATION (a simulator, or a device such as DESTINATION='generic/platform=iOS'). The bundle and the targets' build
# directories are removed first, so a build that puts them elsewhere fails the check instead of passing a stale
# artifact.
RELEASE_PLATFORM = $(if $(findstring Simulator,$(DESTINATION)),iphonesimulator,iphoneos)
RELEASE_APP = $(DERIVED_DATA)/Build/Products/Release-$(RELEASE_PLATFORM)/Astrenza.app
RELEASE_TARGETS = $(DERIVED_DATA)/Build/Intermediates.noindex/Astrenza.build/Release-$(RELEASE_PLATFORM)
# Of the app and of the notification extension inside it.
RELEASE_BUILDS = '$(RELEASE_TARGETS)/Astrenza.build' '$(RELEASE_TARGETS)/NotificationService.build'

# Unsigned: the check reads what the compiler and the linker put into the app.
check-release-symbols: SIGNING = CODE_SIGNING_ALLOWED=NO
check-release-symbols:
	rm -rf '$(RELEASE_APP)' $(RELEASE_BUILDS)
	$(XCODEBUILD) -configuration Release build
	python3 scripts/check_release_symbols.py '$(RELEASE_APP)' $(RELEASE_BUILDS)

# UI tests drive one simulator and read the app's container afterwards, so tests run serially.
# $(call APP_TESTS,<only-testing list>,<skip-testing list>)
APP_TESTS = env $(TIMELINE_ENV) $(XCODEBUILD) -parallel-testing-enabled NO \
  $(if $(RESULT_BUNDLE),-resultBundlePath '$(RESULT_BUNDLE)') $(foreach test,$(1),-only-testing:$(test)) \
  $(foreach test,$(2),-skip-testing:$(test)) $(TEST_ACTION)

test-app:
	$(call APP_TESTS,$(TEST_ONLY),$(TEST_SKIP))

# The app unit tests (AstrenzaTests) in shards, one runner each on GitHub. `container` and `workloads` hold the slow
# timeline suites (TIMELINE_SUITES, below), some 20 minutes each there; GitHub leaves them out where a pull request into
# another branch touches nothing they guard (scripts/ci_changes.py). `rest` runs AstrenzaTests without them, so a new
# suite lands there and only SHARD_NEEDS_VIDEO is left out. The shard sets TEST_ONLY and TEST_SKIP itself and ignores
# them. ProfileLayoutTests stays in `rest`: it takes a minute and a half, and no other suite compares the heights it does.
#   make test-app-shard SHARD=container|workloads|rest
SHARD ?=
SHARD_CONTAINER := AstrenzaTests/ContainerSimulationTests AstrenzaTests/GapBatchMixTests \
  AstrenzaTests/GapLoadSweepTests AstrenzaTests/TimelineRowLayoutPolicyTests
SHARD_WORKLOADS := AstrenzaTests/HomeWorkloadTests AstrenzaTests/ProfileWorkloadTests AstrenzaTests/HomeReplayTests \
  AstrenzaTests/HomeReplayGapTests
SHARDS := container workloads rest
SHARD_ONLY_container := $(SHARD_CONTAINER)
SHARD_ONLY_workloads := $(SHARD_WORKLOADS)
SHARD_ONLY_rest      := AstrenzaTests
# In no shard: on GitHub's virtual Macs the first test with a video waited until the job was stopped. `make check` runs
# them.
SHARD_NEEDS_VIDEO    := AstrenzaTests/MediaViewerTests
SHARD_SKIP_rest      := $(SHARD_CONTAINER) $(SHARD_WORKLOADS) $(SHARD_NEEDS_VIDEO)
SHARD_CHECK = $(if $(and $(filter 1,$(words $(SHARD))),$(filter $(SHARD),$(SHARDS))),,$(error SHARD must be one of: $(SHARDS)))

.PHONY: test-app-shard
test-app-shard:
	$(SHARD_CHECK)$(call APP_TESTS,$(SHARD_ONLY_$(SHARD)),$(SHARD_SKIP_$(SHARD)))

# The app unit test suites that drive the timeline container frame by frame or measure its synthetic rows: the container
# simulation, the gap load sweep, the gap batch mixes, the home and profile workloads, the row layouts and the two home
# replays. They take most of an app test run. `make test-timeline` runs only them, and `make check` runs the rest of
# AstrenzaTests.
TIMELINE_SUITES := $(SHARD_CONTAINER) $(SHARD_WORKLOADS)

# A quicker local loop while working: lint, then the package tests, then the app unit tests without TIMELINE_SUITES
# (in that order; it stops at the first failure). `make check` and `make test-timeline` together cover every app unit
# test. GitHub runs them all, except the checks of the test tools (below), for a pull request into main and a push to it.
# Prerequisites rather than nested make calls, so a dry run (`make -n check`) prints the commands without running any.
.PHONY: check test-timeline
check: TEST_ONLY := AstrenzaTests
check: TEST_SKIP := $(TIMELINE_SUITES)
check: lint test-package test-app

# TIMELINE_TOOL_CHECKS also runs the tests that check these suites' own tools (`checksTheTestTools`), which CI leaves
# out. xcodebuild passes it on without the prefix.
test-timeline: export TEST_RUNNER_TIMELINE_TOOL_CHECKS := 1
test-timeline:
	$(call APP_TESTS,$(TIMELINE_SUITES),)

# The app tests on the iOS version and iPhone model CI tests on, to reproduce locally a failure that only CI's text
# layout shows. CI takes the iPhone 17 on the newest iOS 27 runtime of its runner image that has one
# (.github/scripts/pick-simulator.sh); the model and version here are what it picks. This uses an existing simulator
# of that model and version and fails, printing the command that creates one, when there is none: a device created on
# every run would pile up. Without TEST_ONLY it runs AstrenzaTests.
#   make test-app-ci-runtime TEST_ONLY=AstrenzaTests/HomeWorkloadTests
CI_SIMULATOR_MODEL ?= iPhone 17
CI_SIMULATOR_OS    ?= 27.2
CI_DESTINATION = $(shell python3 scripts/ci_simulator.py '$(CI_SIMULATOR_MODEL)' '$(CI_SIMULATOR_OS)')

.PHONY: test-app-ci-runtime
# `override`: a DESTINATION given on the command line would otherwise win over the target's own and run the tests on
# another runtime, which would look like a pass on CI's.
test-app-ci-runtime: override DESTINATION = $(CI_DESTINATION)
test-app-ci-runtime:
	$(if $(DESTINATION),,$(error No $(CI_SIMULATOR_MODEL) simulator on iOS $(CI_SIMULATOR_OS); see above))$(call \
	  APP_TESTS,$(or $(TEST_ONLY),AstrenzaTests),$(TEST_SKIP))

# Resolves the app's package dependencies the way the build and test actions do: the same resolver, SwiftPM's shared
# repository cache and DERIVED_DATA's checkouts. Run on its own, a failed fetch can be retried before a test run.
.PHONY: resolve-packages
resolve-packages:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED_DATA) -resolvePackageDependencies

test-ui:
	$(MAKE) test-app TEST_ONLY=AstrenzaUITests

# A short round through the whole app before a pull request, some six minutes: the screen tests that open every tab and
# the places where a break hurts most. All of them (`make test-ui`, about an hour) run once a day on the newest branch.
# None here takes longer than a minute, and a new one takes the place of another: a private key opens an account, Home at
# the place that was read, new posts above it, a post's page, a reaction, a repost, a post with pictures, a message, the
# search, the own profile, a notification, the pages of the settings, Home in Japanese, and a profile at a large text
# size.
SMOKE_TESTS := $(addprefix AstrenzaUITests/, \
  WritingUITests/testAPrivateKeyOpensAnAccountThatCanWrite \
  HomeTimelineUITests/testARelaunchRestoresTheReadingPosition \
  HomeTimelineUITests/testHomeShowsTheTimelineAndARefreshBringsNewPosts \
  PostDetailUITests/testAPostOpensFromHomeWithItsConversationAndGoesBack \
  PostActionsUITests/testTheHeartFillsAndIsTakenBack \
  PostActionsUITests/testARepostAsksOnceAndIsTakenBack \
  ComposerPicturesUITests/testAPostWithPicturesAsksForAServerOnceAndShowsThem \
  MessagesUITests/testMessagesWithARemoteSigner \
  SearchUITests/testWordsFindPeopleAndPostsHereThenOnRelays \
  ProfileUITests/testTheProfileTabShowsTheAccountsProfileAndKeepsItsPlace \
  AlertsUITests/testANotificationOpensThePostOfItsAccount \
  SettingsPagesUITests/testThePages \
  JapaneseUITests/testARelaysQuestionSpeaksJapanese \
  PinnedPostsUITests/testPinsAndPlanetsInTheDarkWithLargeText)

.PHONY: test-smoke
test-smoke:
	$(call APP_TESTS,$(SMOKE_TESTS),)

spike-probe: build
	DESTINATION='$(DESTINATION)' IMPL='$(IMPL)' SEEDS='$(SEEDS)' SCENARIO='$(SCENARIO)' TIME_SCALE='$(TIME_SCALE)' \
	  FAULT='$(FAULT)' EXPECT='$(EXPECT)' APP='$(DERIVED_DATA)/Build/Products/Debug-iphonesimulator/Astrenza.app' \
	  scripts/spike-probe.sh

test-package:
	cd $(PACKAGE_DIR) && ASTRENZA_WARNINGS_AS_ERRORS=1 swift test

# The live timeline gate, run locally before a pull request on the simulator in DESTINATION (not a CI check:
# the seeded probe depends on the machine's frame timing). The synthetic mode: the candidate gate UI test over
# GATE_SEEDS with a cold restore per seed, the strict checker on its reports and the probe UI tests (negative
# control, static scenario, fault matrix, restore control). The real-data mode: the home replay UI test over
# GATE_SEEDS (each seed's world-loop trace replayed into the home timeline) and the strict checker on its report.
# GATE_MODE picks synthetic, real or both (the default); either way the smoothness soak smoke check runs too.
# Prints a markdown summary for the pull request body (also in GATE_DIR/summary.md); fails when any step failed.
# With GATE_DESTINATION_B, a second simulator (both given by id), the app is built once and the steps are split over
# the two by step: probe and soak on DESTINATION, the candidate, home and strict steps on GATE_DESTINATION_B, at the
# same time, without building; one GATE_DIR, one summary. Two simulators take most of the memory of an 18 GB
# machine: run nothing else heavy during the gate. See scripts/gate-local.sh.
#   make gate-local DESTINATION='platform=iOS Simulator,id=<UDID>'
#   make gate-local DESTINATION='platform=iOS Simulator,id=<A>' GATE_DESTINATION_B='platform=iOS Simulator,id=<B>'
GATE_DESTINATION_B ?=
GATE_MODE  ?= both
GATE_IMPL  ?= collection
GATE_SEEDS ?= 1-20
GATE_DIR   ?= $(DERIVED_DATA)/LocalGate

gate-local:
	DESTINATION='$(DESTINATION)' DESTINATION_B='$(GATE_DESTINATION_B)' GATE_MODE='$(GATE_MODE)' IMPL='$(GATE_IMPL)' \
	  SEEDS='$(GATE_SEEDS)' GATE_DIR='$(GATE_DIR)' DERIVED_DATA='$(DERIVED_DATA)' MAKE='$(MAKE)' scripts/gate-local.sh

# The live relay probe (decision 0002, R10; local tier only, never a CI check: it needs the network and real relays
# come and go). Opens one read-only connection to each bootstrap relay with the RelayPool transport and NIP-11
# fetcher: NIP-11, open, one REQ matching nothing answered by EOSE, ping and close. Prints relay names, pass or fail
# and timings only; writes no file; fails when any relay fails.
#   make probe-relays RELAYS='wss://relay.example.com'   (other relays)
RELAYS ?=

probe-relays:
	cd $(PACKAGE_DIR) && swift run relay-probe $(RELAYS)

# The live sync probe (decision 0002, R10; local tier only, never a CI check). Runs the Sync shell for one read-only
# account on the bootstrap relays without purplepag.es and an in-memory store: discovery, then the home sync until every
# planned relay reported its resume (or 90 s). No key, no AUTH, no write, no file. Prints aggregates only: route
# sources, plan size, covered share, events per relay (relays other than the bootstrap ones numbered), gaps, timings.
# The account comes from the environment and is never printed or committed:
#   PROBE_ACCOUNT='<npub or name@domain>' make probe-sync
probe-sync:
	@test -n "$$PROBE_ACCOUNT" || { echo "set PROBE_ACCOUNT to an npub, nprofile or NIP-05 address"; exit 1; }
	cd $(PACKAGE_DIR) && swift run sync-probe

# The strict candidate checker against its fixtures (a complete run passes, weaker reports fail), and the R12 scrub
# check of committed test data (scripts/scrub_fixtures.py; a sample of non-synthetic data must fail).
test-scripts:
	python3 -m unittest discover -s scripts/tests
