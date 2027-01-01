#!/usr/bin/env bash
# The live timeline gate, run locally before a pull request (`make gate-local`): the seeded anchor probe
# depends on the simulator's frame timing, so it is not a CI check. On the simulator in $DESTINATION, in
# order (every step runs even when an earlier one failed), in the synthetic mode:
#   candidate  TimelineCandidateUITests: every seed through the full scenario, then a cold restore per seed
#   strict     the strict checker on the candidate's reports (spike-report.py --strict-candidate)
#   probe      TimelineProbeUITests: negative control, static scenario, fault matrix, restore control
# in the real-data mode (decision 0002, M2b-6b part 2):
#   home         HomeReplayUITests: every seed's world-loop trace replayed into the home timeline
#   home-strict  the strict checker on its report (spike-report.py --strict-home)
# and in either mode:
#   soak       TimelineSmoothnessUITests: the smoothness soak smoke check
# An inconclusive drag or fling is repeated and a failure never (the harness's rule, `InteractionAttempts`): at
# most 3 attempts count, an attempt inconclusive for a touch gap before the lift does not, at most 6 in all; no
# extra hitch-window retries. A late UIKit pan begin is inconclusive only when its conditions hold, and more than
# one in the run fails it (decision 0002; the summary exits 1). Reports, logs, result bundles and the collection list's diagnostics go to
# $GATE_DIR; the markdown summary for the pull request body is printed at the end and kept in
# $GATE_DIR/summary.md. Exits non-zero when a step failed.
#
# With DESTINATION_B, a second simulator, the steps are split over the two simulators by step, not by seed. The app
# is built once for testing on DESTINATION (`make test-app TEST_ACTION=build-for-testing`; a failure stops the gate
# before any step), then two lanes run at the same time, each in the order above and without building
# (TEST_ACTION=test-without-building): lane A on DESTINATION runs probe and soak, lane B on DESTINATION_B
# candidate, strict, home and home-strict, as the mode selects them. By step, because the probe cannot be split by
# seed (it is the longest step; a split by seed would run it on both simulators) and the candidate and home reports
# stay whole, so nothing is merged but steps.tsv, which lists the steps in the order above (a step a lane did not
# record, as "no result"). Each lane's diagnostics go to diagnostics/A or diagnostics/B. An interrupt or a termination
# stops the build or both lanes with their current steps and exits non-zero without a summary. Both destinations
# must be `id=` simulators, and different ones. Two simulators use up memory, not CPU (about 17 of 18 GB in use, with
# some swapping): run nothing else heavy during the gate.
#
# Environment: DESTINATION (required), DESTINATION_B (optional, see above), GATE_MODE (synthetic, real or both;
# default both), IMPL (default collection), SEEDS (default 1-20), GATE_DIR (default DerivedData/LocalGate), MAKE
# (default make), DERIVED_DATA (passed to make when set), GATE_GROWTH_DURING_MOMENTUM (set: a measurement, not a
# gate: content growth applies during a momentum instead of waiting, `TimelineGrowthDuringMomentum`; the summary
# says so).
set -uo pipefail

destination=${DESTINATION:?set DESTINATION, e.g. platform=iOS Simulator,id=<UDID>}
mode=${GATE_MODE:-both}
case $mode in
synthetic | real | both) ;;
*)
  echo "GATE_MODE must be synthetic, real or both (got $mode)" >&2
  exit 2
  ;;
