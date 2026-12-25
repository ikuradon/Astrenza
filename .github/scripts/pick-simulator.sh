#!/usr/bin/env bash
# Prints DESTINATION=<xcodebuild destination> for an available iPhone 17 simulator on an iOS $IOS_RUNTIME_MAJOR.x
# runtime (newest runtime first), and for the first other iPhone only when no such runtime has an iPhone 17: the newest
# one may list an iPhone Duo first, whose screen is another one than the tests expect. Output is meant for $GITHUB_ENV.
set -euo pipefail

major="${IOS_RUNTIME_MAJOR:-27}"

xcrun simctl list -j devices available | python3 -c '
import json, sys

major = sys.argv[1]
data = json.load(sys.stdin)["devices"]
prefix = "com.apple.CoreSimulator.SimRuntime.iOS-" + major + "-"

def runtime_key(runtime):
    return [int(part) for part in runtime[len("com.apple.CoreSimulator.SimRuntime.iOS-"):].split("-")]

iphones = [(device, runtime)
           for runtime in sorted((r for r in data if r.startswith(prefix)), key=runtime_key, reverse=True)
           for device in data[runtime] if device.get("isAvailable") and device["name"].startswith("iPhone")]
if iphones:
    # The first iPhone 17, else the first of all.
    device, runtime = min(iphones, key=lambda found: found[0]["name"] != "iPhone 17")
    print("DESTINATION=platform=iOS Simulator,id=" + device["udid"])
    print("Picked " + device["name"] + " on " + runtime, file=sys.stderr)
    sys.exit(0)

print("No available iPhone simulator with an iOS " + major + ".x runtime", file=sys.stderr)
sys.exit(1)
' "$major" || {
  echo "::error::No iPhone simulator with an iOS ${major}.x runtime is available."
  xcrun simctl list runtimes available
  xcrun simctl list devices available
  exit 1
}
