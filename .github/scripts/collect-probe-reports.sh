#!/usr/bin/env bash
# Collects the timeline probe report JSON files into the directory given as $1 and prints a summary of
# each. The UI tests make the app write its reports there directly (PROBE_REPORT_DIR); reports and the
# implementation's diagnostics logs (*diagnostics*.json) are also copied from the app's data container on
# the simulator in $DESTINATION (platform=iOS Simulator,id=<UDID>) when it still exists. Never fails the
# job.
set -uo pipefail

out=${1:?usage: collect-probe-reports.sh <output directory>}
mkdir -p "$out"
udid=${DESTINATION##*id=}
udid=${udid%%,*}
shopt -s nullglob
if data=$(xcrun simctl get_app_container "$udid" io.github.ikuradon.astrenza data 2>/dev/null); then
  for report in "$data"/Documents/*.json; do
    [[ -e "$out/$(basename "$report")" ]] || cp "$report" "$out"/
  done
fi
reports=("$out"/*.json)
if ((${#reports[@]} == 0)); then
  echo "No probe reports found."
  exit 0
fi
for report in "${reports[@]}"; do
  case "$(basename "$report")" in
    *diagnostics*) echo "diagnostics: $(basename "$report")" ;;
    *) python3 scripts/spike-report.py "$report" || true ;;
  esac
done
exit 0
