#!/usr/bin/env bash
# Runs the timeline row-stability probe in the app on a simulator, without XCTest, and prints the
# report. Real drags and flings need XCUITest and are skipped here (see AstrenzaUITests).
#
# Environment (all optional):
#   DEVICE       simulator UDID (or DESTINATION='platform=iOS Simulator,id=...' or name=...,OS=...)
#   IMPL         naive | collection | swiftUI | swiftUIList      (default naive)
#   SEEDS        1-20 | 1,4,7                                    (default 1-20)
#   SCENARIO     full | staticOnly                               (default full)
#   TIME_SCALE   multiplies delays and durations                 (default 1)
#   FAULT        transient:2 | permanent:1.5 | permanent:0.5     (default none; @fling needs XCUITest)
#   PHASES       comma-separated phase kinds to run              (default all)
#   EXPECT       pass | fail: exit status expectation            (default pass)
#   REPORT_DIR   copy the report JSON files here                 (default none)
#   APP          path to the built Astrenza.app (default DerivedData Debug-iphonesimulator)
#   TIMEOUT      seconds per launch                              (default 1800)
#   EXTRA_ARGS   more launch arguments, e.g. "-TimelineDumpSamples YES"
#   STRICT       1: judge the reports with the strict candidate gate (spike-report.py --strict-candidate);
#                without XCUITest the real drags and flings are skipped, so a strict run here never passes
set -euo pipefail

IMPL=${IMPL:-naive}
SEEDS=${SEEDS:-1-20}
SCENARIO=${SCENARIO:-full}
TIME_SCALE=${TIME_SCALE:-1}
EXPECT=${EXPECT:-pass}
TIMEOUT=${TIMEOUT:-1800}
APP=${APP:-DerivedData/Build/Products/Debug-iphonesimulator/Astrenza.app}
BUNDLE_ID=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")
if [[ -z "${DEVICE:-}" && "${DESTINATION:-}" == *id=* ]]; then
  DEVICE=${DESTINATION##*id=}
  DEVICE=${DEVICE%%,*}
elif [[ -z "${DEVICE:-}" && "${DESTINATION:-}" == *name=* ]]; then
  # platform=iOS Simulator,name=<name>[,OS=<version>]: the first available matching device.
  DEVICE=$(xcrun simctl list -j devices available | python3 -c '
import json, sys
fields = dict(part.split("=", 1) for part in sys.argv[1].split(",") if "=" in part)
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = runtime.rsplit("iOS-", 1)[-1].replace("-", ".")
    if "OS" in fields and version != fields["OS"]:
        continue
    for device in devices:
        if device["name"] == fields.get("name"):
            print(device["udid"])
            sys.exit(0)
' "$DESTINATION")
fi
: "${DEVICE:?set DEVICE to a simulator UDID or DESTINATION to platform=iOS Simulator,id=<UDID>}"

xcrun simctl boot "$DEVICE" 2>/dev/null || true
xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl install "$DEVICE" "$APP"
xcrun simctl terminate "$DEVICE" "$BUNDLE_ID" 2>/dev/null || true
DATA=$(xcrun simctl get_app_container "$DEVICE" "$BUNDLE_ID" data)
NAME="probe-${IMPL}-${SCENARIO}"
rm -f "$DATA/Documents/$NAME.json"

args=(-TimelineSpike YES -TimelineImplementation "$IMPL" -TimelineSeeds "$SEEDS" -TimelineScenario "$SCENARIO"
  -TimelineTimeScale "$TIME_SCALE")
[[ -n "${FAULT:-}" ]] && args+=(-TimelineFault "$FAULT")
[[ -n "${PHASES:-}" ]] && args+=(-TimelinePhases "$PHASES")
# shellcheck disable=SC2206
[[ -n "${EXTRA_ARGS:-}" ]] && args+=($EXTRA_ARGS)

# Waits until the report file says done or awaitingRelaunch; prints the state.
wait_report() {
  local file=$1 start=$SECONDS state=""
  while ((SECONDS - start < TIMEOUT)); do
    if [[ -f "$file" ]]; then
      state=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["state"])' "$file" 2>/dev/null || true)
      if [[ "$state" == done || "$state" == awaitingRelaunch ]]; then
        echo "$state"
        return 0
      fi
    fi
    sleep 2
  done
  echo timeout
}

started=$SECONDS
xcrun simctl launch "$DEVICE" "$BUNDLE_ID" "${args[@]}" -TimelineReportName "$NAME" >/dev/null
state=$(wait_report "$DATA/Documents/$NAME.json")
reports=("$DATA/Documents/$NAME.json")
if [[ "$state" == awaitingRelaunch ]]; then
  # Cold restore: one launch per seed, so each seed is restored right after a cold launch.
  for seed in $(python3 -c 'import json,sys; print(" ".join(str(s) for s in json.load(open(sys.argv[1]))["plannedSeeds"]))' \
    "$DATA/Documents/$NAME.json"); do
    xcrun simctl terminate "$DEVICE" "$BUNDLE_ID" 2>/dev/null || true
    rm -f "$DATA/Documents/$NAME-restore-$seed.json"
    xcrun simctl launch "$DEVICE" "$BUNDLE_ID" "${args[@]}" -TimelineSeeds "$seed" -TimelineRestore YES \
      -TimelineReportName "$NAME-restore-$seed" >/dev/null
    state=$(wait_report "$DATA/Documents/$NAME-restore-$seed.json")
    reports+=("$DATA/Documents/$NAME-restore-$seed.json")
    [[ "$state" == timeout ]] && break
  done
fi
xcrun simctl terminate "$DEVICE" "$BUNDLE_ID" 2>/dev/null || true
echo "wall time: $((SECONDS - started)) s"
if [[ "$state" == timeout ]]; then
  echo "probe did not finish within ${TIMEOUT} s" >&2
  exit 2
fi
if [[ -n "${REPORT_DIR:-}" ]]; then
  mkdir -p "$REPORT_DIR"
  cp "${reports[@]}" "$REPORT_DIR"/
fi

# bash 3.2 (macOS) treats "${array[@]}" of an empty array as unbound under set -u: branch instead.
if [[ "${STRICT:-}" == 1 ]]; then
  python3 "$(dirname "$0")/spike-report.py" --expect "$EXPECT" --strict-candidate "$IMPL" --seeds "$SEEDS" \
    "${reports[@]}"
else
  python3 "$(dirname "$0")/spike-report.py" --expect "$EXPECT" "${reports[@]}"
fi