esac
destination_b=${DESTINATION_B:-}
simulator_id() {
  local udid=${1##*id=}
  echo "${udid%%,*}"
}
if [[ -n $destination_b ]]; then
  for candidate_destination in "$destination" "$destination_b"; do
    if [[ $candidate_destination != *"platform=iOS Simulator"* || $candidate_destination != *id=* ||
      -z $(simulator_id "$candidate_destination") ]]; then
      echo "DESTINATION and DESTINATION_B must both be simulators given by id" \
        "(platform=iOS Simulator,id=<UDID>; got $candidate_destination)" >&2
      exit 2
    fi
  done
  if [[ $(simulator_id "$destination") == "$(simulator_id "$destination_b")" ]]; then
    echo "DESTINATION and DESTINATION_B must be two different simulators" >&2
    exit 2
  fi
fi
implementation=${IMPL:-collection}
seeds=${SEEDS:-1-20}
out=${GATE_DIR:-DerivedData/LocalGate}
growth_during_momentum=${GATE_GROWTH_DURING_MOMENTUM:-}
make_command=${MAKE:-make}
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
[[ $out == /* ]] || out="$root/$out"

# Only the settings below reach the test runner (no hitch retries, no mutant, no other knob from the shell or
# from the calling make's command line).
while IFS= read -r variable; do unset "$variable"; done < <(compgen -e | grep -E '^(TEST_RUNNER_|TIMELINE_)')
unset MAKEFLAGS MFLAGS MAKEOVERRIDES TEST_ACTION

rm -rf "$out"
mkdir -p "$out/logs" "$out/candidate" "$out/probe" "$out/home" "$out/soak"
: >"$out/steps.tsv"
failed=0
# Where a step records its result, which simulator app_test runs on and its test action: set per lane on two
# simulators.
steps_file="$out/steps.tsv"
step_destination=$destination
test_action=

run() {
  local name=$1
  shift
  echo "== $name: $*"
  "$@" >"$out/logs/$name.log" 2>&1
  local code=$?
  printf '%s\t%s\n' "$name" "$code" >>"$steps_file"
  grep -E 'Test Suite .* (passed|failed)|Executed [0-9]+ tests?|^overall:|\*\* TEST (SUCCEEDED|FAILED) \*\*' \
    "$out/logs/$name.log" | tail -n 4
  echo "== $name: exit $code"
  ((code == 0)) || failed=1
}

app_test() {
  local name=$1 filter=$2
  shift 2
  run "$name" "$make_command" test-app DESTINATION="$step_destination" ${DERIVED_DATA:+DERIVED_DATA="$DERIVED_DATA"} \
    TEST_ONLY="$filter" TIMELINE_IMPL="$implementation" PROBE_REPORT_DIR="$out/$name" \
    RESULT_BUNDLE="$out/$name.xcresult" ${growth_during_momentum:+TIMELINE_GROWTH_DURING_MOMENTUM=1} \
    ${test_action:+TEST_ACTION="$test_action"} "$@"
}

run_step() {
  case $1 in
  candidate) app_test candidate AstrenzaUITests/TimelineCandidateUITests TIMELINE_SEEDS="$seeds" ;;
  strict)
    shopt -s nullglob
    local reports=("$out/candidate/uitest-probe-$implementation.json" "$out/candidate/uitest-restore-$implementation-"*.json)
    shopt -u nullglob
    run strict python3 scripts/spike-report.py --strict-candidate "$implementation" --seeds "$seeds" "${reports[@]}"
    ;;
  probe) app_test probe AstrenzaUITests/TimelineProbeUITests ;;
  home) app_test home AstrenzaUITests/HomeReplayUITests TIMELINE_SEEDS="$seeds" ;;
  home-strict)
    run home-strict python3 scripts/spike-report.py --strict-home --seeds "$seeds" "$out/home/uitest-home-replay.json"
    ;;
  soak) app_test soak AstrenzaUITests/TimelineSmoothnessUITests ;;
  esac
}

# The steps in the order they always run in (and steps.tsv lists them in), and the lane each takes on two simulators.
steps=()
summary_modes=()
if [[ $mode != real ]]; then
  steps+=(candidate strict probe)
  summary_modes+=(--candidate "$out/candidate" --reports "$out/probe")
fi
if [[ $mode != synthetic ]]; then
  steps+=(home home-strict)
  summary_modes+=(--home "$out/home")
fi
steps+=(soak)
lane_of() {
  case $1 in
  probe | soak) echo A ;;
  *) echo B ;;
  esac
}

# The collection list's diagnostics logs stay in the app's data container (on an id= destination).
copy_diagnostics() {
  local destination=$1 directory=$2 udid data bundle_id
  udid=$(simulator_id "$destination")
  # The Debug app's, as the project makes it.
  bundle_id=$(sed -n 's/^ASTRENZA_BUNDLE_ID *= *//p' Config/Signing.xcconfig Config/Local.xcconfig 2>/dev/null | tail -1).dev
  if [[ $destination == *id=* ]] && data=$(xcrun simctl get_app_container "$udid" "$bundle_id" data 2>/dev/null); then
    mkdir -p "$directory"
    cp "$data"/Documents/*diagnostics*.json "$directory"/ 2>/dev/null || true
  fi
}

split_options=()
if [[ -z $destination_b ]]; then
  for step in "${steps[@]}"; do run_step "$step"; done
  copy_diagnostics "$destination" "$out/diagnostics"
else
  lane_a=() lane_b=()
  for step in "${steps[@]}"; do
    if [[ $(lane_of "$step") == A ]]; then lane_a+=("$step"); else lane_b+=("$step"); fi
  done
  # An interrupt or a termination stops the build or both lanes with their current steps, so no later step starts
  # and no lane keeps writing into GATE_DIR. Background jobs of a script ignore SIGINT, so Ctrl-C reaches only this
  # shell; it stops its own jobs' process trees, not its process group, which may hold the caller.
  pids=()
  # shellcheck disable=SC2329 # called from the traps below
  stop_tree() {
    local pid=$1 child
    kill -STOP "$pid" 2>/dev/null || return 0
    for child in $(pgrep -P "$pid"); do stop_tree "$child"; done
    kill -TERM "$pid" 2>/dev/null
    kill -CONT "$pid" 2>/dev/null
  }
  # shellcheck disable=SC2329 # called from the traps below
  interrupted() {
    trap '' INT TERM HUP
    echo "== interrupted: stopping the build or both lanes with their steps; no later step runs, no summary" >&2
    local pid
    for pid in ${pids[@]+"${pids[@]}"}; do stop_tree "$pid"; done
    wait
    exit "$1"
  }
  trap 'interrupted 130' INT
  trap 'interrupted 143' TERM
  trap 'interrupted 129' HUP

  # Built once, so the lanes share one build and never build at the same time in one DerivedData.
  echo "== build-for-testing: on $destination"
  "$make_command" test-app DESTINATION="$destination" ${DERIVED_DATA:+DERIVED_DATA="$DERIVED_DATA"} \
    TEST_ACTION=build-for-testing >"$out/logs/build-for-testing.log" 2>&1 &
  pids=($!)
  wait "${pids[0]}"
  code=$?
  if ((code != 0)); then
    tail -n 20 "$out/logs/build-for-testing.log"
    echo "== build-for-testing: exit $code; no step ran (log: $out/logs/build-for-testing.log)" >&2
    exit 1
  fi
  echo "== build-for-testing: exit 0"

  # Runs in a background subshell: its exit status is the lane's, and the steps' results go to the lane's own file.
  run_lane() {
    local lane=$1
    shift
    steps_file="$out/steps-$lane.tsv"
    test_action=test-without-building
    if [[ $lane == A ]]; then step_destination=$destination; else step_destination=$destination_b; fi
    : >"$steps_file"
    echo "== lane $lane on $step_destination: $*"
    local step
    for step in "$@"; do run_step "$step"; done
    exit "$failed"
  }
  pids=()
  if ((${#lane_a[@]} > 0)); then
    run_lane A "${lane_a[@]}" &
    pids+=($!)
  fi
  if ((${#lane_b[@]} > 0)); then
    run_lane B "${lane_b[@]}" &
    pids+=($!)
  fi
  for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
  trap - INT TERM HUP

  for step in "${steps[@]}"; do
    line=$(grep -h "^$step	" "$out/steps-$(lane_of "$step").tsv" 2>/dev/null)
    if [[ -n $line ]]; then
      printf '%s\n' "$line" >>"$out/steps.tsv"
    else
      echo "== $step: no result recorded" >&2
      printf '%s\t%s\n' "$step" "no result" >>"$out/steps.tsv"
      failed=1
    fi
  done
  rm -f "$out/steps-A.tsv" "$out/steps-B.tsv"
  copy_diagnostics "$destination" "$out/diagnostics/A"
  copy_diagnostics "$destination_b" "$out/diagnostics/B"
  join() {
    local IFS=,
    echo "$*"
  }
  split_options=(--destination-b "$destination_b" --lane-a "$(join ${lane_a[@]+"${lane_a[@]}"})"
    --lane-b "$(join ${lane_b[@]+"${lane_b[@]}"})")
fi

commit=$(git rev-parse --short=12 HEAD)
git diff --quiet HEAD -- || commit="$commit (uncommitted changes)"
xcrun simctl list devices -j >"$out/devices.json" 2>/dev/null || true
python3 scripts/gate-summary.py --implementation "$implementation" --seeds "$seeds" "${summary_modes[@]}" \
  --reports "$out/soak" --logs "$out/logs" --steps "$out/steps.tsv" --commit "$commit" \
  --destination "$destination" --devices "$out/devices.json" ${split_options[@]+"${split_options[@]}"} \
  >"$out/summary.md" || failed=1
if [[ -n $growth_during_momentum ]]; then
  { printf '**Measurement, not a gate: content growth applied during momentum (TimelineGrowthDuringMomentum).**\n\n'
    cat "$out/summary.md"; } >"$out/summary.tmp" && mv "$out/summary.tmp" "$out/summary.md"
fi
echo
cat "$out/summary.md"
exit "$failed"
