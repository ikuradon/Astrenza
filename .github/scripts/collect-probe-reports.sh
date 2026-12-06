#!/usr/bin/env bash
# Copies the timeline probe report JSON files from the app's data container on the simulator in
# $DESTINATION (platform=iOS Simulator,id=<UDID>) to the directory given as $1. Never fails the job.
set -uo pipefail

out=${1:?usage: collect-probe-reports.sh <output directory>}
mkdir -p "$out"
udid=${DESTINATION##*id=}
udid=${udid%%,*}
data=$(xcrun simctl get_app_container "$udid" io.github.ikuradon.astrenza data 2>/dev/null) || {
  echo "No app data container on the simulator; no probe reports to collect."
  exit 0
}
shopt -s nullglob
reports=("$data"/Documents/*.json)
if ((${#reports[@]} == 0)); then
  echo "No probe reports found."
  exit 0
fi
cp "${reports[@]}" "$out"/
for report in "$out"/*.json; do
  python3 scripts/spike-report.py "$report" || true
done
exit 0
